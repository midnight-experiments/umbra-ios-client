// The fixture wallet of the UI tests, in Debug builds only: a wallet whose coins, Dust chains and sync report are made
// up here, so the tests can open a token's rows, a coin's details and the Send form's checks without a secret. The UI
// tests start the app with `-UmbraUITestFixture`; a Release build has no such argument.
//
// Its keys are those of the BIP-39 test phrase of 32 zero bytes of entropy ("abandon … art", published in the BIP-39
// test vectors, not a secret), so its addresses are real addresses of that phrase; everything else (positions,
// commitments, values, heights, requests) is invented, and no request is sent. It does not follow new heights: no
// socket is opened for it. Launched with `-UmbraUITestFixtureFollowing` too, it shows a made-up following instead (a
// socket's record connected, a delay of 5 blocks before a private read, and one coin found 2 heights ago and waiting
// for it), for the incoming banner's "in N blocks" and the status while following.
//
// Its coins are made up, so it cannot build a transfer: the Send sheet's review works, and Send now says why it goes no
// further. The UI tests of sending use the transfer fixture (`TransferFixture.swift`), whose chain is made up too but
// whole. Its sync takes 0.3 s, or the seconds `-UmbraUITestFixtureSyncSeconds <s>` gives, so a test can see the sync
// that opening Send starts and the review waiting for it.

#if DEBUG
import Foundation
import PsClient
import UmbraClient
import UmbraWallet

final class FixtureWallet: OpenWallet {
    /// The BIP-39 test phrase of 32 zero bytes of entropy.
    static let mnemonic = Array(repeating: "abandon", count: 23).joined(separator: " ") + " art"

    static let height = 3_652_800
    private let server: String
    private var options: WalletOptions
    private let addresses: WalletAddressesView
    private let walletId: String
    private var reports: [SyncReport] = []
    /// The last report of kind `first`, and the last incremental sync's, as the live wallet keeps them (the fixture saves
    /// nothing).
    private var lastFull: SyncReport? { reports.last { $0.kind == "first" } }
    private var lastIncremental: SyncReport? { reports.last(where: isIncrementalSync) }
    private var forgotten = false
    private var measurements: [ScanMeasurement] = []
    /// Whether it shows the made-up following (`-UmbraUITestFixtureFollowing`).
    private let following = ProcessInfo.processInfo.arguments.contains("-UmbraUITestFixtureFollowing")
    /// Whether the made-up following's coin is due for its private read (`-UmbraUITestFixtureReadDue`): a delay of 0.
    private let readDue = ProcessInfo.processInfo.arguments.contains("-UmbraUITestFixtureReadDue")

    init(server: String, options: WalletOptions) throws {
        self.server = server
        self.options = options
        let keys = try keysFromSecret(Self.mnemonic)
        addresses = try keys.addressesView(network: options.network)
        walletId = keys.walletId()
    }

    /// A made-up 32-byte value in hex, the same for the same name.
    private static func hex(_ name: String) -> String {
        Bytes.sha256Hex(Array("fixture \(name)".utf8))
    }

    private static let usdc = "a5c902be8fff1a0c3f10a926b24c3eaa8a93215535915b5af47d2c6a59febab5"
    private static let pss = "ccfdc19774aea0e419bc53a6e65e0d13792e858dde64c7383ca4586aebb96975"
    private static let eth = "087d1d5d35316e7e25a1b069ac302742547d784f46410deb4d20266fd3ea9f1f"

    private func coin(_ position: Int, _ type: String, _ value: String, spentAt: Int? = nil, pathHeight: Int? = FixtureWallet.height) -> CoinView {
        CoinView(position: position, commitment: Self.hex("commitment \(position)"), nullifier: Self.hex("nullifier \(position)"), type: type,
                 nonce: Self.hex("nonce \(position)"), value: value, spent: spentAt != nil, spentHeight: spentAt, spentTransaction: spentAt.map { _ in 0 },
                 foundAt: Self.height, pathHeight: spentAt == nil ? pathHeight : nil, sentIn: nil, groupReadFull: true)
    }

