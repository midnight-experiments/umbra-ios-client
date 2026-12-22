// The wallet: its keys, its shielded and Dust halves, a sync of both against one server, what each sync cost, the
// following of new heights (`Follow.swift`), the transfers it sent (`Send/SentTransfer.swift`), and the view the screens
// draw. Ported from the web wallet's `src/wallet.ts`; a transfer's steps are in `Send/`.
//
// A wallet opened to read unshielded tokens (`WalletOptions.unshielded`, off by default: the read names the wallet's
// unshielded address to the server) also holds the outputs of that address (`Sync/Unshielded.swift`), read from
// `mod-unshielded` at each sync, after the two halves, and kept current by the topic `unshielded.changes`. That read
// passes or fails alone: its failure is in the report's `unshielded`, never in the sync's error, and leaves its rows as
// they were. A server that does not serve a module leaves the others working: the wallet notes it (`served`) and reads
// what is served. A module is not served when its file route answers `404` to the read of the server's height; any
// other `404` (a name, a table or a block a served module does not have) is an error, where the web wallet takes every
// `404` of a pass as a module not served.
//
// The last full sync's report and the last incremental sync's are saved beside the wallet's state
// (`<prefix>/reports.plist`, `SavedReports`) when a sync of that kind ends, and read when the wallet is opened, so the
// screens show them at the next launch; a file of another format, or one that cannot be read, is taken as none.
//
// A sync and an incremental update run one path (`run`): every file of both halves read as of one target height T (the
// height of a topic message, else the server's, asked first), the scans, then the private read at T (the manifest of T,
// the masks, the calls) for a sync, or for an update once what was found is due; T is stored with the files. No update
// reads the latest manifest. The shielded and the Dust halves run at the same time (each reads its files' tails at the
// same time too). A half whose pass fails is left as it was before that pass: what it holds in memory goes back, and its
// storage goes back byte for byte (`SyncJournal`), so the reason is in the report and its next update starts from the
// same counts; the other half's result stands, its summary in the report. (The web wallet keeps in memory, unsaved, what
// a failed sync had read.)
//
// A sync or an update whose task is cancelled (the app's Logout) stops at its next request (URLSession ends a request
// under way when its task is cancelled), its next wait (the wait before a read refused `409 height-ahead` is asked
// again, the wait of a server not ready), or the end of the scan's piece under way; each half it interrupted goes back
// to what it held before that pass, as for a failure, and no report is kept or saved. A sync then throws
// `CancellationError`.

import Foundation
import PsClient
import UmbraClient

/// How a wallet is opened.
public struct WalletOptions: Sendable {
    /// The network of the wallet's addresses: `preprod` by default.
    public var network = "preprod"
    /// Whether to sync Dust: a wallet opened from a mnemonic does by default; one opened from a Zswap seed has no Dust
    /// key and never does.
    public var dust = true
    public var sync = SyncOptions()
    /// The step back for a first sync with a start date; nil: drawn afresh, from 0 to 30 days.
    public var stepBackDays: Int?
    /// The proof server and the node a transfer would use (not used before sending is built).
    public var prover: String?
    public var node: String?
    /// The delay, in blocks, between finding something of the wallet's in the files (by a topic message or by range
    /// reads) and reading it privately in an update; 0 (the default) reads it at once.
    public var readDelay = 0
    /// Whether the wallet reads the unshielded outputs of its address from `mod-unshielded`. Off by default: unlike the
    /// private reads, that read names the wallet's unshielded address in its requests and in its topic's filter, so the
    /// server learns it. A wallet opened from a Zswap seed has no unshielded address and never reads them.
    public var unshielded = false

    public init() {}
}

/// What one sync did and cost.
public struct SyncReport: Equatable, Sendable, Codable {
    public let startedAt: String
    /// The sync's own time, from its start to its end, in milliseconds: its phases' times add up to more when the two
    /// halves run at once. Nil in a report of a build before it.
    public let wallMs: Double?
    public let kind: String
    public let scanner: String
    public let phases: [PhaseCost]
    public let totals: CostTotals
    /// Every request sent, in order: what the server received.
    public let requests: [RequestLog]
    public let shielded: ShieldedSummary?
    public let dust: DustSummary?
    /// What it read of the unshielded outputs, when it read them. A failure of that read is here and not in `error`: the
    /// shielded and Dust halves pass or fail without it. Nil in a report of a build before it, and when none was read.
    public let unshielded: UnshieldedSummary?
    public let log: [String]
    public let error: String?

    public init(startedAt: String, wallMs: Double? = nil, kind: String, scanner: String, phases: [PhaseCost], totals: CostTotals,
                requests: [RequestLog], shielded: ShieldedSummary?, dust: DustSummary?, unshielded: UnshieldedSummary? = nil, log: [String],
                error: String?) {
        self.startedAt = startedAt
        self.wallMs = wallMs
        self.kind = kind
        self.scanner = scanner
        self.phases = phases
        self.totals = totals
        self.requests = requests
        self.shielded = shielded
        self.dust = dust
        self.unshielded = unshielded
        self.log = log
        self.error = error
    }
}

/// One timing of the scan on this device.
public struct ScanMeasurement: Sendable {
    public let scanner: String
    public let entries: Int
    public let ms: Double
    public let microsecondsPerEntry: Double
    public let matches: Int

    public init(scanner: String, entries: Int, ms: Double, microsecondsPerEntry: Double, matches: Int) {
        self.scanner = scanner
        self.entries = entries
        self.ms = ms
        self.microsecondsPerEntry = microsecondsPerEntry
        self.matches = matches
    }
}

/// How many sync reports a wallet keeps, the last ones.
let syncReportsKept = 60

