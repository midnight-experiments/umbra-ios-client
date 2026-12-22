// The transfer fixture of the UI tests, in Debug builds only (`-UmbraUITestTransferFixture`): a live `Wallet` that holds
// the last sync of a made-up chain, so the Send sheet can build, prove and submit a real transaction with no server and
// no secret. The chain is the one `scripts/transfer-web-wallet.mts` makes with the web wallet's own code
// (`Tests/UmbraWalletTests/Fixtures/transfer-web-wallet.json`, bundled into Debug builds only): a mnemonic from fixed
// entropy, the network `local-test`, four shielded coins of two tokens, one Dust chain, the ledger parameters, the time
// of its last block. Everything in it is public. A transaction it builds and proves is accepted by the native ledger
// verifier against that chain's state (`transfer-state.bin`), which is how the UI tests check what the stand-in node
// received.
//
// - **Its store**: the wallet's own, as a live wallet's (`FileStorage` when Config keeps synced data): at its first
//   opening it is seeded with the chain's last sync; after that it reads what it stored, the coins' marks and the
//   transfers sent among it, so a relaunch shows them again and Logout deletes them.
// - **Its time** is the chain's (`now` of the fixture, a second after its last block): a transfer is dated then, so its
//   Dust spend is within the time the chain takes it, whatever today's date.
// - **Its unshielded outputs**, while the wallet reads its unshielded tokens (the Wallet screen's switch): the chain the
//   web wallet's code made has none, so four NIGHT outputs are made up (5, 2, 1.5 and 0.5 NIGHT, intent hashes from
//   fixed text), synced to the chain's last height. The ledger's checks of an unshielded transfer (`checkWellFormed`)
//   read no ledger state, so a transfer of them passes those checks, the stand-in node takes it, and the native ledger
//   verifier would refuse it against the chain's state: those outputs are not in it.
// - **Its sync** reads no server: it is where "the height that holds a transfer arrives". For each transfer the node put
//   in a block whose coins or unshielded outputs are not seen spent yet, it marks them spent at that height, adds the
//   change as a new coin or output of the wallet's, and moves the Dust chain past the spend; then the wallet settles its
//   transfers as after any sync and its read of the unshielded routes (`settleSent`). A refused transfer, or one never
//   put in a block, changes nothing.
// - **A write refused** (`-UmbraUITestRefuseWrite <which>`): its store refuses one of a transfer's writes, as a full disk
//   would: `record`, the record written before the submission; `marks`, the marks at the node's first status;
//   `status`, the record's "submitted" after them. Once only; every other write goes through.
// - **Paths that wait** (`-UmbraUITestPathsWait`): the coins and the Dust chain a draft uses are not synced, as a live
//   wallet's whose groups did not fit the last sync's calls (Decision 8 of spec 00105), until a sync for their paths
//   (`syncFor`, the transfer's step Paths, the connector's draft): before it, `notSynced` names them and a draft
//   refuses "sync again". Once per launch. With `-UmbraUITestPathsSyncFails` too, that sync never passes: `syncFor`
//   throws `NotSynced` after the bound's 3 syncs, the last failed, as a live wallet's behind a server that keeps
//   failing; with `-UmbraUITestPathsHeldMessage` as well, the paths are read by the time it throws, as what a message
//   held during those syncs changes once applied (the chosen coin spent, others synced). `-UmbraUITestPathsSyncs <n>`:
//   the n-th sync passes (1 by default). `-UmbraUITestPathsWaitAgain`: once passed, the paths wait again at the second
//   check after it, which is step Build's (the first is step Paths' own), as a Night record a message applied between
//   the two steps rewrites.
// - **NIGHT a dApp's registration counts** (`-UmbraUITestNightRow <row JSON>`, spec 00105, Decisions 10 and 11): the
//   wallet reads its unshielded tokens and holds that row as a topic's frame brings it, with no block time and no flag
//   `registeredForDustGeneration`; the fixture's own unshielded routes give it whole (`FixtureNightRoutes`), so the
//   connector's read of the rows a dApp's fee counts (`readNightRows`) runs as a live wallet's. With
//   `-UmbraUITestNightRowsFail` those routes answer `500`. With `-UmbraUITestNightRowInHeldFrame` the wallet does not
//   hold the row at first: a frame held during the connector's catch-up brings it, once, applied as that read ends,
//   where the model releases the frames (Decision 8). Without the flag the wallet reads no rows for a dApp's fee.
// - **A chain that dismisses less** (`-UmbraUITestSlowToDismiss`, spec 00105, Decision 13): the ledger parameters with
//   the least time to dismiss lowered from 15 ms to 5 ms and the time a byte from 2 µs to 0.016 µs, so a dApp's deploy
//   takes longer to dismiss than the chain allows and its draft is refused.