    private var coins: [CoinView] {
        if forgotten { return [] }
        return [
            coin(69_990, Self.usdc, "5000000", spentAt: 3_652_700),
            coin(70_001, Self.usdc, "12500000"),
            coin(70_010, Self.usdc, "750000"),
            coin(70_020, Self.pss, "100000000"),
            // Its group is not read yet: it is not spendable until a sync reads it.
            coin(70_030, Self.eth, "10000000000000000", pathHeight: nil),
        ]
    }

    private func chain(_ index: Int, steps: Int) -> ChainView {
        ChainView(index: index, firstPosition: 20_000 + index, position: 20_000 + index + steps * 1000, steps: steps, status: "checked",
                  nightValue: "1000000000", nightSpentTime: nil, initialValue: "25000000000000000000", ctime: "2026-11-30T12:00:00.000Z", seq: steps,
                  nonce: "1234567890", commitment: "9876543210", backingNight: Self.hex("night \(index)"), value: "25000000000000000000",
                  perSecond: "9645061728395", commitmentPathHeight: Self.height, generationPathHeight: Self.height, sentIn: nil)
    }

    private var report: SyncReport {
        var phases: [PhaseCost] = []
        func phase(_ name: String, requests: Int, calls: Int, up: Int, down: Int, ms: Double, note: String) {
            var p = PhaseCost(phase: name)
            p.requests = requests
            p.calls = calls
            p.bytesUp = up
            p.bytesDown = down
            p.ms = ms
            p.networkMs = ms / 2
            p.note = note
            phases.append(p)
        }
        phase("height", requests: 1, calls: 0, up: 0, down: 0, ms: 1, note: "the server at \(Self.height): every file is read as of height \(Self.height)")
        phase("shielded · files", requests: 2, calls: 0, up: 0, down: 3_170_000, ms: 20, note: "76,098 entries")
        phase("shielded · scan", requests: 0, calls: 0, up: 0, down: 0, ms: 1_238, note: "5 candidates")
        phase("shielded · manifest", requests: 1, calls: 0, up: 0, down: 2_400, ms: 6, note: "height \(Self.height)")
        phase("shielded · read coins", requests: 1, calls: 1, up: 482_736, down: 45_600, ms: 97, note: "5 coins settled")
        phase("dust · walk", requests: 0, calls: 0, up: 0, down: 0, ms: 8, note: "2 chains")
        phase("parameters", requests: 1, calls: 0, up: 0, down: 700, ms: 1, note: "shieldedRootTtl 1209600 s")
        let requests = [
            RequestLog(phase: "height", method: "GET", path: "mod-shielded/file/commitments", status: 416, bytesUp: 0, bytesDown: 0, ms: 1),
            RequestLog(phase: "shielded · files", method: "GET", path: "mod-shielded/\(Self.height)/file/commitments", status: 206, bytesUp: 0, bytesDown: 2_740_000,
                       ms: 9),
            RequestLog(phase: "shielded · files", method: "GET", path: "mod-shielded/\(Self.height)/file/nullifiers", status: 206, bytesUp: 0, bytesDown: 430_000,
                       ms: 4),
            RequestLog(phase: "shielded · manifest", method: "GET", path: "mod-shielded/\(Self.height)/manifest", status: 200, bytesUp: 0, bytesDown: 2_400, ms: 3),
            RequestLog(phase: "shielded · read coins", method: "POST", path: "mod-shielded/\(Self.height)/query/commitments?counts=8", status: 200,
                       bytesUp: 482_736, bytesDown: 45_600, ms: 40),
            RequestLog(phase: "parameters", method: "GET", path: "core-ledger-parameters/v1/parameters", status: 200, bytesUp: 0, bytesDown: 700, ms: 1),
        ]
        let totals = phases.reduce(into: CostTotals()) {
            $0.requests += $1.requests
            $0.calls += $1.calls
            $0.bytesUp += $1.bytesUp
            $0.bytesDown += $1.bytesDown
            $0.ms += $1.ms
            $0.networkMs += $1.networkMs
        }
        return SyncReport(startedAt: isoString(milliseconds: currentMilliseconds()), kind: reports.isEmpty || forgotten ? "first" : "incremental",
                          scanner: "cpu (fixture)",
                          phases: phases, totals: totals, requests: requests, shielded: nil, dust: nil,
                          log: ["Fixture wallet of the UI tests: these figures are made up, and no request was sent."], error: nil)
    }

