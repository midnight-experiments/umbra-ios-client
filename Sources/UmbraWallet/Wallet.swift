// The wallet: its keys, its shielded half (the Dust half is phase 4 of the plan), a sync against one server, what each
// sync cost, and the view the screens draw. Ported from the web wallet's `src/wallet.ts`, without `Follow` (phase 6)
// and without sending (phase 8).
//
// A sync that fails leaves the wallet as it was before it: what it holds in memory goes back to the state the sync
// started from, and nothing is stored, so the reason is in the report and the next sync starts from the same counts.
// (The web wallet keeps in memory, unsaved, what the failed sync had read.)

import Foundation
import PsClient
import UmbraClient

/// How a wallet is opened.
public struct WalletOptions: Sendable {
    /// The network of the wallet's addresses: `preprod` by default.
    public var network = "preprod"
    /// Whether to sync Dust: not built before phase 4 of the plan, so a wallet syncs its shielded half only.
    public var dust = false
    public var sync = SyncOptions()
    /// The step back for a first sync with a start date; nil: drawn afresh, from 0 to 30 days.
    public var stepBackDays: Int?
    /// The proof server and the node a transfer would use (not used before sending is built).
    public var prover: String?
    public var node: String?

    public init() {}
}

/// What one sync did and cost.
public struct SyncReport: Sendable {
    public let startedAt: String
    public let kind: String
    public let scanner: String
    public let phases: [PhaseCost]
    public let totals: CostTotals
    /// Every request sent, in order: what the server received.
    public let requests: [RequestLog]
    public let shielded: ShieldedSummary?
    public let log: [String]
    public let error: String?
}

/// How many sync reports a wallet keeps, the last ones.
let syncReportsKept = 60

/// A sync's log lines, gathered from its tasks.
final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

public final class Wallet {
    public let server: String
    public let keys: WalletKeys
    public let network: String
    public let options: SyncOptions
    public let shielded: ShieldedWallet
    public private(set) var reports: [SyncReport] = []
    /// The core's ledger parameters, read at each sync.
    public private(set) var parameters: JSONValue?
    public let prover: String?
    public let node: String?
    public let scanner: Scanner
    private let transport: HTTPTransport
    private let stateFile: WalletStateFile
    private let prefix: String
    private var syncing: Task<SyncReport, Never>?

    private init(server: String, keys: WalletKeys, options: WalletOptions, storage: Storage, transport: HTTPTransport, scanner: Scanner,
                 prefix: String) throws {
        self.server = server
        self.keys = keys
        self.network = options.network
        self.prover = options.prover
        self.node = options.node
        var sync = options.sync
        // One step back for every file of both modules, drawn afresh for a first sync and never stored.
        sync.stepBackDays = try options.stepBackDays ?? (sync.startDate == nil ? 0 : drawStepBack())
        self.options = sync
        self.transport = transport
        self.scanner = scanner
        self.prefix = prefix
        stateFile = try WalletStateFile(storage: storage, key: "\(prefix)/wallet.plist")
        shielded = ShieldedWallet(storage: storage, prefix: "\(prefix)/shielded", stateFile: stateFile)
    }

    /// Opens the wallet of a mnemonic (or a Zswap seed in hex) against a server, with what an earlier session stored.
    public static func open(server: String, secret: String, options: WalletOptions = WalletOptions(), storage: Storage = MemoryStorage(),
                            transport: HTTPTransport = URLSessionTransport(), scanner: Scanner = CoreScanner()) throws -> Wallet {
        try withKeys(server: server, keys: try keysFromSecret(secret), options: options, storage: storage, transport: transport, scanner: scanner)
    }

    /// The wallet of keys already derived, against a server: how an open wallet moves to another server or other options
    /// without its mnemonic being typed again.
    public static func withKeys(server: String, keys: WalletKeys, options: WalletOptions = WalletOptions(), storage: Storage = MemoryStorage(),
                                transport: HTTPTransport = URLSessionTransport(), scanner: Scanner = CoreScanner()) throws -> Wallet {
        var base = server
        while base.hasSuffix("/") { base.removeLast() }
        let prefix = "wallet/\(keys.walletId())/\(Bytes.sha256Hex(Array(base.utf8)).prefix(12))"
        let wallet = try Wallet(server: base, keys: keys, options: options, storage: storage, transport: transport, scanner: scanner, prefix: prefix)
        try wallet.shielded.load()
        return wallet
    }

    /// Where this wallet's data is stored: `wallet/<wallet identifier>/<first 12 hex digits of the server's SHA-256>`.
    public var storagePrefix: String { prefix }

    /// Whether an earlier session left a synced state.
    public var synced: Bool { shielded.state.manifest != nil }

    private func context(_ module: SyncModule, _ meter: Meter, _ log: LogLines) -> SyncContext {
        SyncContext(client: ModuleClient(base: server, module: module, transport: transport, meter: meter), meter: meter, keys: keys,
                    options: options, scanner: scanner, now: monotonicMilliseconds, log: { log.add($0) })
    }

    /// One sync. A sync already running is joined, not doubled.
    public func sync() async -> SyncReport {
        if let running = syncing { return await running.value }
        let task = Task { await self.runSync() }
        syncing = task
        let report = await task.value
        syncing = nil
        return report
    }