#if DEBUG
import Foundation
import PsClient
import UmbraClient
import UmbraWallet

final class TransferFixtureWallet: OpenWallet {
    static let argument = "-UmbraUITestTransferFixture"

    let wallet: Wallet
    private let fixture: JSONValue
    /// The chain's time, milliseconds since 1970.
    private let now: Int64
    private let parameters: JSONValue
    private var reports: [SyncReport] = []
    /// The store, which refuses writes while told to; the write to refuse (`-UmbraUITestRefuseWrite`), until refused.
    private let store: RefusingStore
    private var refuse: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-UmbraUITestRefuseWrite"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }()

    /// The route's row of `-UmbraUITestNightRow`, and whether its routes fail (`-UmbraUITestNightRowsFail`).
    private static let nightRow: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-UmbraUITestNightRow"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }()
    private static let nightRowsFail = ProcessInfo.processInfo.arguments.contains("-UmbraUITestNightRowsFail")
    /// Whether a frame held during the catch-up brings the row (`-UmbraUITestNightRowInHeldFrame`), until it has.
    private var nightRowFrameDue = ProcessInfo.processInfo.arguments.contains("-UmbraUITestNightRowInHeldFrame")

    /// `parameters` with the ledger's limit on the time to dismiss lowered (`-UmbraUITestSlowToDismiss`): at least 5 ms
    /// (15 ms) and 0.016 µs a byte (2 µs), both picoseconds in SCALE's compact form, side by side.
    private static func slowToDismiss(_ parameters: JSONValue) throws -> JSONValue {
        guard let hex = parameters["parameters"]?.string else { throw WalletError("the transfer fixture holds no ledger parameters") }
        var bytes = try Bytes.fromHex(String(hex.dropFirst(2)))
        let limits = try Bytes.fromHex("02127a00" + "0700d6117e03")
        let at = (0...(bytes.count - limits.count)).filter { i in limits.indices.allSatisfy { bytes[i + $0] == limits[$0] } }
        guard at.count == 1 else { throw WalletError("the transfer fixture's limits on the time to dismiss are not found once") }
        bytes.replaceSubrange(at[0]..<at[0] + limits.count, with: try Bytes.fromHex("02000100" + "0700f2052a01"))
        return .object([("parameters", .string("0x" + Bytes.hex(bytes)))])
    }

    init(server: String, options: WalletOptions, storage: Storage) throws {
        guard let url = Bundle.main.url(forResource: "transfer-web-wallet", withExtension: "json") else {
            throw WalletError("the transfer fixture is not in this build")
        }
        fixture = try JSON.value(String(decoding: try Data(contentsOf: url), as: UTF8.self))
        var o = options
        o.network = fixture["network"]?.string ?? "local-test"
        guard let secret = fixture["secret"]?.string, let seconds = fixture["now"]?.int, let parameters = fixture["sync"]?["parameters"] else {
            throw WalletError("the transfer fixture lacks its secret, time or parameters")
        }
        now = Int64(seconds) * 1000
        self.parameters = ProcessInfo.processInfo.arguments.contains("-UmbraUITestSlowToDismiss") ? try Self.slowToDismiss(parameters) : parameters
        store = RefusingStore(storage)
        if let row = Self.nightRow {
            o.unshielded = true
            let routes = try FixtureNightRoutes(row: row, height: fixture["sync"]!["shielded"]!["manifest"]!["height"]!.int!, failing: Self.nightRowsFail)
            wallet = try Wallet.withKeys(server: server, keys: try keysFromSecret(secret), options: o, storage: store, transport: routes)
        } else {
            wallet = try Wallet.withKeys(server: server, keys: try keysFromSecret(secret), options: o, storage: store)
        }
        if !wallet.synced { try seed() }
        try seedUnshielded()
    }

    // MARK: - the chain's last sync

    private func hex(_ value: JSONValue?) throws -> Data {
        guard let text = value?.string else { throw WalletError("the transfer fixture holds no hex where one is expected") }
        return Data(try Bytes.fromHex(text))
    }