    func currentState(version: Int, scanSetup: String?) throws -> WalletState {
        let coins = self.coins
        var balances: [(type: String, value: String)] = []
        for c in coins where !c.spent {
            if let i = balances.firstIndex(where: { $0.type == c.type }) {
                balances[i].value = addDecimal(balances[i].value, c.value)
            } else {
                balances.append((c.type, c.value))
            }
        }
        let synced = !reports.isEmpty && !forgotten
        let dust = DustView(height: synced ? Self.height : nil, blockTime: "2026-12-01T00:00:00Z", eraFirstHeight: 3_400_000,
                            chains: synced ? [chain(1051, steps: 0), chain(1052, steps: 42)] : [], balance: synced ? "50000000000000000000" : "0",
                            at: isoString(milliseconds: currentMilliseconds()), pending: 0)
        let parameters: JSONValue = .object([
            ("height", .string(String(Self.height))), ("globalTtl", .string("1209600")), ("shieldedRootTtl", .string("1209600")),
            ("dust", .object([("nightDustRatio", .string("5000000000")), ("generationDecayRate", .string("8267")),
                              ("dustGracePeriodSeconds", .string("10800"))])),
            ("feePrices", .object([("overallPrice", .number(JSONNumber(10))), ("readFactor", .number(JSONNumber(0.5)))])),
        ])
        let view = WalletView(
            walletId: walletId, server: server, network: options.network, addresses: addresses, genesis: preprodGenesis,
            shieldedHeight: synced ? Self.height : nil, shieldedBlockTime: "2026-12-01T00:00:00Z", entries: synced ? 76_098 : 0,
            coins: synced ? coins : [], balances: synced ? balances : [], pending: 0, dust: dust, parameters: synced ? parameters : nil,
            prover: options.prover, node: options.node, feeReady: synced,
            tables: synced ? [
                TableView(module: "mod-shielded", name: "commitments", records: 76_098, tables: 1, rows: 8192, cols: 2048, requestBytes: 77_860,
                          answerBytes: 5_700),
                TableView(module: "mod-dust", name: "paths", records: 199_977, tables: 2, rows: 10_240, cols: 2048, requestBytes: 92_196,
                          answerBytes: 5_700),
            ] : [],
            held: [("shielded: commitments file", synced ? 2_739_528 : 0), ("dust: spend file", synced ? 1_974_647 : 0)],
            padding: options.sync.padding.rawValue)
        guard following, synced else {
            return WalletState(view: view, reports: reports, lastFull: lastFull, lastIncremental: lastIncremental, lastUpdate: nil, synced: synced,
                               scanner: "cpu (fixture)", scanSetup: nil, scanMeasurements: measurements, version: version)
        }
        return WalletState(view: followingView(view), reports: reports, lastFull: lastFull, lastIncremental: lastIncremental, lastUpdate: nil,
                           synced: synced,
                           scanner: "cpu (fixture)", scanSetup: nil, scanMeasurements: measurements, version: version)
    }