    private func runSync() async -> SyncReport {
        let meter = Meter()
        let log = LogLines()
        let startedAt = isoNow()
        let kind = synced ? "incremental" : "first"
        let before = shielded.snapshot()
        var summary: ShieldedSummary?
        var error: String?
        do {
            summary = try await syncShielded(context(.shielded, meter, log), shielded)
            // The ledger parameters, read at each sync: how long a path stays valid, and the fee prices of the last sync.
            await meter.phase("parameters") { note in
                do {
                    let read = try await ModuleClient(base: server, module: .shielded, transport: transport, meter: meter).parameters()
                    parameters = read
                    note("shieldedRootTtl \(read["shieldedRootTtl"].map(jsString) ?? "undefined") s")
                } catch {
                    note("not read: \(errorMessage(error))")
                }
            }
        } catch let e {
            error = describeError(e)
            summary = nil
            shielded.restore(before)
        }
        let report = SyncReport(startedAt: startedAt, kind: kind, scanner: scanner.name, phases: meter.phases, totals: meter.totals(),
                                requests: meter.requests, shielded: summary, log: log.all, error: error)
        keep(report)
        return report
    }

    /// Keeps a report, and only the last 60: a wallet that syncs at every height makes one every few seconds.
    private func keep(_ report: SyncReport) {
        reports.append(report)
        if reports.count > syncReportsKept { reports.removeFirst(reports.count - syncReportsKept) }
    }

    /// Reads, on demand, where the spent coins were spent (the nullifier table).
    public func readSpendPlaces() async -> SyncReport {
        let meter = Meter()
        let log = LogLines()
        let startedAt = isoNow()
        let before = shielded.snapshot()
        var error: String?
        do {
            _ = try await UmbraWallet.readSpendPlaces(context(.shielded, meter, log), shielded)
        } catch let e {
            error = describeError(e)
            shielded.restore(before)
        }
        let report = SyncReport(startedAt: startedAt, kind: "incremental", scanner: scanner.name, phases: meter.phases, totals: meter.totals(),
                                requests: meter.requests, shielded: nil, log: log.all, error: error)
        keep(report)
        return report
    }

    /// Drops everything this wallet stored for this server.
    public func forget() throws {
        try shielded.forget()
        try stateFile.delete()
    }

    /// The wallet as the screens show it.
    public func view() throws -> WalletView {
        let s = shielded
        let coins = s.state.coins.map { c -> CoinView in
            var spentHeight: Int?, spentTransaction: Int?
            if case let .placed(height, index, _) = c.spend {
                spentHeight = height
                spentTransaction = index
            }
            return CoinView(position: c.position, commitment: c.commitment, nullifier: c.nullifier, type: c.type, nonce: c.nonce, value: c.value,
                            spent: c.isSpent, spentHeight: spentHeight, spentTransaction: spentTransaction, foundAt: c.foundAt,
                            pathHeight: c.pathHeight, sentIn: c.sentIn, groupReadFull: s.groups[c.position / groupSize]?.full == true)
        }
        return WalletView(
            walletId: keys.walletId(), server: server, network: network, addresses: try keys.addressesView(network: network),
            genesis: s.state.manifest?.genesis, shieldedHeight: s.state.manifest?.height, shieldedBlockTime: s.state.manifest?.blockTime,
            entries: s.state.scanned, coins: coins, balances: s.balances(), pending: s.state.candidates.count, parameters: parameters,
            prover: prover, node: node, tables: try tables(), held: held(), padding: options.padding.rawValue)
    }

    private func tables() throws -> [TableView] {
        var out: [TableView] = []
        for manifest in [shielded.state.manifest].compactMap({ $0 }) {
            for name in manifest.presentNames where manifest.servesTable(name) {
                let entry = manifest.names[name]!
                let records = entry.entries ?? entry.leaves
                    ?? (name == "paths" ? manifest.names["commitments"]?.entries : name == "generation-paths" ? manifest.names["first-coins"]?.entries : nil)
                out.append(TableView(module: manifest.module.rawValue, name: name, records: records, tables: entry.tables!, rows: entry.rows!,
                                     cols: entry.cols!, requestBytes: try manifest.profile.requestBytes(rows: entry.rows!),
                                     answerBytes: try manifest.profile.answerBytes(cols: entry.cols!)))
            }
        }
        return out
    }

    private func held() -> [(what: String, bytes: Int)] {
        let s = shielded
        return [
            ("shielded: commitments file", s.commitments.count),
            ("shielded: nullifier file", s.nullifiers.count),
            ("shielded: group roots", s.roots.count),
            ("shielded: masks", s.masks.heldBytes),
            ("shielded: group records read", s.groups.values.reduce(0) { $0 + $1.record.count }),
        ]
    }
}

/// The time now as `toISOString` writes it: `2026-11-30T12:34:56.789Z`.
func isoNow() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: Date())
}

/// A JSON value as JavaScript's `String(value)` writes it in a template.
func jsString(_ value: JSONValue) -> String {
    switch value {
    case let .string(s): return s
    case let .number(n): return n.text
    case let .bool(b): return b ? "true" : "false"
    case .null: return "null"
    default: return value.compactText
    }
}