    /// A record of the wallet's state made from its `Codable` form (its fields are not public one by one).
    private func decoded<T: Decodable>(_ type: T.Type, _ object: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: try JSONSerialization.data(withJSONObject: object))
    }

    private func dustCoin(_ j: JSONValue) throws -> [String: Any] {
        ["initialValue": j["initialValue"]!.string!, "nonce": try hex(j["nonce"]).base64EncodedString(), "seq": j["seq"]!.int!,
         "ctime": j["ctime"]!.int!, "backingNight": j["backingNight"]!.string!, "mtIndex": j["mtIndex"]!.int!]
    }

    /// Writes the chain's last sync into the wallet's store, as a sync would leave it. The manifests' fields a transfer
    /// does not read and the store's writer asks for (each file's entry size, an etag, the Dust tree's size and open
    /// root) are made up.
    private func seed() throws {
        let etag = String(repeating: "0", count: 64)
        let s = fixture["sync"]!["shielded"]!, m = s["manifest"]!
        wallet.shielded.state.genesis = m["genesis"]!.string!
        wallet.shielded.state.manifest = Manifest(
            module: .shielded, format: manifestFormat, genesis: m["genesis"]!.string!, height: m["height"]!.int!, blockHash: etag,
            blockTime: m["blockTime"]!.string!, oldestHeight: m["height"]!.int!, globalTtl: 0, eraFirstHeight: nil, parameters: nil, profile: .ipirSp1,
            names: ["commitments": NameEntry(fileBytes: 36, entries: m["names"]!["commitments"]!["entries"]!.int!, etag: etag),
                    "paths": NameEntry(fileBytes: 32, root: m["names"]!["paths"]!["root"]!.string!, openRoot: m["names"]!["paths"]!["openRoot"]!.string!,
                                       etag: etag)])
        for g in s["groups"]!.array! {
            wallet.shielded.groups[g["group"]!.int!] = try decoded(GroupRecord.self, ["record": try hex(g["record"]).base64EncodedString(),
                                                                                    "full": g["full"]!.bool!, "height": g["height"]!.int!])
        }
        wallet.shielded.roots = [UInt8](try hex(s["roots"]))
        wallet.shielded.state.coins = try s["coins"]!.array!.map { c in
            try decoded(WalletCoin.self, ["position": c["position"]!.int!, "commitment": c["commitment"]!.string!, "nonce": c["nonce"]!.string!,
                                          "type": c["type"]!.string!, "value": c["value"]!.string!, "nullifier": c["nullifier"]!.string!,
                                          "foundAt": c["foundAt"]!.int!, "spentEntries": [Int](), "cleanReads": [Int](), "pathHeight": c["pathHeight"]!.int!])
        }
        let d = fixture["sync"]!["dust"]!, dm = d["manifest"]!, p = dm["parameters"]!
        guard let dust = wallet.dust else { throw WalletError("the transfer fixture's wallet has no Dust half") }
        dust.state.genesis = dm["genesis"]!.string!
        dust.state.eraFirstHeight = dm["eraFirstHeight"]!.int!
        let paths = dm["names"]!["paths"]!["root"]!.string!, generation = dm["names"]!["generation-paths"]!["root"]!.string!
        dust.state.manifest = Manifest(
            module: .dust, format: manifestFormat, genesis: dm["genesis"]!.string!, height: dm["height"]!.int!, blockHash: etag,
            blockTime: dm["blockTime"]!.string!, oldestHeight: dm["height"]!.int!, globalTtl: 0, eraFirstHeight: dm["eraFirstHeight"]!.int!,
            parameters: UmbraClient.DustParameters(nightDustRatio: UInt64(p["nightDustRatio"]!.string!)!, generationDecayRate: UInt64(p["generationDecayRate"]!.string!)!,
                                                   dustGracePeriodSeconds: UInt64(p["dustGracePeriodSeconds"]!.string!)!),
            profile: .ipirSp1,
            names: ["paths": NameEntry(fileBytes: 32, leaves: 2, root: paths, openRoot: paths, etag: etag),
                    "generation-paths": NameEntry(fileBytes: 32, root: generation, openRoot: generation, etag: etag)])
        dust.state.chains = try d["chains"]!.array!.map { j in
            try decoded(DustChain.self, [
                "index": j["index"]!.int!, "record": try hex(j["record"]).base64EncodedString(), "first": try dustCoin(j["first"]!),
                "last": try dustCoin(j["last"]!), "steps": j["steps"]!.int!, "status": j["status"]!.string!,
                "commitmentPathHeight": j["commitmentPathHeight"]!.int!, "generationPathHeight": j["generationPathHeight"]!.int!,
                "commitmentPath": try j["commitmentPath"]!.array!.map { try hex($0).base64EncodedString() },
                "generationPath": try j["generationPath"]!.array!.map { try hex($0).base64EncodedString() },
            ])
        }
        try wallet.saveHalves()
    }

    /// The made-up NIGHT outputs, when the wallet reads its unshielded tokens and has none stored yet: synced to the
    /// chain's last height, as a read of the unshielded routes would leave them.
    private func seedUnshielded() throws {
        guard let half = wallet.unshielded, half.state.height == nil else { return }
        let m = fixture["sync"]!["shielded"]!["manifest"]!
        let height = m["height"]!.int!
        half.state.outputs = ["5000000", "2000000", "1500000", "500000"].enumerated().map { i, value in
            UnshieldedOutput(row: UnshieldedRow(intentHash: Bytes.sha256Hex(Array("transfer fixture unshielded output \(i)".utf8)), outputNo: 0,
                                                tokenType: nightTokenType, value: value, height: height - 10 + i, txIndex: 0,
                                                blockTime: m["blockTime"]!.string!, spentHeight: nil, spentTxIndex: nil))
        }
        if !nightRowFrameDue, let framed = try Self.framedNightRow() { half.state.outputs.append(framed) }
        half.state.height = height
        half.state.hash = String(repeating: "0", count: 64)
        try wallet.saveHalves()
    }

    // MARK: - OpenWallet

    func currentState(version: Int, scanSetup: String?) throws -> WalletState {
        WalletState(view: try wallet.view(at: now), reports: reports, lastFull: reports.last { $0.kind == "first" },
                    lastIncremental: reports.last { $0.kind == "incremental" }, lastUpdate: nil, synced: wallet.synced,
                    scanner: "cpu (transfer fixture)", scanSetup: nil, scanMeasurements: [], version: version)
    }

    /// The height that holds each transfer arrives: its coins or unshielded outputs spent at that height, its change a new
    /// coin or output, its Dust chain past the spend; then the wallet settles its transfers. Reads no server.
    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async -> SyncReport {
        var log: [String] = ["Transfer fixture of the UI tests: no server is read; the heights that hold the transfers sent arrive."]
        var error: String?
        do {
            for t in wallet.transfers {
                guard let height = t.height else { continue }
                if t.isUnshielded {
                    if let line = try unshieldedArrives(t, height: height) { log.append(line) }
                    continue
                }
                let marked = wallet.shielded.state.coins.indices.filter { wallet.shielded.state.coins[$0].sentIn == t.hash }
                if marked.isEmpty { continue }
                for i in marked {
                    var coin = wallet.shielded.state.coins[i]
                    coin.spentEntries = [height]
                    coin.spend = .placed(height: height, transactionIndex: 0, entry: height)
                    coin.pathHeight = nil
                    wallet.shielded.state.coins[i] = coin
                }
                if let change = t.change {
                    let position = (wallet.shielded.state.coins.map(\.position).max() ?? 0) + 1
                    let made = Bytes.sha256Hex(Array("transfer fixture change \(t.hash)".utf8))
                    wallet.shielded.state.coins.append(try decoded(WalletCoin.self, [
                        "position": position, "commitment": made, "nonce": made, "type": t.type, "value": change,
                        "nullifier": Bytes.sha256Hex(Array("transfer fixture change nullifier \(t.hash)".utf8)), "foundAt": height,
                        "spentEntries": [Int](), "cleanReads": [Int](),
                    ]))
                }
                // The chain's coin was spent by the fee: as the Dust sync does when it walks past a spend, the mark goes.
                if let dust = wallet.dust {
                    for i in dust.state.chains.indices where dust.state.chains[i].sentIn == t.hash { dust.state.chains[i].sentIn = nil }
                }
                log.append("Height \(height) arrived: \(marked.count) coin(s) of \(t.hash.prefix(16))… spent\(t.change.map { ", change \($0) received" } ?? "").")
            }
            try wallet.saveHalves()
            // As a sync does: its settling, then the read of the unshielded routes and theirs.
            try wallet.settleSent(now: now)
            if wallet.unshielded != nil { try wallet.settleSent(now: now, scope: .unshielded) }
        } catch let failure {
            error = describeError(failure)
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        var phase = PhaseCost(phase: "transfer fixture · heights")
        phase.ms = 300
        phase.note = "no request"
        let report = SyncReport(startedAt: isoString(milliseconds: currentMilliseconds()), kind: reports.isEmpty ? "first" : "incremental",
                                scanner: "cpu (transfer fixture)", phases: [phase], totals: CostTotals(), requests: [], shielded: nil, dust: nil,
                                log: log, error: error)
        reports.append(report)
        progress?(report.phases)
        return report
    }

    /// The height that holds the unshielded transfer `t` arrives: the outputs it marked show spent at `height`, its change
    /// is a new output of the wallet's, and its Dust chain is past the spend. Nil when it marked no output still unspent.
    private func unshieldedArrives(_ t: SentTransfer, height: Int) throws -> String? {
        guard let half = wallet.unshielded else { return nil }
        let marked = half.state.outputs.indices.filter { half.state.outputs[$0].sentIn == t.hash && half.state.outputs[$0].row.spentHeight == nil }
        if marked.isEmpty { return nil }
        for i in marked {
            half.state.outputs[i].row.spentHeight = height
            half.state.outputs[i].row.spentTxIndex = 0
        }
        if let change = t.change {
            // The change is the intent's second output: the payment is its first.
            half.state.outputs.append(UnshieldedOutput(row: UnshieldedRow(
                intentHash: Bytes.sha256Hex(Array("transfer fixture unshielded change \(t.hash)".utf8)), outputNo: 1, tokenType: t.type, value: change,
                height: height, txIndex: 0, blockTime: isoString(milliseconds: now), spentHeight: nil, spentTxIndex: nil)))
        }
        half.state.height = max(half.state.height ?? 0, height)
        if let dust = wallet.dust {
            for i in dust.state.chains.indices where dust.state.chains[i].sentIn == t.hash { dust.state.chains[i].sentIn = nil }
        }
        return "Height \(height) arrived: \(marked.count) unshielded output(s) of \(t.hash.prefix(16))… spent"
            + "\(t.change.map { ", change \($0) received" } ?? "")."
    }

    /// Nothing is read: the fixture sends no request, and has no update between its syncs.
    func updateFiles() async {}

    func readSpends() async -> SyncReport { await syncNow(progress: nil) }

    func timeScan() async throws {
        throw WalletError("the transfer fixture holds no commitments file to scan")
    }

    func forgetData() throws {
        try wallet.forget()
        try seed()
        try seedUnshielded()
    }

    func moved(server: String, options: WalletOptions, storage: Storage, scanner: UmbraWallet.Scanner) throws -> OpenWallet {
        let moved = try TransferFixtureWallet(server: server, options: options, storage: storage)
        moved.reports = reports
        return moved
    }

    var syncedAt: Int64? { reports.isEmpty ? nil : currentMilliseconds() }

    var hasParameters: Bool { true }

    /// Whether what a draft uses waits for a sync of its paths (`-UmbraUITestPathsWait`), until `syncFor`.
    private var pathsWait = ProcessInfo.processInfo.arguments.contains("-UmbraUITestPathsWait")

    /// Whether the paths are read by the time the failed syncs' refusal comes (`-UmbraUITestPathsHeldMessage`).
    private let pathsHeldMessage = ProcessInfo.processInfo.arguments.contains("-UmbraUITestPathsHeldMessage")

    /// The sync for the paths that passes, counted over the launch (`-UmbraUITestPathsSyncs <n>`).
    private let pathsSyncToPass: Int = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-UmbraUITestPathsSyncs"), i + 1 < arguments.count, let n = Int(arguments[i + 1]) else { return 1 }
        return n
    }()
    private var pathsSyncsRun = 0

    /// The checks to come before the paths wait again once (`-UmbraUITestPathsWaitAgain`); nil when they will not.
    private var pathsAgainIn: Int?
    private var pathsWaitAgain = ProcessInfo.processInfo.arguments.contains("-UmbraUITestPathsWaitAgain")

    /// Nothing is read: the fixture's coins and Dust count as synced, but while their paths wait (`pathsWait`).
    func notSynced(_ request: TransferRequest?) -> [Unsynced] {
        if let left = pathsAgainIn {
            pathsAgainIn = left <= 1 ? nil : left - 1
            if left <= 1 { pathsWait = true }
        }
        guard pathsWait else { return [] }
        let dust = Unsynced(module: .dust, why: "Dust chain 0: its Night record has no generation path at the sync's height")
        guard let request, let coin = wallet.shielded.state.coins.first(where: { $0.type == Bytes.hex(request.tokenType) }) else { return [dust] }
        return [Unsynced(module: .shielded, why: "the coin at position \(coin.position): its group was not read yet"), dust]
    }

    /// Whether the sync for the paths fails each time (`-UmbraUITestPathsSyncFails`).
    private let pathsSyncFails = ProcessInfo.processInfo.arguments.contains("-UmbraUITestPathsSyncFails")

    /// The syncs for the paths while they wait, as `Wallet.syncFor` runs them (`after` already run, `Wallet.pathSyncs` at
    /// most); they read no server. The `pathsSyncToPass`-th passes; failing (`pathsSyncFails`), each fails and the paths
    /// still wait, but with `pathsHeldMessage`, read by the time `NotSynced` is thrown.
    func syncFor(_ request: TransferRequest?, after: Int) async throws -> Int {
        var syncs = after
        var failed: String?
        while pathsWait && syncs < Wallet.pathSyncs {
            syncs += 1
            pathsSyncsRun += 1
            if pathsSyncFails {
                failed = "the fixture's sync for the paths fails"
            } else if pathsSyncsRun >= pathsSyncToPass {
                pathsWait = false
                failed = nil
            }
        }
        if pathsWait {
            let missing = notSynced(request)
            if pathsHeldMessage { pathsWait = false }
            throw NotSynced(missing: missing, syncs: syncs, failed: failed)
        }
        if pathsWaitAgain && syncs > after {
            pathsWaitAgain = false
            pathsAgainIn = 2
        }
        return syncs
    }

    /// A draft's refusal while the paths wait, as a live wallet's draft refuses a coin whose group was not read.
    private func pathsRead() throws {
        if pathsWait { throw WalletError("the wallet has not read the paths this draft uses: sync again") }
    }

    func transferNow() -> Int64 { now }

    func draft(_ request: TransferRequest, now: UInt64) throws -> DraftedTransfer {
        try pathsRead()
        return try draftTransfer(keys: wallet.keys, inputs: try transferInputs(keys: wallet.keys, shielded: wallet.shielded, dust: wallet.dust,
                                                                        network: wallet.network, parameters: parameters, request: request, now: now))
    }

    func draftUnshielded(_ request: TransferRequest, now: UInt64) throws -> DraftedUnshieldedTransfer {
        try pathsRead()
        return try draftUnshieldedTransfer(keys: wallet.keys, inputs: try unshieldedTransferInputs(
            keys: wallet.keys, unshielded: wallet.unshielded, dust: wallet.dust, network: wallet.network, parameters: parameters, request: request,
            now: now))
    }

    func markSent(_ hash: String?, positions: [Int], outputs: [String], chains: [Int]) throws {
        try refusing("marks", when: hash != nil) { try wallet.markSent(hash, positions: positions, outputs: outputs, chains: chains) }
    }

    func record(_ transfer: SentTransfer) throws {
        let first = !wallet.transfers.contains { $0.hash == transfer.hash }
        let which = first ? "record" : transfer.status == .submitted ? "status" : ""
        try refusing(which, when: true) { try wallet.record(transfer) }
    }

    /// Runs `body` with the store refusing every write, when `which` is the write to refuse and it was not refused yet.
    private func refusing(_ which: String, when: Bool, _ body: () throws -> Void) throws {
        guard when, refuse == which else { return try body() }
        refuse = nil
        store.refusing = true
        defer { store.refusing = false }
        try body()
    }

    func draftDappBalance(_ transaction: Data, now: UInt64) throws -> DraftedDappBalance {
        try pathsRead()
        return try UmbraWallet.draftDappBalance(keys: wallet.keys, dust: wallet.dust, network: wallet.network, parameters: parameters,
                                                transaction: transaction, night: wallet.nightOutputs(now: now), now: now)
    }

    /// As `Wallet.draftDappBalanceBeforeSync`: while the paths wait, only a fee the Dust the transaction carries pays
    /// whole is drafted, with no chain offered.
    func draftDappBalanceBeforeSync(_ transaction: Data, now: UInt64) throws -> DraftedDappBalance? {
        if notSynced(nil).isEmpty { return try draftDappBalance(transaction, now: now) }
        return try draftCarriedDappBalance(keys: wallet.keys, network: wallet.network, parameters: parameters, transaction: transaction,
                                           night: wallet.nightOutputs(now: now), now: now)
    }

    /// Its rows are made up and it reads no server: none read again.
    func readNightRows(_ transaction: Data, now: UInt64, since: [UnshieldedRow]?, catchUp: Bool,
                       hold: (_ read: () async -> Void) async -> Bool) async -> NightRowsRead? {
        guard Self.nightRow != nil else { return nil }
        return await wallet.readNightRows(transaction, now: now, since: since, catchUp: catchUp, parameters: parameters) { read in
            await withoutActuallyEscaping(read) { read in
                await hold {
                    await read()
                    // The frame held during the catch-up's read, applied as the frames are released.
                    if since != nil, self.nightRowFrameDue, let half = self.wallet.unshielded, let framed = try? Self.framedNightRow() {
                        self.nightRowFrameDue = false
                        half.state.outputs.append(framed)
                        try? self.wallet.saveHalves()
                    }
                }
            }
        }
    }

    /// The row of `-UmbraUITestNightRow` as a topic's frame brings it: no block time, no flag. Nil without the argument.
    private static func framedNightRow() throws -> UnshieldedOutput? {
        guard let json = nightRow else { return nil }
        let j = try JSON.value(json)
        func hex(_ name: String) -> String { String((j[name]?.string ?? "").dropFirst(2)) }
        guard let outputNo = j["outputNo"]?.int, let value = j["value"]?.string, let at = j["height"]?.string.flatMap({ Int($0) }) else {
            throw WalletError("-UmbraUITestNightRow is not a row of the unshielded routes")
        }
        return UnshieldedOutput(row: UnshieldedRow(intentHash: hex("intentHash"), outputNo: outputNo, tokenType: hex("tokenType"), value: value,
                                                   height: at, txIndex: j["txIndex"]?.int ?? 0, blockTime: nil, spentHeight: nil, spentTxIndex: nil))
    }
}