    /// The view with a made-up following: connected, a delay of 5 blocks, and one coin found in a height's entries 2
    /// heights ago, read privately in 3 blocks.
    private func followingView(_ v: WalletView) -> WalletView {
        let at = isoString(milliseconds: currentMilliseconds())
        func message(_ topic: String, _ height: Int, _ entries: [(String, Int)], _ outcome: SocketOutcome) -> SocketMessageView {
            SocketMessageView(topic: topic, height: height, entries: entries, outcome: outcome)
        }
        let h = Self.height
        let log = [
            SocketFrameView(at: at, type: "subscribed", bytes: 101, height: nil, messages: []),
            SocketFrameView(at: at, type: "height", bytes: 446, height: h + 1, messages: [
                message("mod-shielded.generations", h + 1, [("commitments", 72), ("nullifiers", 0)], .applied),
                message("mod-dust.generations", h + 1, [("first-coins", 0), ("first-coins-changes", 0), ("spends", 0)], .applied),
            ]),
            SocketFrameView(at: at, type: "height", bytes: 360, height: h + 2, messages: [
                message("mod-shielded.generations", h + 2, [("commitments", 36), ("nullifiers", 7)], .applied),
                message("mod-dust.generations", h + 2, [("first-coins", 0), ("first-coins-changes", 0), ("spends", 0)], .applied),
            ]),
        ]
        let socket = SocketView(url: "ws://127.0.0.1:10540", state: .connected, since: at, topics: ["mod-shielded.generations", "mod-dust.generations"],
                                frames: 2, bytes: 907, gaps: 0, shieldedHeight: h + 2, dustHeight: h + 2, inStep: true, tailReads: 0, steps: 0, log: log,
                                lastFrame: "{\"type\":\"height\",\"height\":\"\(h + 3)\",\"messages\":[…]} (made up)")
        return WalletView(walletId: v.walletId, server: v.server, network: v.network, addresses: v.addresses, genesis: v.genesis, shieldedHeight: v.shieldedHeight,
                          shieldedBlockTime: v.shieldedBlockTime, entries: v.entries + 3, coins: v.coins, balances: v.balances, pending: 1, dust: v.dust,
                          parameters: v.parameters, prover: v.prover, node: v.node, feeReady: v.feeReady, tables: v.tables, held: v.held, padding: v.padding,
                          following: FollowingStatus(connected: true, inStep: true, shieldedHeight: h + 2, dustHeight: h + 2, frames: 2, gaps: 0),
                          socket: socket, readDelay: readDue ? 0 : 5, readIn: readDue ? 0 : 3)
    }

    /// How long a sync takes: 0.3 s, or `-UmbraUITestFixtureSyncSeconds <s>`.
    private var syncNanoseconds: UInt64 {
        let arguments = ProcessInfo.processInfo.arguments
        if let i = arguments.firstIndex(of: "-UmbraUITestFixtureSyncSeconds"), i + 1 < arguments.count, let s = Double(arguments[i + 1]), s >= 0 {
            return UInt64(s * 1e9)
        }
        return 300_000_000
    }

    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async -> SyncReport {
        try? await Task.sleep(nanoseconds: syncNanoseconds)
        // A full sync after its data was dropped, as the live wallet's.
        let r = report
        forgotten = false
        reports.append(r)
        progress?(r.phases)
        return r
    }

    /// Nothing is read: the fixture sends no request.
    func updateFiles() async {}

    func readSpends() async -> SyncReport {
        let r = report
        reports.append(r)
        return r
    }

    func timeScan() async throws {
        measurements = [ScanMeasurement(scanner: "cpu (fixture)", entries: 75_000, ms: 1_200, microsecondsPerEntry: 16, matches: 0)]
    }

    func forgetData() throws {
        forgotten = true
    }

    func moved(server: String, options: WalletOptions, storage: Storage, scanner: UmbraWallet.Scanner) throws -> OpenWallet {
        let moved = try FixtureWallet(server: server, options: options)
        moved.reports = reports
        return moved
    }

    var syncedAt: Int64? { reports.isEmpty ? nil : currentMilliseconds() }

    var hasParameters: Bool { true }

    func transferNow() -> Int64 { currentMilliseconds() }

    func draft(_ request: TransferRequest, now: UInt64) throws -> DraftedTransfer {
        throw WalletError("this fixture wallet's coins are made up, with no paths to a root: it cannot build a transfer")
    }

    func markSent(_ hash: String?, positions: [Int], chain: Int?) throws {}

    func record(_ transfer: SentTransfer) throws {}
}
#endif