/// What a wallet saves of its reports, beside its state: the last full sync's and the last incremental sync's. Nothing
/// secret: what each phase and request cost, the summaries' counts and heights, the log's lines.
struct SavedReports: Codable {
    /// The layout of this file; a file of another is not read.
    static let currentFormat = 1
    var format = SavedReports.currentFormat
    var full: SyncReport?
    var incremental: SyncReport?
}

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
    /// Nil for a wallet with no Dust key, or opened with `dust` off.
    public let dust: DustWallet?
    /// The unshielded outputs of the wallet's address; nil for a wallet with no unshielded key (opened from a Zswap
    /// seed), or not opened to read them (`WalletOptions.unshielded`).
    public let unshielded: UnshieldedWallet?
    /// Whether the server serves `mod-shielded` and `mod-dust`: nil until a height was asked of the module, false when
    /// it answered `404`. A sync asks again; an update leaves a module not served out.
    public internal(set) var served: (shielded: Bool?, dust: Bool?) = (nil, nil)
    /// Reads of the unshielded routes that ended, passed or not: the follower tells from it whether an update read them.
    public private(set) var unshieldedReads = 0
    /// Whether the topic keeps the unshielded rows current, as the follower found when the wallet's work began: an update
    /// does not read the routes then. Set by the follower on its owner's actor, before the work; false while no follower
    /// runs.
    var unshieldedFollowed = false
    public private(set) var reports: [SyncReport] = []
    /// The last full sync's report (kind `first`: the wallet's first sync, or the first after its data was dropped),
    /// kept apart from the 60 in `reports`, which a wallet that syncs at every height fills with incremental syncs
    /// within minutes. Saved with the last incremental sync's when a sync ends, and read when the wallet is opened (the
    /// 60 are kept in memory only).
    public private(set) var lastFullSync: SyncReport?
    /// The last incremental sync's report (not a read of where coins were spent), saved with the last full sync's.
    public private(set) var lastIncrementalSync: SyncReport?
    /// The core's ledger parameters, read at each sync (not stored: a transfer after a relaunch syncs first).
    public private(set) var parameters: JSONValue?
    /// When the last sync that passed ended, milliseconds since 1970 (the web wallet's `#syncedAt`); nil before one.
    public private(set) var syncedAt: Int64?
    /// The transfers this wallet sent, oldest first, kept with its data (`SentTransfer`).
    public internal(set) var transfers: [SentTransfer] = []
    public let prover: String?
    public let node: String?
    /// The delay, in blocks, before an update reads privately what it found (`WalletOptions.readDelay`).
    public let readDelay: Int
    public let scanner: Scanner
    private let transport: HTTPTransport
    private let journal: SyncJournal
    private let stateFile: WalletStateFile
    private let prefix: String
    private var syncing: Task<SyncReport, Error>?
    /// The following of new heights, while it runs; its owner drives it (`Follow`).
    public private(set) var following: Follow?
    /// The height the topic's files are at, per half, when the wallet is in step: after a sync or an update (the target
    /// height every file was read as of), and after each message applied; nil after a gap, an unreadable frame, a
    /// reconnect. A topic's message applies only when its height is the next one. Kept here, not in the follower, so a
    /// new following (after the background, Stop and Resync) goes on from it.
    public internal(set) var filesAt: (shielded: Int?, dust: Int?) = (nil, nil)
    /// The last socket's record, kept after a stop.
    private var stoppedSocket: SocketView?
    /// The PIR clients of the tables a sync's calls read: the Rust library's; a test's stand-in.
    var pirTables: PirTables = rustPirTables

    private init(server: String, keys: WalletKeys, options: WalletOptions, storage: Storage, transport: HTTPTransport, scanner: Scanner,
                 prefix: String) throws {
        self.server = server
        self.keys = keys
        self.network = options.network
        self.prover = options.prover
        self.node = options.node
        self.readDelay = Swift.max(0, options.readDelay)
        var sync = options.sync
        // One step back for every file of both modules, drawn afresh for a first sync and never stored.
        sync.stepBackDays = try options.stepBackDays ?? (sync.startDate == nil ? 0 : drawStepBack())
        self.options = sync
        self.transport = transport
        self.scanner = scanner
        self.prefix = prefix
        journal = SyncJournal(base: storage)
        stateFile = try WalletStateFile(storage: journal, key: "\(prefix)/wallet.plist")
        shielded = ShieldedWallet(storage: journal, prefix: "\(prefix)/shielded", stateFile: stateFile)
        dust = keys.hasDust() && options.dust ? DustWallet(storage: journal, prefix: "\(prefix)/dust", stateFile: stateFile) : nil
        if options.unshielded, let address = try keys.addresses(network: options.network).unshielded {
            unshielded = UnshieldedWallet(address: address, stateFile: stateFile)
        } else {
            unshielded = nil
        }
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
        try wallet.dust?.load()
        wallet.unshielded?.load()
        wallet.loadReports()
        wallet.transfers = try loadTransfers(wallet.shielded.storage, prefix: prefix)
        return wallet
    }

    /// Where this wallet's data is stored: `wallet/<wallet identifier>/<first 12 hex digits of the server's SHA-256>`.
    public var storagePrefix: String { prefix }

    /// Deletes everything `storage` holds for the wallet `walletId`, whatever server it was synced from: every key under
    /// `wallet/<wallet identifier>/`, and in a store of files the folder that held them. For a wallet no one has open
    /// (the app's Logout closes it first).
    public static func deleteStored(walletId: String, storage: Storage) throws {
        let folder = "wallet/\(walletId)"
        try checkStorageKey(folder)
        for key in try storage.keys(prefix: folder + "/") { try storage.delete(key) }
        if let files = storage as? FileStorage { try files.deleteFolder(folder) }
    }

    /// Whether an earlier session left a synced state.
    public var synced: Bool { shielded.state.manifest != nil }

    private func context(_ module: SyncModule, _ meter: Meter, _ log: LogLines, waitsBeyondCommitted: Bool = true) -> SyncContext {
        SyncContext(client: ModuleClient(base: server, module: module, transport: transport, meter: meter, heightAheadWait: options.heightAheadSeconds,
                                         waitsBeyondCommitted: waitsBeyondCommitted, onWait: { log.add($0) }, pirTables: pirTables),
                    meter: meter, keys: keys, options: options, scanner: scanner, now: monotonicMilliseconds, log: { log.add($0) })
    }

    /// One sync of both modules. A sync already running is joined, not doubled. `progress`, when given, is handed the
    /// phases so far every quarter of a second while the sync runs, and once at its end (the screens show the phase
    /// in progress); a caller that joins a running sync is not. A wallet that follows new heights is synced by the owner
    /// of its `following`, which tells the follower of it: `syncStarted()` before, `synced()` or `syncFailed()` after.
    /// The caller's task cancelled, the sync stops (see the file's description) and throws `CancellationError`, with no
    /// report kept; a sync's failure is in its report, never thrown.
    public func sync(progress: (@Sendable ([PhaseCost]) -> Void)? = nil) async throws -> SyncReport {
        if let running = syncing { return try await running.value }
        let task = Task { try await self.runSync(progress: progress, allPaths: []) }
        syncing = task
        defer { if syncing == task { syncing = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    // MARK: - Every coin a spend uses synced before its draft (Decision 8 of spec 00105)

    /// The most syncs a draft runs for the paths of the coins it uses (Decision 8 of spec 00105). In each, the module of
    /// anything not synced reads every group the wallet lacks, in as many padded calls as they take, and the target
    /// height moves at most 5 times, as in every sync.
    public static let pathSyncs = 3

    /// The sync a draft runs for the paths of the coins it uses (Decision 8 of spec 00105): a sync in which the group
    /// tables of `modules` read every group the wallet lacks, in as many padded calls as they take
    /// (`UpdateHow.allPaths`); the other module syncs as any sync does. It starts after the sync under way; a sync asked
    /// for while it runs joins it. Kept as a sync's report.
    func syncPaths(_ modules: Set<SyncModule>) async throws -> SyncReport {
        while let running = syncing {
            _ = try? await running.value
            // Its caller has not taken it off yet.
            if syncing == running { syncing = nil }
        }
        let task = Task { try await self.runSync(progress: nil, allPaths: modules) }
        syncing = task
        defer { if syncing == task { syncing = nil } }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// What a draft would use that is not synced (Decision 8 of spec 00105), each with its module and why; empty when
    /// everything is. `request`: a shielded transfer's, whose coins are chosen as its draft chooses them, among those
    /// that can be spent once synced (`spendable`); nil for a NIGHT transfer or a dApp's fee, which use the Dust alone.
    /// The Dust is every chain that can pay a fee (not in a transfer sent) and every chain found and not checked yet (a
    /// candidate), for every draft: each pays its fee in Dust, and the draft chooses among all of them; a Dust half no
    /// private read of which passed yet (a first sync whose Dust read failed) is one entry, whatever its scan found. A
    /// module the server stopped serving (`404`) cannot be synced: it is one entry.
    public func notSynced(_ request: TransferRequest?) -> [Unsynced] {
        var out: [Unsynced] = []
        if let request {
            // The coins do not hold the amount: the draft says so.
            let coins = (try? chooseCoins(spendable(shielded, type: Bytes.hex(request.tokenType)), amount: request.amount)) ?? []
            if !coins.isEmpty && served.shielded == false {
                out.append(Unsynced(module: .shielded, why: notServedWhy(.shielded)))
            } else {
                for coin in coins {
                    if let why = coinNotSynced(shielded, coin) { out.append(Unsynced(module: .shielded, why: "the coin at position \(coin.position): \(why)")) }
                }
            }
        }
        if let dust {
            if served.dust == false {
                if !dust.state.chains.isEmpty || !dust.state.candidates.isEmpty { out.append(Unsynced(module: .dust, why: notServedWhy(.dust))) }
            } else if let height = dust.state.manifest?.height {
                for chain in dust.state.chains where chain.sentIn == nil {
                    if let why = chainNotSynced(chain, height: height) { out.append(Unsynced(module: .dust, why: "Dust chain \(chain.index): \(why)")) }
                }
                for candidate in dust.state.candidates {
                    out.append(Unsynced(module: .dust, why: "Dust chain \(candidate.index): found, its first coin not checked yet"))
                }
            } else {
                // Which chains can pay is known only after a private read of the Dust half passed: the chains its scan
                // found are checked there.
                out.append(Unsynced(module: .dust, why: dustNotSyncedYet))
            }
        }
        return out
    }

    /// Syncs what a draft would use until all of it is synced (`notSynced`), whatever the age of the last sync: a sync for
    /// the paths of the modules concerned (`syncPaths`), then the check again, the shielded coins chosen again. At most
    /// `pathSyncs` syncs, whether they failed (a server error, a target that moved more than 5 times) or passed and left
    /// something unsynced (a group whose answer failed its check); none for a module the server does not serve. Returns
    /// the syncs run; throws `NotSynced`, naming each coin or chain still not synced and why, only then. Waiting for a
    /// sync is never a reason to refuse. `after`: the syncs for the same draft already run, which count against the bound
    /// (the owner of a following checks again once the messages held during them are applied). Cancelled, it throws
    /// `CancellationError`.
    public func syncFor(_ request: TransferRequest?, after: Int = 0) async throws -> Int {
        var missing = notSynced(request)
        var syncs = after
        var failed: String?
        while !missing.isEmpty && syncs < Wallet.pathSyncs && missing.allSatisfy({ ($0.module == .shielded ? served.shielded : served.dust) != false }) {
            let report = try await syncPaths(Set(missing.map(\.module)))
            syncs += 1
            failed = report.error
            missing = notSynced(request)
        }
        if !missing.isEmpty { throw NotSynced(missing: missing, syncs: syncs, failed: failed) }
        return syncs
    }

    /// Runs `body` so that, if it throws, both halves and the property list are as they were before it, in memory and
    /// in storage. Returns the error's description, or nil.
    private func keepingStateOnFailure(_ body: () async throws -> Void) async -> String? {
        let shieldedBefore = shielded.snapshot()
        let dustBefore = dust?.snapshot()
        let recordBefore = stateFile.record
        journal.begin()
        do {
            try await body()
            journal.commit()
            return nil
        } catch {
            var description = describeError(error)
            shielded.restore(shieldedBefore)
            if let dustBefore { dust?.restore(dustBefore) }
            do {
                try journal.rollback()
            } catch let undo {
                description += "; and storage could not be put back: \(describeError(undo))"
            }
            stateFile.restore(recordBefore)
            return description
        }
    }

    private func runSync(progress: (@Sendable ([PhaseCost]) -> Void)?, allPaths: Set<SyncModule>) async throws -> SyncReport {
        let meter = Meter()
        let log = LogLines()
        let startedAt = isoNow()
        let started = monotonicMilliseconds()
        let kind = synced ? "incremental" : "first"
        let ticker = progress.map { tell in
            Task {
                while !Task.isCancelled {
                    tell(meter.phases)
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
        defer {
            ticker?.cancel()
            progress?(meter.phases)
        }
        let done = await run(meter, log, sync: true, readFiles: true, height: nil, allPaths: allPaths)
        // Cancelled: each half it interrupted went back; no report.
        try Task.checkCancellation()
        let report = SyncReport(startedAt: startedAt, wallMs: monotonicMilliseconds() - started, kind: kind, scanner: scanner.name, phases: meter.phases,
                                totals: meter.totals(), requests: meter.requests, shielded: done.shielded, dust: done.dust, unshielded: done.unshielded,
                                log: log.all, error: done.errors.isEmpty ? nil : done.errors.joined(separator: "; "))
        keep(report)
        return report
    }

    /// The most times one sync or update moves to a newer target height, when the one it reads at is no longer served,
    /// before it ends with that refusal as its error (the next update or sync takes a target of its own). The
    /// specification sets no bound; the web wallet keeps the same one.
    static let targetMoves = 5

    /// The halves, as a run names them.
    private enum Half: Hashable { case shielded, dust }

    /// What one half did in a pass: passed, its target height gone, or failed.
    private enum HalfResult<T> {
        case passed(T)
        case gone(TargetGone)
        case failed(Error)
    }

    /// What a run did: each half's summary of its private read, the entries the files gained, whether a private read
    /// ran, and the errors.
    private struct RunOutcome {
        var shielded: ShieldedSummary?
        var dust: DustSummary?
        var unshielded: UnshieldedSummary?
        var gained = (shielded: 0, dust: 0)
        var privateRead = false
        var errors: [String] = []
    }

    /// The target height T of a sync or an update that no topic message gave one: the server's height now (the
    /// `X-Umbra-Height` of a first answer, `ModuleClient.serverHeight`), never below a height the wallet holds its files
    /// at (a server behind that is answered `409 height-ahead` and waited for). Not the heights the topic's frames named
    /// (`heightSeen`): a frame may name a height no server reached. The height is `mod-shielded`'s, or `mod-dust`'s on a
    /// server without it; a module that answers `404` is not served (`served`), and nil when neither is. An update asks
    /// a module noted as not served only when `recheck` is set (a sync does).
    private func targetHeight(_ meter: Meter, recheck: Bool = false) async throws -> Int? {
        try await meter.phase("height") { note in
            func ask(_ module: SyncModule, _ file: String) async throws -> Int? {
                if !recheck && (module == .shielded ? served.shielded : served.dust) == false { return nil }
                do {
                    let height = try await ModuleClient(base: server, module: module, transport: transport, meter: meter).serverHeight(file)
                    if module == .shielded { served.shielded = true } else { served.dust = true }
                    return height
                } catch where notServed(error) {
                    if module == .shielded { served.shielded = false } else { served.dust = false }
                    return nil
                }
            }
            var asked = try await ask(.shielded, "commitments")
            if asked == nil, dust != nil { asked = try await ask(.dust, "spends") }
            guard let height = asked else {
                note("the server serves \(dust == nil ? "no mod-shielded" : "neither mod-shielded nor mod-dust"): no file is read")
                return nil
            }
            let target = Swift.max(height, shielded.filesHeight ?? 0, dust?.filesHeight ?? 0)
            note("the server at \(height): every file is read as of height \(target)")
            return target
        }
    }

    /// The one path of a sync and an update (specification FR-012, FR-013, FR-018, FR-020), for both halves at the same
    /// time: every file of both read as of one target height T (`height`, a topic message's, else the server's), then,
    /// for a sync or once what was found is due after the wallet's delay, the private read at T: the manifest of T, the
    /// masks that changed and the calls, padded as always. When T is no longer served (it left the window, or a file's
    /// bytes of T are gone), both halves read every file again as of a newer T, at most `targetMoves` times; a half's
    /// private read is made once a target, so a half that read privately reads again at the new T (with no second
    /// shielded `paths` call: one a sync, but in the sync a spend runs for its paths), and a private read made goes on at
    /// the new T. A half that fails
    /// goes back to what it held before the pass that failed, in memory and in storage; the other's result stands.
    /// `readFiles` false: a topic message in step brought the files to `height` (a half at another height reads its own).
    ///
    /// Then the unshielded outputs, for a wallet that reads them: at every sync, and at an update while the topic does
    /// not keep them current. After the halves, never beside them: its rows are saved in the wallet's record, which a
    /// half's failed pass puts back. Its failure is its own (`readUnshielded` never throws).
    ///
    /// `allPaths`: the modules whose private reads are those of the sync a spend runs for its paths (`syncPaths`).
    private func run(_ meter: Meter, _ log: LogLines, sync: Bool, readFiles: Bool, height given: Int?, allPaths: Set<SyncModule> = []) async -> RunOutcome {
        let due = privateReadDue()
        var out = await runHalves(meter, log, sync: sync, readFiles: readFiles, height: given, allPaths: allPaths)
        // A run whose private read was due or made: when it failed, before or in that read, the read waits for a new
        // height (spec 00105, B6).
        if (out.privateRead || due) && !Task.isCancelled { privateReadFailedAt = out.errors.isEmpty ? nil : (heightSeen ?? 0) }
        if let half = unshielded, !Task.isCancelled, sync || (half.served != false && !unshieldedFollowed) {
            out.unshielded = await readUnshielded(meter)
        }
        return out
    }

    private func runHalves(_ meter: Meter, _ log: LogLines, sync: Bool, readFiles: Bool, height given: Int?, allPaths: Set<SyncModule>) async -> RunOutcome {
        var out = RunOutcome()
        let label = { (half: Half) in sync ? (half == .shielded ? "shielded sync" : "Dust sync") : (half == .shielded ? "shielded" : "Dust") }
        var target: Int
        do {
            if let given {
                target = given
            } else if let asked = try await targetHeight(meter, recheck: sync) {
                target = asked
            } else {
                // Neither module served: no file is read, and the unshielded outputs are the run.
                return out
            }
        } catch {
            out.errors.append("the server's height: \(describeError(error))")
            return out
        }
        // A module the server does not serve is left out; one that answers `404` now is not served from here on. A sync
        // asks again: the height's read asked `mod-shielded`, and `mod-dust` is tried by its pass.
        if sync && served.dust == false { served.dust = nil }
        var alive: Set<Half> = []
        if served.shielded != false { alive.insert(.shielded) }
        if dust != nil && served.dust != false { alive.insert(.dust) }
        var privateDone: Set<Half> = []
        // The halves whose private read is at the current target: a move empties it, so both halves end at one height
        // (spec 00105, B3, Decision 2).
        var readAtTarget: Set<Half> = []
        var mismatched: Set<Half> = []
        var tails = readFiles
        var moves = 0
        // A missed message's height is not waited for beyond the server's committed height: a frame may name a height no
        // server reached, or one of another server behind the same address. The server's own height is then taken.
        var waits = !(readFiles && given != nil)
        // The entries each half scanned and the candidates it found in the run, its passes added up: its summary's.
        var scanned = (shielded: 0, dust: 0)
        var found = (shielded: 0, dust: 0)
        func fail(_ half: Half, _ error: Error) {
            alive.remove(half)
            out.errors.append("\(label(half)): \(describeError(error))")
            if error is ManifestMismatch { mismatched.insert(half) }
        }
        /// Whether a half's pass failed because the server does not serve its module: a `404` from a module not known
        /// to be served (at a sync, from any module), whose file route answers `404` to the read of the server's height
        /// too (a served module answers that one whatever it holds). The half is then left out with no error, and noted as not served. A `404` of a
        /// served module (a name, a table or a block it does not have) stays the pass's error.
        func leftOut(_ half: Half, _ error: Error) async -> Bool {
            // A sync asks again for a module an earlier sync found served: a server may have dropped it since.
            guard notServed(error), sync || (half == .shielded ? served.shielded : served.dust) != true else { return false }
            let module: SyncModule = half == .shielded ? .shielded : .dust
            do {
                _ = try await ModuleClient(base: server, module: module, transport: transport, meter: meter)
                    .serverHeight(half == .shielded ? "commitments" : "spends")
                return false
            } catch let probe {
                guard notServed(probe) else { return false }
            }
            alive.remove(half)
            if half == .shielded { served.shielded = false } else { served.dust = false }
            log.add("\(half == .shielded ? "shielded" : "dust"): the server does not serve \(module.rawValue) (404)")
            return true
        }
        /// A newer T after a refusal: the latest height a refusal named, else the server's now; returns false when the
        /// run moved as often as it may (each half whose target was gone then fails with it).
        func move(_ gone: [Half: TargetGone]) async -> Bool {
            guard moves < Wallet.targetMoves else {
                for (half, refusal) in gone { fail(half, WalletError("\(refusal.message); the target height moved \(moves) times")) }
                return false
            }
            moves += 1
            let latest = gone.values.compactMap(\.latest).max() ?? 0
            do {
                if let ahead = gone.values.first(where: \.ahead), let served = ahead.latest {
                    // T was a message's, above the server's committed height: the server's own, the files never moved
                    // back below their height.
                    target = Swift.max(served, shielded.filesHeight ?? 0, dust?.filesHeight ?? 0)
                    waits = true
                } else if latest > 0 {
                    target = Swift.max(target + 1, latest)
                } else {
                    target = Swift.max(target + 1, try await targetHeight(meter) ?? target + 1)
                }
            } catch {
                for half in gone.keys { fail(half, error) }
                return false
            }
            tails = true
            readAtTarget = []
            log.add("\(gone.values.map(\.message).joined(separator: "; ")): every file read again as of height \(target)")
            return true
        }
        while !alive.isEmpty && !Task.isCancelled {
            // (1) and (2): every file's missing bytes as of T, the scans, the spends and changes they show.
            let how = UpdateHow(target: target, tails: tails, privateRead: false, readsChain: !sync)
            let (s, d) = await pass(meter, log, shielded: alive.contains(.shielded), dust: alive.contains(.dust), how: how, waitsBeyondCommitted: waits)
            var gone: [Half: TargetGone] = [:]
            switch s {
            case let .passed(r)?:
                served.shielded = true
                out.gained.shielded += r.gained
                scanned.shielded += r.scanned
                found.shielded += r.found
            case let .gone(g)?: gone[.shielded] = g
            case let .failed(e)?: if await !leftOut(.shielded, e) { fail(.shielded, e) }
            case nil: break
            }
            switch d {
            case let .passed(r)?:
                served.dust = true
                out.gained.dust += r.gained
                found.dust += r.found
            case let .gone(g)?: gone[.dust] = g
            case let .failed(e)?: if await !leftOut(.dust, e) { fail(.dust, e) }
            case nil: break
            }
            // The target counts as seen only for a half that passed: a refused one may name a height no server reached
            // (spec 00105, B1).
            if case .passed? = s { see(target) } else if case .passed? = d { see(target) }
            if !gone.isEmpty {
                if await move(gone) { continue }
                break
            }
            noteChainsToCheck()
            // (3) and (4): the private read at T, for a sync, or once what was found is due; each half's once a target.
            // A private read made before the target moved goes on at the new one (spec 00105, B3).
            let due = sync || out.privateRead || privateReadDue()
            let wants = due ? alive.subtracting(readAtTarget) : []
            if wants.isEmpty || Task.isCancelled { break }
            if !sync && !out.privateRead {
                log.add("found at height \(pendingSince.map(String.init) ?? "-"), the delay of \(readDelay) block\(readDelay == 1 ? "" : "s") passed: "
                    + "read privately, as a sync")
            }
            out.privateRead = true
            let read = UpdateHow(target: target, tails: false, privateRead: true)
            let (ps, pd) = await pass(meter, log, shielded: wants.contains(.shielded), dust: wants.contains(.dust), how: read,
                                      pathsCalled: privateDone.contains(.shielded), allPaths: allPaths)
            switch ps {
            case let .passed(r)?:
                privateDone.insert(.shielded)
                readAtTarget.insert(.shielded)
                scanned.shielded += r.scanned
                found.shielded += r.found
                out.shielded = r.summary.map { $0.over(entries: scanned.shielded, candidates: found.shielded, earlier: out.shielded) }
            case let .gone(g)?: gone[.shielded] = g
            case let .failed(e)?: if await !leftOut(.shielded, e) { fail(.shielded, e) }
            case nil: break
            }
            switch pd {
            case let .passed(r)?:
                privateDone.insert(.dust)
                readAtTarget.insert(.dust)
                found.dust += r.found
                out.dust = r.summary.map { $0.over(candidates: found.dust, earlier: out.dust) }
            case let .gone(g)?: gone[.dust] = g
            case let .failed(e)?: if await !leftOut(.dust, e) { fail(.dust, e) }
            case nil: break
            }
            if !gone.isEmpty, await move(gone) { continue }
            break
        }
        // Each half's files are at the height its last pass that passed left them at (T for a half that read them as of
        // T; the one before for a half that failed and went back): the topic's next message is the one after it. A half
        // whose topic bytes did not hash to the manifest of T is at no known height: the next update reads its tails.
        if mismatched.contains(.shielded) { shielded.state.filesHeight = nil }
        if mismatched.contains(.dust) { dust?.state.filesHeight = nil }
        filesAt.shielded = shielded.state.filesHeight
        if let dust { filesAt.dust = dust.state.filesHeight }
        // The ledger parameters, read with every private read that passed in part: how long a path stays valid, and the
        // fee prices. A failed read leaves none, so a draft refuses and a transfer syncs first (spec 00105, B4).
        if !privateDone.isEmpty {
            await meter.phase("parameters") { note in
                do {
                    let read = try await ModuleClient(base: server, module: .shielded, transport: transport, meter: meter).parameters()
                    parameters = read
                    note("shieldedRootTtl \(read["shieldedRootTtl"].map(jsString) ?? "undefined") s")
                } catch {
                    parameters = nil
                    note("not read: \(errorMessage(error))")
                }
            }
        }
        // The transfers sent (plan 00068), as the web wallet's `#run` does: after a run that passed and read privately, a
        // coin seen spent, or a transfer the chain can no longer take, frees its marks. A sync dates what the wallet holds
        // (`syncedAt`): a transfer's review syncs first when that is older than 3 minutes. A run cancelled by now is
        // neither dated nor settles (spec 00105, B5).
        if out.errors.isEmpty && !privateDone.isEmpty && !Task.isCancelled {
            if sync { syncedAt = currentMilliseconds() }
            do {
                try settleSent()
            } catch {
                log.add("The transfers sent could not be settled: \(errorMessage(error))")
            }
        }
        see(meter.serverHeight)
        return out
    }

    /// One pass of both halves at once on `meter` (`UpdateHow`): what each did. A half that failed, or whose target
    /// height is gone, goes back to what it held before the pass, in memory and in storage (`SyncJournal`); the other's
    /// result stands. Both failing: storage goes back whole.
    /// `pathsCalled`: the shielded half sent its `paths` call earlier in the run, and sends none in this pass (but in the
    /// sync a spend runs for its paths). `allPaths`: the modules whose private read reads every group the wallet lacks
    /// (`UpdateHow.allPaths`).
    private func pass(_ meter: Meter, _ log: LogLines, shielded runShielded: Bool, dust runDust: Bool, how: UpdateHow, pathsCalled: Bool = false,
                      allPaths: Set<SyncModule> = [], waitsBeyondCommitted: Bool = true)
        async -> (HalfResult<ModuleUpdate<ShieldedSummary>>?, HalfResult<ModuleUpdate<DustSummary>>?) {
        let shieldedBefore = shielded.snapshot()
        let dustBefore = dust?.snapshot()
        let recordBefore = stateFile.record
        let shieldedContext = context(.shielded, meter, log, waitsBeyondCommitted: waitsBeyondCommitted)
        let dustContext = context(.dust, meter, log, waitsBeyondCommitted: waitsBeyondCommitted)
        let dustHalf = runDust ? dust : nil
        journal.begin()
        let shieldedHow = UpdateHow(target: how.target, tails: how.tails, privateRead: how.privateRead, readsChain: how.readsChain, callsPaths: !pathsCalled,
                                    allPaths: allPaths.contains(.shielded))
        let dustHow = UpdateHow(target: how.target, tails: how.tails, privateRead: how.privateRead, readsChain: how.readsChain, callsPaths: how.callsPaths,
                                allPaths: allPaths.contains(.dust))
        async let shieldedRun: Result<ModuleUpdate<ShieldedSummary>, Error>? = runShielded ? outcome { try await updateShielded(shieldedContext, self.shielded, shieldedHow) } : nil
        async let dustRun: Result<ModuleUpdate<DustSummary>, Error>? = dustHalf == nil ? nil : outcome { try await updateDust(dustContext, dustHalf!, dustHow) }
        let (s, d) = await (shieldedRun, dustRun)
        var undo: [() throws -> Void] = []
        var passed = false
        var shieldedResult: HalfResult<ModuleUpdate<ShieldedSummary>>?
        switch s {
        case let .success(value)?:
            shieldedResult = .passed(value)
            passed = true
        case let .failure(error)?:
            shieldedResult = (error as? TargetGone).map { .gone($0) } ?? .failed(error)
            shielded.restore(shieldedBefore)
            undo.append { try self.journal.rollback(prefix: self.shielded.prefix + "/") }
            undo.append { try self.stateFile.update { $0.shielded = recordBefore.shielded } }
        case nil: break
        }
        var dustResult: HalfResult<ModuleUpdate<DustSummary>>?
        if let dust, let dustBefore {
            switch d {
            case let .success(value)?:
                dustResult = .passed(value)
                passed = true
            case let .failure(error)?:
                dustResult = (error as? TargetGone).map { .gone($0) } ?? .failed(error)
                dust.restore(dustBefore)
                undo.append { try self.journal.rollback(prefix: dust.prefix + "/") }
                undo.append { try self.stateFile.update { $0.dust = recordBefore.dust } }
            case nil: break
            }
        }
        if !passed {
            // Nothing passed: storage goes back whole.
            do { try journal.rollback() } catch { log.add("storage could not be put back: \(describeError(error))") }
            stateFile.restore(recordBefore)
        } else {
            for step in undo {
                do { try step() } catch { log.add("storage could not be put back: \(describeError(error))") }
            }
            journal.commit()
        }
        return (shieldedResult, dustResult)
    }

    /// Keeps a report, and only the last 60: a wallet that syncs at every height makes one every few seconds. A sync's
    /// (`sync`; not a read of where coins were spent) is kept apart too, as the last full or incremental sync, until the
    /// next of its kind, and saved.
    func keep(_ report: SyncReport, sync: Bool = true) {
        reports.append(report)
        if reports.count > syncReportsKept { reports.removeFirst(reports.count - syncReportsKept) }
        guard sync else { return }
        if report.kind == "first" { lastFullSync = report } else { lastIncrementalSync = report }
        saveReports()
    }

    /// Where the last full and incremental syncs' reports are saved.
    var reportsKey: String { "\(prefix)/reports.plist" }

    /// Saves the last full and incremental syncs' reports, on the caller's thread (a sync's, never the screens'). A write
    /// that fails is not the sync's failure: the reports are shown from memory until the next launch.
    private func saveReports() {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(SavedReports(full: lastFullSync, incremental: lastIncrementalSync)) else { return }
        try? journal.write(reportsKey, data)
    }

    /// Reads the reports an earlier session saved: none when there is no file (a build before this one saved none), or
    /// one this build cannot read or whose format it does not know.
    private func loadReports() {
        guard let data = try? journal.read(reportsKey),
              let saved = try? PropertyListDecoder().decode(SavedReports.self, from: data),
              saved.format == SavedReports.currentFormat else { return }
        lastFullSync = saved.full
        lastIncrementalSync = saved.incremental
    }

    /// The last incremental update (`update`), in memory only: Details shows its requests beside the last syncs'.
    public private(set) var lastUpdate: SyncReport?

    /// The latest height the wallet knows of: an answer's `X-Umbra-Height`, a sync's manifest, a topic message applied.
    /// The delay before a private read is counted against it.
    public internal(set) var heightSeen: Int?

    /// Raises `heightSeen` to `height`.
    func see(_ height: Int?) {
        guard let height else { return }
        heightSeen = Swift.max(heightSeen ?? height, height)
    }

    /// The height since which something found waits to be read privately: the oldest candidate of either half (one of
    /// unknown height counts as found at 0), or a Dust chain to check; nil when nothing waits.
    public var pendingSince: Int? {
        var heights = shielded.state.candidates.map { $0.foundHeight ?? 0 }
        if let d = dust {
            heights += d.state.candidates.map { $0.foundHeight ?? 0 }
            if let since = d.toCheckSince { heights.append(since) }
        }
        return heights.min()
    }

    /// The height seen when a run's private read last failed; nil once one passes.
    var privateReadFailedAt: Int?

    /// Whether the private read of what was found is due: something waits, and the wallet's delay (`readDelay` blocks)
    /// has passed since the oldest of it was found. A private read that failed is not due again before a new height
    /// arrives: the follower runs a due read at once, so a save that keeps failing would send reads back to back (spec
    /// 00105, B6).
    public func privateReadDue() -> Bool {
        guard let since = pendingSince else { return false }
        if let failed = privateReadFailedAt, (heightSeen ?? 0) <= failed { return false }
        guard let now = heightSeen else { return true }
        return now - since >= readDelay
    }

    /// Blocks left before the private read of what was found: 0 when it is due, nil when nothing waits.
    public var readIn: Int? {
        guard let since = pendingSince else { return nil }
        var left = heightSeen.map { Swift.max(0, since + readDelay - $0) } ?? 0
        // A private read that failed waits for a new height (spec 00105, B6).
        if let failed = privateReadFailedAt { left = Swift.max(left, failed + 1 - (heightSeen ?? 0)) }
        return left
    }

    /// One incremental update (specification FR-012, FR-013): the one path of a sync (`run`), its private read made only
    /// once what was found is due after the wallet's delay (`privateReadDue`), at the target height `height` (a topic
    /// message's: the next one in step, or the one that showed a missed height) or, with none, the server's height.
    /// `readFiles` false: a topic message in step brought the files to `height` (the files it does not carry are read as
    /// of it for the private read). Its report is of kind `update`, kept with the reports and as `lastUpdate`, never as a
    /// sync's. Returns the entries each half's files gained, and whether the private read ran. Cancelled, it stops as a
    /// sync does and keeps no report.
    @discardableResult
    public func update(readFiles: Bool, height: Int? = nil) async -> (shielded: Int, dust: Int, privateRead: Bool) {
        let meter = Meter()
        let log = LogLines()
        let startedAt = isoNow()
        let started = monotonicMilliseconds()
        let done = await run(meter, log, sync: false, readFiles: readFiles, height: height)
        // Cancelled: each half it interrupted went back; no report.
        if Task.isCancelled { return (done.gained.shielded, done.gained.dust, done.privateRead) }
        let report = SyncReport(startedAt: startedAt, wallMs: monotonicMilliseconds() - started, kind: "update", scanner: scanner.name, phases: meter.phases,
                                totals: meter.totals(), requests: meter.requests, shielded: nil, dust: nil, unshielded: done.unshielded, log: log.all,
                                error: done.errors.isEmpty ? nil : done.errors.joined(separator: "; "))
        keep(report, sync: false)
        lastUpdate = report
        return (done.gained.shielded, done.gained.dust, done.privateRead)
    }

    /// Notes the height since which a Dust chain waits for a check, when one does and none was noted (no request).
    func noteChainsToCheck() {
        if let d = dust, d.toCheckSince == nil, (try? d.chainsToCheck(keys: keys)) == true { d.toCheckSince = heightSeen ?? 0 }
    }

    /// Saves the files the topic's messages grew and the state, between syncs; and the height the frames moved the
    /// unshielded rows to.
    public func saveFiles() throws {
        try shielded.saveFiles()
        try dust?.saveFiles()
        try unshielded?.saveIfChanged()
    }

    /// One read of the unshielded outputs: every page of `outputs` and the changes since for a wallet that holds none,
    /// the changes since the synced height otherwise. It never throws: a server without the module leaves `served`
    /// false, any other failure is the part's `problem`, and the shielded and Dust halves are not touched. Returns what
    /// the read did, for a sync's report; nil for a wallet that does not read them, and for a read that was cancelled
    /// (the app's Logout), which changes nothing. Called from the wallet's owner, one call at a time, as a sync is; the
    /// follower takes its end when the work it was part of ends (`Follow.synced`, `Follow.work`, `Follow.releaseFrames`).
    @discardableResult
    public func readUnshielded(_ meter: Meter = Meter()) async -> UnshieldedSummary? {
        guard let half = unshielded else { return nil }
        defer { unshieldedReads += 1 }
        do {
            let read = try await meter.phase("unshielded") { note in
                let done = try await UmbraWallet.readUnshielded(UnshieldedClient(base: server, transport: transport, meter: meter), half)
                note("\(done.kind == "outputs" ? "every output, then the changes since" : "the changes since the synced height"): "
                    + "\(done.rows) row\(done.rows == 1 ? "" : "s") in \(done.pages) page\(done.pages == 1 ? "" : "s"), at height \(done.height)")
                return done
            }
            half.served = true
            half.problem = nil
            see(read.height)
            // A transfer sent whose outputs now show spent, or that the chain can no longer take, frees its marks (the
            // web wallet's `#settleSent("unshielded")` after a read).
            try settleSent(scope: .unshielded)
            return UnshieldedSummary(served: true, read: read)
        } catch is UnshieldedNotServed {
            half.served = false
            half.problem = nil
            return UnshieldedSummary(served: false)
        } catch {
            if Task.isCancelled { return nil }
            // Whatever the failure's text holds, the report and the screens never show the address.
            half.problem = describeError(error).replacingOccurrences(of: half.address, with: "…")
            return UnshieldedSummary(served: half.served, error: half.problem)
        }
    }

    /// The NIGHT rows a dApp's fee allowance counts, read where this wallet lacks what the draft of `transaction` needs
    /// (spec 00105, Decisions 10 and 11; `withNightRows`, as the web wallet's `draftBalance` reads them): the block time
    /// and the flag `registeredForDustGeneration` of the unspent NIGHT rows the library's draft at `now` (seconds since
    /// 1970) counts (`readNightFields`, with `countsNightOf` as the probe). With `since` (the NIGHT rows a first read
    /// left), first one read of the routes as a catch-up for NIGHT a frame missed (`readUnshielded`, which keeps its
    /// failure as the half's `problem`), and nothing more when the rows are still `since`. Nil when the wallet reads no
    /// unshielded rows. Called as `readUnshielded` is, from the wallet's owner, one call at a time.
    ///
    /// `hold` runs the read with the follower's frames held and applies them once it ends (the app model's; by default
    /// the read alone). Once those frames are applied, the NIGHT rows are compared with those the read left (Decision 8),
    /// in a second hold: NIGHT a frame held during the read brought differs (during the read before the draft, a catch-up
    /// the routes brought nothing to, or one that changed other rows), and its fields are read in that hold on the rows
    /// as they now are (the probe, then the fill), once; a catch-up whose rows then differ from `since` drafts again. A
    /// frame that arrives during that hold waits for the next request; a frame's row has no block time and no flag, so it
    /// is read before the draft, which would refuse it for the flag. That read is not a sync: the bound of the syncs is
    /// unchanged. Every look at the rows is made in a hold: this method runs off the owner's actor, where the follower
    /// applies its frames.
    ///
    /// `hold` returns whether the read covers what the socket brought during it (`Follow.releaseFrames`). When it does not
    /// (a frame that waited was lost with the socket, or still waits for the follower's own read), a catch-up reads the
    /// routes once more in the second hold, before that comparison.
    ///
    /// Without `catchUp`, `since` is compared with the rows as they are, with no read of the routes: for a draft refused
    /// for a row without its flag, which a frame applied after the first read brings.
    public func readNightRows(_ transaction: Data, now: UInt64, since: [UnshieldedRow]?, catchUp: Bool = true,
                              hold: (_ read: () async -> Void) async -> Bool = { await $0(); return true }) async -> NightRowsRead? {
        await readNightRows(transaction, now: now, since: since, catchUp: catchUp, parameters: nil, hold: hold)
    }

    /// `readNightRows`, the probe priced with `parameters` (the last sync's when nil).
    public func readNightRows(_ transaction: Data, now: UInt64, since: [UnshieldedRow]?, catchUp: Bool = true, parameters given: JSONValue?,
                              hold: (_ read: () async -> Void) async -> Bool = { await $0(); return true }) async -> NightRowsRead? {
        guard let half = unshielded else { return nil }
        var read = NightRowsRead(changed: false, refusal: nil, rows: since ?? [])
        let covered = await hold { read = await self.readNightRowsHeld(half, transaction, now: now, since: since, catchUp: catchUp, parameters: given) }
        if read.refusal != nil { return read }
        let left = read
        var looked: NightRowsRead?
        _ = await hold {
            if since != nil && catchUp && !covered { await self.readUnshielded() }
            guard self.nightRows(half) != left.rows else { return }
            let fields = await self.readCountedNightFields(half, transaction, now: now, since: nil, parameters: given)
            let after = self.nightRows(half)
            looked = NightRowsRead(changed: since.map { after != $0 } ?? (left.changed || fields.changed), refusal: fields.refusal, rows: after)
        }
        return looked ?? read
    }

    /// `readNightRows`'s read, with the follower's frames held.
    private func readNightRowsHeld(_ half: UnshieldedWallet, _ transaction: Data, now: UInt64, since: [UnshieldedRow]?, catchUp: Bool,
                                   parameters given: JSONValue?) async -> NightRowsRead {
        if let since {
            if catchUp { await readUnshielded() }
            if nightRows(half) == since { return NightRowsRead(changed: false, refusal: nil, rows: since) }
        }
        return await readCountedNightFields(half, transaction, now: now, since: since, parameters: given)
    }

    /// The half's NIGHT rows, spent ones included.
    private func nightRows(_ half: UnshieldedWallet) -> [UnshieldedRow] {
        half.state.outputs.map(\.row).filter { $0.tokenType == nightTokenType }
    }

    /// The fields the draft of `transaction` needs, read where the rows lack them (`readNightFields`, with `countsNightOf`
    /// as the probe); changed against `since` when given, else when the read filled a row.
    private func readCountedNightFields(_ half: UnshieldedWallet, _ transaction: Data, now: UInt64, since: [UnshieldedRow]?,
                                        parameters given: JSONValue?) async -> NightRowsRead {
        let (keys, network, parameters) = (self.keys, self.network, given ?? self.parameters)
        let read = await readNightFields(UnshieldedClient(base: server, transport: transport, meter: Meter()), half) { probed in
            countsNightOf(keys: keys, network: network, parameters: parameters, transaction: transaction, outputs: half.state.outputs, probed: probed,
                          now: now)
        }
        let after = nightRows(half)
        return NightRowsRead(changed: since.map { after != $0 } ?? read.changed, refusal: read.refusal, rows: after)
    }

    /// The unshielded rows and their marks are saved now: after a frame of the topic changed rows, and after a transfer
    /// marked its outputs or took its marks off (`markSent`, `settleSent`).
    func unshieldedChanged() throws {
        try unshielded?.save()
    }

    /// Reads, on demand, where the spent coins were spent (the nullifier table).
    public func readSpendPlaces() async -> SyncReport {
        let meter = Meter()
        let log = LogLines()
        let startedAt = isoNow()
        let error = await keepingStateOnFailure {
            _ = try await UmbraWallet.readSpendPlaces(context(.shielded, meter, log), shielded)
        }
        let report = SyncReport(startedAt: startedAt, kind: "incremental", scanner: scanner.name, phases: meter.phases, totals: meter.totals(),
                                requests: meter.requests, shielded: nil, dust: nil, log: log.all, error: error)
        keep(report, sync: false)
        return report
    }

    /// The timings of the scan on this device, from the last `measureScan`.
    public private(set) var scanMeasurements: [ScanMeasurement] = []

    /// Times the scan on this device: the commitments file held, repeated to each size, with the wallet's own key.
    /// Nothing is sent. Each scanner the wallet's scanner names is timed (the Metal scan alone, when it is used here,
    /// and the CPU's threads); the CPU's threads up to 100,000 entries, as the web wallet's, which times WebGPU beyond
    /// them. Ported from `measureScan` of the web wallet's `src/wallet.ts`.
    @discardableResult
    public func measureScan(sizes: [Int] = [75_000, 250_000, 1_000_000]) async throws -> [ScanMeasurement] {
        let file = shielded.commitments
        if file.isEmpty { throw WalletError("no commitments file is held yet: sync first") }
        var out: [ScanMeasurement] = []
        let scanners = await scanner.measured()
        for size in sizes {
            let timed = scanners.filter { !($0.name.hasPrefix("cpu") && size > 100_000) }
            if timed.isEmpty { continue }
            var entries = [UInt8](repeating: 0, count: size * commitmentEntryBytes)
            var at = 0
            while at < entries.count {
                let count = Swift.min(file.count, entries.count - at)
                entries.replaceSubrange(at..<(at + count), with: file[0..<count])
                at += count
            }
            for scanner in timed {
                let started = monotonicMilliseconds()
                let hits = try await scanner.scan(entries[...], keys: keys, progress: nil)
                let ms = monotonicMilliseconds() - started
                out.append(ScanMeasurement(scanner: scanner.name, entries: size, ms: ms, microsecondsPerEntry: ms * 1000 / Double(size),
                                           matches: hits.count))
            }
        }
        scanMeasurements = out
        return out
    }

    /// Follows new heights through the topics `shielded.generations` and `dust.generations`: each message's
    /// bytes are appended to the files held and compared with the wallet's keys on the device, and what is found is read
    /// privately once the wallet's delay has passed (`update`). A following that runs is stopped first. The owner opens
    /// its socket (`Follow.run`) and runs its work.
    @discardableResult
    public func follow() -> Follow {
        stopFollowing()
        let follow = Follow(wallet: self)
        following = follow
        unshieldedFollowed = false
        return follow
    }

    /// Stops following: the socket closes, and its record is kept, as stopped, for the view.
    public func stopFollowing() {
        guard let follow = following else { return }
        follow.stop()
        stoppedSocket = follow.socketView
        following = nil
        unshieldedFollowed = false
    }

    /// Drops everything this wallet stored for this server, the saved reports and the transfers sent with it, and stops
    /// following. The reports held in memory stay, and are saved again with the next sync's; the transfers sent go (the
    /// app's Full Sync drops what every server gave, so their records would mark coins of a state no longer held).
    public func forget() throws {
        stopFollowing()
        filesAt = (nil, nil)
        served = (nil, nil)
        try shielded.forget()
        try dust?.forget()
        unshielded?.reset()
        try stateFile.delete()
        try journal.delete(reportsKey)
        transfers = []
        try journal.delete(transfersKey(prefix))
    }

    /// The wallet as the screens show it; the Dust is valued at `at`, milliseconds since 1970 (now by default).
    public func view(at: Int64 = currentMilliseconds()) throws -> WalletView {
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
            entries: s.state.scanned, coins: coins, balances: s.balances(), pending: s.state.candidates.count, dust: try dustView(at: at),
            parameters: parameters, prover: prover, node: node, feeReady: try dust.map { try !feeChains(keys: keys, wallet: $0).isEmpty } ?? false,
            tables: try tables(), held: held(), padding: options.padding.rawValue, following: following?.status,
            socket: following?.socketView ?? stoppedSocket, readDelay: readDelay, readIn: readIn, sent: transfers,
            served: served, unshielded: unshieldedView())
    }

    /// The unshielded outputs as the screens show them; nil for a wallet that does not read them.
    private func unshieldedView() -> UnshieldedView? {
        guard let u = unshielded else { return nil }
        let outputs = u.state.outputs.map { o in
            UnshieldedOutputView(intentHash: o.row.intentHash, outputNo: o.row.outputNo, type: o.row.tokenType, value: o.row.value, height: o.row.height,
                                 txIndex: o.row.txIndex, blockTime: o.row.blockTime, spent: o.row.spentHeight != nil, spentHeight: o.row.spentHeight,
                                 spentTransaction: o.row.spentTxIndex, sentIn: o.sentIn)
        }
        let balances = u.balances().map { balance in
            (type: balance.type, value: balance.value,
             spendable: u.spendable(type: balance.type).reduce("0") { addDecimal($0, $1.row.value) })
        }
        return UnshieldedView(address: u.address, served: u.served, problem: u.problem, height: u.state.height, outputs: outputs, balances: balances,
                              topic: following?.unshieldedSubscription ?? .none, inStep: following?.unshieldedInStep ?? false,
                              lastRead: u.lastRead.map { UnshieldedReadView(read: $0.read, at: $0.at) })
    }

    /// The Dust half as the screens show it, valued at `at` (milliseconds): each chain's last coin, what it is worth and
    /// what an empty coin of it gains in a second.
    private func dustView(at: Int64) throws -> DustView? {
        guard let d = dust, let owner = keys.dustPublicKey().map({ [UInt8]($0) }) else { return nil }
        let parameters = try d.state.manifest.map(dustParameters)
        let now = UInt64(at / 1000)
        var balance = "0", cap = "0"
        var chains: [ChainView] = []
        for chain in d.state.chains {
            let parts = try firstCoinRecordParts([UInt8](chain.record))
            var value = "0", perSecond = "0"
            if let parameters, parts.spentTime == nil {
                cap = addDecimal(cap, multiplyDecimal(String(parts.nightValue), parameters.nightDustRatio))
            }
            if let parameters {
                value = try chainValue(owner: owner, chain: chain, now: now, parameters: parameters)
                // An empty coin made now, valued a second later.
                perSecond = try RustDust.updatedValue(ctime: now, initialValue: "0", generation: try generationInfo(owner: owner, record: [UInt8](chain.record)),
                                                      now: now + 1, parameters: parameters)
            }
            balance = addDecimal(balance, value)
            let last = chain.last
            chains.append(ChainView(
                index: chain.index, firstPosition: chain.first.mtIndex, position: last.mtIndex, steps: chain.steps, status: chain.status.rawValue,
                nightValue: String(parts.nightValue), nightSpentTime: parts.spentTime.map { String($0) }, initialValue: last.initialValue,
                ctime: isoString(milliseconds: Int64(last.ctime) * 1000), seq: Int(last.seq), nonce: decimalOfLittleEndian([UInt8](last.nonce)),
                commitment: decimalOfLittleEndian(try RustDust.commitment(try qualified(last, owner: owner))), backingNight: last.backingNight,
                value: value, perSecond: perSecond, commitmentPathHeight: chain.commitmentPathHeight, generationPathHeight: chain.generationPathHeight,
                sentIn: chain.sentIn))
        }
        return DustView(height: d.state.manifest?.height, blockTime: d.state.manifest?.blockTime, eraFirstHeight: d.state.manifest?.eraFirstHeight,
                        chains: chains, balance: balance, cap: cap, at: isoString(milliseconds: at), pending: d.state.candidates.count)
    }

    private func tables() throws -> [TableView] {
        var out: [TableView] = []
        for manifest in [shielded.state.manifest, dust?.state.manifest].compactMap({ $0 }) {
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
        var out = [
            ("shielded: commitments file", s.commitments.count),
            ("shielded: nullifier file", s.nullifiers.count),
            ("shielded: group roots", s.roots.count),
            ("shielded: masks", s.masks.heldBytes),
            ("shielded: group records read", s.groups.values.reduce(0) { $0 + $1.record.count }),
        ]
        if let d = dust {
            out += [
                ("dust: first-coins map", d.map.count),
                ("dust: spend file", d.spendsFile.count),
                ("dust: group roots of both trees", d.roots.count + d.generationRoots.count),
                ("dust: masks", d.masks.heldBytes),
            ]
        }
        // As the web wallet counts them: about 120 bytes a row.
        if let u = unshielded { out.append(("unshielded: output rows", u.state.outputs.count * 120)) }
        return out
    }
}

/// A chain whose last coin can pay a fee now, with what it is worth at the declared time.
public struct FeeChain: Sendable {
    public let chain: DustChain
    /// Specks at `ctime`.
    public let value: String
    /// The declared time a fee paid with it takes: the last Dust sync's block time, seconds since 1970.
    public let ctime: UInt64
    public let height: Int
}

/// The chains whose last coin can pay a fee now, as midnight-wallet's pool holds them: in ascending generation index,
/// those worth 0 included. Each is checked at the last sync, not spent by a transfer sent or held by a dApp's transaction
/// (both mark it, `sentIn`), both its paths read at the last sync's height, its coin made before that height's block
/// time; all are valued at that one time. The Rust library's drafts take them all and choose which pay (spec 00105, F1).
/// Ported from `feeChains` of the web wallet's `src/send/dust.ts` (the rest of that file is sending, phase 8 of the plan).
public func feeChains(keys: WalletKeys, wallet: DustWallet) throws -> [FeeChain] {
    guard let m = wallet.state.manifest, let owner = keys.dustPublicKey().map({ [UInt8]($0) }) else { return [] }
    let ctime = try millisecondsOf(iso: m.blockTime)
    let parameters = try dustParameters(m)
    var out: [FeeChain] = []
    for chain in wallet.state.chains {
        if chain.status != .checked || chain.sentIn != nil { continue }
        if chain.commitmentPath == nil || chain.generationPath == nil { continue }
        if chain.commitmentPathHeight != m.height || chain.generationPathHeight != m.height { continue }
        if Int64(chain.last.ctime) * 1000 > ctime { continue }
        let value = try chainValue(owner: owner, chain: chain, now: UInt64(ctime / 1000), parameters: parameters)
        out.append(FeeChain(chain: chain, value: value, ctime: UInt64(ctime / 1000), height: m.height))
    }
    return out.sorted { $0.chain.index < $1.chain.index }
}

/// Something a draft would use that is not synced (Decision 8 of spec 00105): its module, and what it is and why, in
/// words.
public struct Unsynced: Equatable, Sendable {
    public let module: SyncModule
    public let why: String

    public init(module: SyncModule, why: String) {
        self.module = module
        self.why = why
    }
}

/// The entry of a module the server does not serve (`404`): it cannot be synced.
func notServedWhy(_ module: SyncModule) -> String {
    module == .shielded ? "the server does not serve mod-shielded (404): the coins cannot be synced"
        : "the server does not serve mod-dust (404): the Dust chains cannot be synced"
}

/// The entry of a Dust half no private read of which passed yet.
let dustNotSyncedYet = "the wallet's Dust has not synced yet"

/// What a draft uses that is still not synced after the syncs for its paths (`Wallet.syncFor`): each coin or chain and
/// why, the syncs run, and the last one's failure.
public struct NotSynced: Error, CustomStringConvertible, Sendable {
    public let missing: [Unsynced]
    public let syncs: Int
    /// The last sync's failure, when it failed.
    public let failed: String?

    public init(missing: [Unsynced], syncs: Int, failed: String?) {
        self.missing = missing
        self.syncs = syncs
        self.failed = failed
    }

    /// Each coin (by position) or chain (by generation index) and why, the syncs and the last one's failure.
    public var message: String {
        missing.map(\.why).joined(separator: "; ") + after(failed.map { "; the last failed: \($0)" } ?? "")
    }

    /// The same for a dApp's page, which is not told the positions of the wallet's coins or the indexes of its Dust
    /// chains, nor a sync's failure (it may name them): how many of each are not synced, a module not served, the
    /// syncs, and whether the last failed.
    public var forPage: String {
        // The entries that name no coin and no chain.
        let plain = [notServedWhy(.shielded), notServedWhy(.dust), dustNotSyncedYet]
        var parts = missing.map(\.why).filter { plain.contains($0) }
        let named = missing.filter { !plain.contains($0.why) }
        let coins = named.filter { $0.module == .shielded }.count
        let chains = named.filter { $0.module == .dust }.count
        if coins > 0 { parts.append("\(coins) coin\(coins == 1 ? "" : "s") not synced") }
        if chains > 0 { parts.append("\(chains) Dust chain\(chains == 1 ? "" : "s") not synced") }
        return parts.joined(separator: "; ") + after(failed == nil ? "" : ", the last of which failed")
    }

    public var description: String { message }

    private func after(_ last: String) -> String {
        syncs == 0 ? "" : " (after \(syncs) sync\(syncs == 1 ? "" : "s") for the paths\(last))"
    }
}

/// A module's answer that the server does not serve it: `404` in the core's envelope (no module route answers the path,
/// or a file route of no module). The web wallet's `notServed`.
func notServed(_ error: Error) -> Bool {
    if let answer = error as? RouteAnswerError, case let .server(status, _, _) = answer { return status == 404 }
    return false
}

/// What a throwing body gave, as a value.
func outcome<T>(_ body: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await body()) } catch { return .failure(error) }
}

/// The time now as `toISOString` writes it: `2026-11-30T12:34:56.789Z`.
func isoNow() -> String {
    isoString(milliseconds: currentMilliseconds())
}

/// Milliseconds since 1970 now, as JavaScript's `Date.now()`.
public func currentMilliseconds() -> Int64 {
    var t = timespec()
    clock_gettime(CLOCK_REALTIME, &t)
    return Int64(t.tv_sec) * 1000 + Int64(t.tv_nsec) / 1_000_000
}

/// A time in milliseconds since 1970 as `toISOString` writes it: `2026-11-30T12:34:56.789Z`.
public func isoString(milliseconds: Int64) -> String {
    var seconds = time_t(milliseconds >= 0 ? milliseconds / 1000 : (milliseconds - 999) / 1000)
    let ms = Int(milliseconds - Int64(seconds) * 1000)
    var parts = tm()
    gmtime_r(&seconds, &parts)
    return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", Int(parts.tm_year) + 1900, Int(parts.tm_mon) + 1, Int(parts.tm_mday),
                  Int(parts.tm_hour), Int(parts.tm_min), Int(parts.tm_sec), ms)
}

/// Milliseconds since 1970 of a time as `Date.parse` reads `2026-12-01T01:42:30Z` or `2026-12-01T01:42:30.123Z`.
public func millisecondsOf(iso text: String) throws -> Int64 {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = text.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
    guard let date = formatter.date(from: text) else { throw WalletError("not a time: \(text)") }
    return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

/// A non-negative integer of little-endian bytes in decimal, as JavaScript's `bigint.toString()`.
public func decimalOfLittleEndian(_ bytes: [UInt8]) -> String {
    var number = Array(bytes.reversed().drop { $0 == 0 })
    if number.isEmpty { return "0" }
    var digits: [UInt8] = []
    while !number.isEmpty {
        var remainder = 0
        var next: [UInt8] = []
        next.reserveCapacity(number.count)
        for byte in number {
            let value = remainder * 256 + Int(byte)
            let q = value / 10
            remainder = value % 10
            if !next.isEmpty || q > 0 { next.append(UInt8(q)) }
        }
        digits.append(UInt8(48 + remainder))
        number = next
    }
    return String(decoding: digits.reversed(), as: UTF8.self)
}

/// Compares two non-negative decimal integers: negative, zero or positive.
func compareDecimal(_ a: String, _ b: String) -> Int {
    let x = a.drop { $0 == "0" }, y = b.drop { $0 == "0" }
    if x.count != y.count { return x.count < y.count ? -1 : 1 }
    return x == y ? 0 : (x < y ? -1 : 1)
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