/// A store that refuses writes and deletions while `refusing` is set, as a full disk's would.
private final class RefusingStore: Storage {
    private let base: Storage
    var refusing = false

    init(_ base: Storage) { self.base = base }

    func read(_ key: String) throws -> Data? { try base.read(key) }

    func write(_ key: String, _ value: Data) throws {
        if refusing { throw WalletError("the store refused the write, as the UI test asked") }
        try base.write(key, value)
    }

    func delete(_ key: String) throws {
        if refusing { throw WalletError("the store refused the deletion, as the UI test asked") }
        try base.delete(key)
    }

    func keys(prefix: String) throws -> [String] { try base.keys(prefix: prefix) }
}
/// The unshielded routes of the transfer fixture with `-UmbraUITestNightRow`: its row, whole, in every answer that
/// reaches it (`changes` above a height below the row's, or `outputs`), at the chain's last height; `500` with
/// `-UmbraUITestNightRowsFail`. Any other path answers `404`. Reaches no server.
private final class FixtureNightRoutes: HTTPTransport {
    let row: String
    let rowHeight: Int
    let height: Int
    let failing: Bool

    init(row: String, height: Int, failing: Bool) throws {
        guard let at = try JSON.value(row)["height"]?.string.flatMap({ Int($0) }) else {
            throw WalletError("-UmbraUITestNightRow is not a row of the unshielded routes")
        }
        self.row = row
        rowHeight = at
        self.height = height
        self.failing = failing
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.url.path
        func json(_ status: Int, _ body: String) -> HTTPResponse {
            HTTPResponse(status: status, headers: ["content-type": "application/json"], body: Data(body.utf8))
        }
        guard path == "/unshielded/changes" || path == "/unshielded/outputs" else {
            return json(404, #"{"error":{"code":"not-found","message":"\#(path)"}}"#)
        }
        if failing { return json(500, #"{"error":{"code":"internal","message":"the transfer fixture's routes fail"}}"#) }
        let since = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "since" }?.value.flatMap { Int($0) }
        let rows = since.map { rowHeight > $0 } ?? true ? row : ""
        return json(200, #"{"height":"\#(height)","hash":"0x\#(String(repeating: "0", count: 64))","outputs":[\#(rows)],"nextCursor":null}"#)
    }
}
#endif
