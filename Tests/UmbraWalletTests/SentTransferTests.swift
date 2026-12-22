// The transfers sent (`Send/SentTransfer.swift`) and the steps around a submission (`Send/Sending.swift`), over the
// synthetic chain of made-up keys of `TransferTests` (`Fixtures/transfer-web-wallet.json`), seeded into a wallet whose
// store is then read back as a new launch reads it:
//
// - a record kept and read back with the wallet's data, a record replaced by its hash, Logout's deletion and Full Sync's
//   (`forget`) taking it;
// - the marks on the coins and the Dust chains a transfer spends, kept over a new launch, and taken off after a refusal;
// - settling after a sync (the web wallet's `#settleSent`): a coin seen spent unmarked and the record `spent`, a transfer
//   past its `goodUntil` freeing its coins and its chains and the record `expired`, nothing changed before either;
// - a transfer whose fee two chains pay (spec 00105, F1): both marked, freed and settled; a record kept when a fee took
//   one chain (`feeChain`) read as a list of one;
// - a dApp's fee netting the Dust its transaction carries (spec 00105, Decision 6, `Fixtures/dapp-carried.json`): the
//   chains pay the rest, or none when that Dust covers the fee, and the transaction is then sealed alone;
// - the node's verdicts that mean a root expired, and the check before a submission;
// - the view's JSON carrying the records in `send.sent`.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

final class SentTransferTests: XCTestCase {
    static let fixture: JSONValue = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/transfer-web-wallet.json")
        return try! JSON.value(String(decoding: try! Data(contentsOf: url), as: UTF8.self))
    }()

    static func hex(_ value: JSONValue?) throws -> [UInt8] {
        guard let text = value?.string else { throw WalletError("not hex: \(String(describing: value))") }
        return try Bytes.fromHex(text)
    }

    private static func dustCoin(_ j: JSONValue) throws -> DustCoin {
        DustCoin(initialValue: j["initialValue"]!.string!, nonce: Data(try hex(j["nonce"])), seq: UInt32(j["seq"]!.int!), ctime: UInt64(j["ctime"]!.int!),
                 backingNight: j["backingNight"]!.string!, mtIndex: j["mtIndex"]!.int!)
    }

    /// A wallet of the synthetic chain's made-up mnemonic, over `storage`, holding that chain's last sync as a sync would
    /// leave it, written to `storage`. With `unshielded`, it reads its unshielded tokens (none read yet). With
    /// `feeCase`, its Dust is that fee case's of the fixture (its chains and their roots) in place of the sync's.
    static func seeded(_ storage: Storage, unshielded: Bool = false, feeCase: String? = nil, transport: HTTPTransport? = nil) throws -> Wallet {
        let f = fixture
        var options = WalletOptions()
        options.network = f["network"]!.string!
        options.unshielded = unshielded
        let wallet = try transport.map { try Wallet.open(server: "http://stand-in", secret: f["secret"]!.string!, options: options, storage: storage, transport: $0) }
            ?? Wallet.open(server: "http://127.0.0.1:1", secret: f["secret"]!.string!, options: options, storage: storage)
        let s = f["sync"]!["shielded"]!, m = s["manifest"]!
        // What a manifest's writer asks of each name beside what the chain gives: its file's entry size and an etag.
        let etag = String(repeating: "0", count: 64)
        wallet.shielded.state.genesis = m["genesis"]!.string!
        wallet.shielded.state.manifest = Manifest(
            module: .shielded, format: manifestFormat, genesis: m["genesis"]!.string!, height: m["height"]!.int!, blockHash: String(repeating: "0", count: 64),
            blockTime: m["blockTime"]!.string!, oldestHeight: m["height"]!.int!, globalTtl: 0, eraFirstHeight: nil, parameters: nil, profile: .ipirSp1,
            names: ["commitments": NameEntry(fileBytes: 36, entries: m["names"]!["commitments"]!["entries"]!.int!, etag: etag),
                    "paths": NameEntry(fileBytes: 32, root: m["names"]!["paths"]!["root"]!.string!, openRoot: m["names"]!["paths"]!["openRoot"]!.string!,
                                       etag: etag)])
        for g in s["groups"]!.array! {
            wallet.shielded.groups[g["group"]!.int!] = GroupRecord(record: Data(try hex(g["record"])), full: g["full"]!.bool!, height: g["height"]!.int!)
        }
        wallet.shielded.roots = try hex(s["roots"])
        wallet.shielded.state.coins = s["coins"]!.array!.map { c in
            WalletCoin(position: c["position"]!.int!, commitment: c["commitment"]!.string!, nonce: c["nonce"]!.string!, type: c["type"]!.string!,
                       value: c["value"]!.string!, nullifier: c["nullifier"]!.string!, foundAt: c["foundAt"]!.int!, spentEntries: [], spend: nil,
                       cleanReads: [], pathHeight: c["pathHeight"]!.int!, sentIn: nil)
        }
        let d = try feeCase.map { name in try XCTUnwrap(f["feeCases"]!.array!.first { $0["name"]?.string == name }) } ?? f["sync"]!["dust"]!
        let dm = d["manifest"]!, p = dm["parameters"]!
        let dust = wallet.dust!
        dust.state.genesis = dm["genesis"]!.string!
        dust.state.eraFirstHeight = dm["eraFirstHeight"]!.int!
        dust.state.manifest = Manifest(
            module: .dust, format: manifestFormat, genesis: dm["genesis"]!.string!, height: dm["height"]!.int!, blockHash: String(repeating: "0", count: 64),
            blockTime: dm["blockTime"]!.string!, oldestHeight: dm["height"]!.int!, globalTtl: 0, eraFirstHeight: dm["eraFirstHeight"]!.int!,
            parameters: UmbraClient.DustParameters(nightDustRatio: UInt64(p["nightDustRatio"]!.string!)!, generationDecayRate: UInt64(p["generationDecayRate"]!.string!)!,
                                                   dustGracePeriodSeconds: UInt64(p["dustGracePeriodSeconds"]!.string!)!),
            profile: .ipirSp1,
            // The fields the writer asks for and a transfer does not read (the tree's size, the open group's root) are
            // made up: the chain's one Dust coin is at index 1.
            names: ["paths": NameEntry(fileBytes: 32, leaves: 2, root: dm["names"]!["paths"]!["root"]!.string!,
                                       openRoot: dm["names"]!["paths"]!["root"]!.string!, etag: etag),
                    "generation-paths": NameEntry(fileBytes: 32, root: dm["names"]!["generation-paths"]!["root"]!.string!,
                                                  openRoot: dm["names"]!["generation-paths"]!["root"]!.string!, etag: etag)])
        dust.state.chains = try d["chains"]!.array!.map { j in
            DustChain(index: j["index"]!.int!, record: Data(try hex(j["record"])), first: try dustCoin(j["first"]!), last: try dustCoin(j["last"]!),
                      steps: j["steps"]!.int!, status: DustChainStatus(rawValue: j["status"]!.string!)!,
                      commitmentPathHeight: j["commitmentPathHeight"]?.int, generationPathHeight: j["generationPathHeight"]?.int,
                      commitmentPath: try j["commitmentPath"]?.array.map { try $0.map { Data(try hex($0)) } },
                      generationPath: try j["generationPath"]?.array.map { try $0.map { Data(try hex($0)) } }, sentIn: nil)
        }
        try wallet.saveHalves()
        return wallet
    }

    /// The same store opened again, as at a new launch.
    static func reopened(_ storage: Storage, like wallet: Wallet) throws -> Wallet {
        var options = WalletOptions()
        options.network = wallet.network
        options.unshielded = wallet.unshielded != nil
        return try Wallet.withKeys(server: wallet.server, keys: wallet.keys, options: options, storage: storage)
    }

    private static func record(_ hash: String, positions: [Int], chains: [Int] = [1], goodUntil: String = "2026-12-02T03:00:20.000Z") -> SentTransfer {
        SentTransfer(hash: hash, at: "2026-12-02T00:01:21.000Z", type: String(repeating: "0", count: 64), amount: "1500000",
                     to: fixture["recipient"]!.string!, fee: "1603812893287250", feeChains: chains, goodUntil: goodUntil, status: .submitted,
                     positions: positions, change: "200000")
    }

    /// The fee case of the fixture whose fee two chains pay: the smaller, worth less than the fee, taken whole first.
    private static let twoChains = "coins worth less than the fee taken first, completed by the next"

    /// The synthetic chain's state written and read back whole: what the app's transfer fixture relies on over a launch.
    func testTheSeededChainIsReadBackAsWritten() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertTrue(again.synced)
        XCTAssertEqual(again.shielded.state.coins, wallet.shielded.state.coins)
        XCTAssertEqual(again.shielded.groups, wallet.shielded.groups)
        XCTAssertEqual(again.shielded.roots, wallet.shielded.roots)
        XCTAssertEqual(again.dust?.state.chains, wallet.dust?.state.chains)
        XCTAssertEqual(again.shielded.state.manifest?.height, 1000)
        // A transfer drafts from what was read back as from the chain itself.
        let t = Self.fixture["transfers"]![0]!["inputs"]!["request"]!
        let request = TransferRequest(tokenType: Data(try Self.hex(t["type"])), amount: t["amount"]!.string!, to: t["to"]!.string!)
        let inputs = try transferInputs(keys: again.keys, shielded: again.shielded, dust: again.dust, network: again.network,
                                        parameters: Self.fixture["sync"]!["parameters"]!, request: request, now: UInt64(Self.fixture["now"]!.int!))
        let drafted = try draftTransfer(keys: again.keys, inputs: inputs)
        defer { drafted.clear() }
        XCTAssertEqual(drafted.review.inputs.map(\.position), [3, 6])
        XCTAssertEqual(drafted.review.change, "200000")
    }

    /// A record is kept with the wallet's data and read back at a new launch; one with the same hash replaces it; the
    /// store's deletion of the wallet (Logout) takes it with the rest.
    func testRecordsAreKeptWithTheWalletsData() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        XCTAssertEqual(wallet.transfers, [])
        var r = Self.record("aa", positions: [3, 6])
        try wallet.record(r)
        r.status = .finalized
        r.inBlock = SentBlock(hash: "0xb1", height: 1001)
        r.finalized = SentBlock(hash: "0xb1", height: 1001)
        try wallet.record(r)
        try wallet.record(Self.record("bb", positions: [1]))
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(again.transfers.map(\.hash), ["aa", "bb"])
        XCTAssertEqual(again.transfers[0], r)
        XCTAssertEqual(again.transfers[0].height, 1001)
        XCTAssertNotNil(try storage.read("\(wallet.storagePrefix)/transfers.json"))
        // The view carries them, and its JSON in `send.sent`.
        let sent = try again.view().json["send"]?["sent"]?.array
        XCTAssertEqual(sent?.count, 2)
        XCTAssertEqual(sent?[0]["status"]?.string, "finalized")
        XCTAssertEqual(sent?[0]["finalized"]?["height"]?.int, 1001)
        try Wallet.deleteStored(walletId: wallet.keys.walletId(), storage: storage)
        XCTAssertNil(try storage.read("\(wallet.storagePrefix)/transfers.json"))
        XCTAssertEqual(try storage.keys(prefix: "wallet/"), [])
    }

    /// The marks a transfer puts on its coins and chain are kept over a new launch, keep them from the next transfer,
    /// and come off after a refusal.
    func testMarksKeepTheCoinsFromTheNextTransferUntilTakenOff() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        let type = String(repeating: "0", count: 64)
        XCTAssertEqual(spendable(wallet.shielded, type: type).map(\.position), [1, 3, 6])
        XCTAssertEqual(try feeChains(keys: wallet.keys, wallet: wallet.dust!).map(\.chain.index), [1])
        try wallet.markSent("aa", positions: [3, 6], chains: [1])
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(spendable(again.shielded, type: type).map(\.position), [1])
        XCTAssertEqual(again.shielded.state.coins.filter { $0.sentIn == "aa" }.map(\.position), [3, 6])
        XCTAssertEqual(try feeChains(keys: again.keys, wallet: again.dust!).count, 0, "the chain pays the transfer sent")
        XCTAssertEqual(try again.view().coins.filter { $0.sentIn == "aa" }.count, 2)
        // A refusal: the marks off, the coins and the chain free again.
        try again.markSent(nil, positions: [3, 6], chains: [1])
        let third = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(spendable(third.shielded, type: type).map(\.position), [1, 3, 6])
        XCTAssertEqual(try feeChains(keys: third.keys, wallet: third.dust!).map(\.chain.index), [1])
    }

    /// A record whose write fails leaves the records in memory as they were, a new one and one replacing another alike
    /// (spec 00105, D6); marks whose save fails stay in memory, so the running wallet does not offer their coins again.
    func testAFailedWriteLeavesTheRecordsAsTheyWere() throws {
        let storage = RefusingStorage()
        let wallet = try Self.seeded(storage)
        let kept = Self.record("aa", positions: [3, 6])
        try wallet.record(kept)
        storage.refusing = true
        XCTAssertThrowsError(try wallet.record(Self.record("bb", positions: [1])))
        var replaced = kept
        replaced.status = .finalized
        XCTAssertThrowsError(try wallet.record(replaced))
        XCTAssertEqual(wallet.transfers, [kept])
        XCTAssertThrowsError(try wallet.markSent("aa", positions: [3, 6], chains: [1]))
        XCTAssertEqual(spendable(wallet.shielded, type: String(repeating: "0", count: 64)).map(\.position), [1])
        XCTAssertEqual(try feeChains(keys: wallet.keys, wallet: wallet.dust!).count, 0)
        storage.refusing = false
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(again.transfers, [kept])
        XCTAssertEqual(spendable(again.shielded, type: String(repeating: "0", count: 64)).map(\.position), [1, 3, 6], "the marks were not saved")
    }

    /// D6's record kept before the submission ends: a sync that settles it meanwhile is not undone by the record's
    /// update at the end.
    func testAnUpdateKeepsWhatTheSettlingFound() throws {
        let wallet = try Self.seeded(MemoryStorage())
        let submitted = Self.record("aa", positions: [3, 6])
        try wallet.record(submitted)
        try wallet.markSent("aa", positions: [3, 6], chains: [1])
        for i in wallet.shielded.state.coins.indices where [3, 6].contains(wallet.shielded.state.coins[i].position) {
            wallet.shielded.state.coins[i].spentEntries = [7]
        }
        XCTAssertTrue(try wallet.settleSent(now: try millisecondsOf(iso: "2026-12-02T00:05:00Z")))
        var finalized = submitted
        finalized.status = .finalized
        try wallet.record(finalized)
        XCTAssertEqual(wallet.transfers[0].status, .finalized)
        XCTAssertEqual(wallet.transfers[0].settled, "spent")
    }

    /// Settling: nothing changes while the coins are not seen spent and the time is good; a coin seen spent is unmarked
    /// and the record says `spent`; the chain stays marked until its own sync walks past it or the time runs out, and the
    /// record keeps `spent`.
    func testACoinSeenSpentIsSettled() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        try wallet.record(Self.record("aa", positions: [3, 6]))
        try wallet.markSent("aa", positions: [3, 6], chains: [1])
        let before = try millisecondsOf(iso: "2026-12-02T00:05:00Z")
        XCTAssertFalse(try wallet.settleSent(now: before))
        XCTAssertEqual(wallet.shielded.state.coins.filter { $0.sentIn == "aa" }.count, 2)
        XCTAssertNil(wallet.transfers[0].settled)
        // A sync sees both coins' nullifiers in the nullifier file: they are spent.
        for i in wallet.shielded.state.coins.indices where [3, 6].contains(wallet.shielded.state.coins[i].position) {
            wallet.shielded.state.coins[i].spentEntries = [7]
        }
        XCTAssertTrue(try wallet.settleSent(now: before))
        XCTAssertEqual(wallet.shielded.state.coins.filter { $0.sentIn != nil }.count, 0)
        XCTAssertEqual(wallet.transfers[0].settled, "spent")
        XCTAssertEqual(wallet.dust?.state.chains[0].sentIn, "aa")
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(again.transfers[0].settled, "spent")
        XCTAssertEqual(again.shielded.state.coins.filter { $0.sentIn != nil }.count, 0)
        // Past its time, the chain is freed; the record keeps what was found first.
        XCTAssertTrue(try again.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:21Z")))
        XCTAssertNil(again.dust?.state.chains[0].sentIn)
        XCTAssertEqual(again.transfers[0].settled, "spent")
    }

    /// A transfer that never reached a block: once the chain can no longer take it, its coins and chain are free again,
    /// unspent, and the record says `expired`.
    func testATransferThatNeverArrivedFreesItsCoins() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        try wallet.record(Self.record("aa", positions: [3, 6]))
        try wallet.markSent("aa", positions: [3, 6], chains: [1])
        XCTAssertFalse(try wallet.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:20Z")), "not past goodUntil yet")
        XCTAssertTrue(try wallet.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:21Z")))
        XCTAssertEqual(wallet.shielded.state.coins.filter { $0.sentIn != nil }.count, 0)
        XCTAssertEqual(wallet.shielded.state.coins.filter(\.isSpent).count, 0)
        XCTAssertNil(wallet.dust?.state.chains[0].sentIn)
        XCTAssertEqual(wallet.transfers[0].settled, "expired")
        XCTAssertEqual(spendable(wallet.shielded, type: String(repeating: "0", count: 64)).map(\.position), [1, 3, 6])
        XCTAssertEqual(try Self.reopened(storage, like: wallet).transfers[0].settled, "expired")
    }

    /// A transfer whose fee two chains pay: the draft names both; the record keeps both, in the order taken, over a new
    /// launch; both are marked, so no chain can pay the next transfer; a refusal frees both; a sync's settling past the
    /// transfer's time frees both; a coin seen spent first leaves both held until then.
    func testATransferPaidByTwoChainsMarksAndSettlesBoth() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage, feeCase: Self.twoChains)
        let type = String(repeating: "0", count: 64)
        XCTAssertEqual(try feeChains(keys: wallet.keys, wallet: wallet.dust!).map(\.chain.index), [0, 1])
        let request = TransferRequest(tokenType: Data(try Self.hex(.string(type))), amount: "400000", to: Self.fixture["recipient"]!.string!)
        let inputs = try transferInputs(keys: wallet.keys, shielded: wallet.shielded, dust: wallet.dust, network: wallet.network,
                                        parameters: Self.fixture["sync"]!["parameters"]!, request: request, now: UInt64(Self.fixture["now"]!.int!))
        let drafted = try draftTransfer(keys: wallet.keys, inputs: inputs)
        drafted.clear()
        let chains = drafted.review.feeChains.map { Int($0.chain) }
        XCTAssertEqual(chains, [0, 1])
        let positions = drafted.review.inputs.map { Int($0.position) }
        let r = Self.record("aa", positions: positions, chains: chains)
        try wallet.record(r)
        try wallet.markSent("aa", positions: positions, chains: chains)
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(again.transfers[0].feeChains, [0, 1])
        XCTAssertEqual(again.dust?.state.chains.map(\.sentIn), ["aa", "aa"])
        XCTAssertEqual(try feeChains(keys: again.keys, wallet: again.dust!).count, 0, "both chains pay the transfer sent")
        XCTAssertEqual(try again.view().json["send"]?["sent"]?.array?.first?["feeChains"]?.array, [.number(JSONNumber(0)), .number(JSONNumber(1))])
        XCTAssertThrowsError(try transferInputs(keys: again.keys, shielded: again.shielded, dust: again.dust, network: again.network,
                                                parameters: Self.fixture["sync"]!["parameters"]!, request: request, now: UInt64(Self.fixture["now"]!.int!)))
        // A refusal: both free again.
        try again.markSent(nil, positions: positions, chains: chains)
        XCTAssertEqual(try feeChains(keys: again.keys, wallet: again.dust!).map(\.chain.index), [0, 1])
        XCTAssertEqual(try Self.reopened(storage, like: wallet).dust?.state.chains.map(\.sentIn), [nil, nil])
        // Marked again; its coins seen spent: the coins settle, both chains stay held until the time runs out.
        try again.markSent("aa", positions: positions, chains: chains)
        for i in again.shielded.state.coins.indices where positions.contains(again.shielded.state.coins[i].position) {
            again.shielded.state.coins[i].spentEntries = [7]
        }
        XCTAssertTrue(try again.settleSent(now: try millisecondsOf(iso: "2026-12-02T00:05:00Z")))
        XCTAssertEqual(again.transfers[0].settled, "spent")
        XCTAssertEqual(again.dust?.state.chains.map(\.sentIn), ["aa", "aa"])
        XCTAssertTrue(try again.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:21Z")))
        XCTAssertEqual(again.dust?.state.chains.map(\.sentIn), [nil, nil])
        XCTAssertEqual(try feeChains(keys: again.keys, wallet: again.dust!).map(\.chain.index), [0, 1])
        // One that never arrived: past its time, both chains free again and the record `expired`.
        let third = try Self.seeded(MemoryStorage(), feeCase: Self.twoChains)
        try third.record(Self.record("bb", positions: positions, chains: chains))
        try third.markSent("bb", positions: positions, chains: chains)
        XCTAssertFalse(try third.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:20Z")), "not past goodUntil yet")
        XCTAssertTrue(try third.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:21Z")))
        XCTAssertEqual(third.dust?.state.chains.map(\.sentIn), [nil, nil])
        XCTAssertEqual(third.transfers[0].settled, "expired")
    }

    /// The fee of a dApp's transaction (the example counter's deploy on this chain, `Fixtures/dapp-counter.json`) from
    /// two chains that can pay: the library is given both and takes them smallest first, the smaller whole; with one
    /// chain that cannot pay, it refuses in its own words, as `InsufficientFunds`.
    func testADappFeeIsPaidByTheChainsTheLibraryChooses() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/dapp-counter.json")
        let dapp = try JSON.value(String(decoding: try Data(contentsOf: url), as: UTF8.self))
        let deploy = Data(try Bytes.fromHex(dapp["deploy"]!.string!))
        let now = UInt64(Self.fixture["now"]!.int!)
        let wallet = try Self.seeded(MemoryStorage(), feeCase: Self.twoChains)
        let pool = try feeChains(keys: wallet.keys, wallet: wallet.dust!)
        XCTAssertEqual(pool.map(\.chain.index), [0, 1])
        let parameters = Self.fixture["sync"]!["parameters"]!
        func draft() throws -> DraftedDappBalance {
            try draftDappBalance(keys: wallet.keys, dust: wallet.dust, network: wallet.network, parameters: parameters, transaction: deploy,
                                 night: wallet.nightOutputs(now: now), now: now)
        }
        let drafted = try draft()
        drafted.clear()
        let r = drafted.review
        XCTAssertEqual(r.feeChains.map(\.chain), [0, 1])
        XCTAssertEqual(r.feeChains.first?.pays, pool[0].value, "the smaller chain pays its whole value")
        let sum = r.feeChains.reduce(Decimal(0)) { $0 + Decimal(string: $1.pays)! }
        XCTAssertEqual(sum, Decimal(string: r.fee)!)
        print("DAPP-FEE the deploy's fee \(r.fee) in \(r.feeRounds) passes: \(r.feeChains.map { "chain \($0.chain) pays \($0.pays)" }.joined(separator: ", "))")
        // The smaller chain alone (the larger marked by a transfer sent): not enough, refused.
        try wallet.markSent("aa", positions: [], chains: [1])
        XCTAssertThrowsError(try draft()) { error in
            guard let e = error as? ConnectorError else { return XCTFail("\(error)") }
            XCTAssertEqual(e.code, .insufficientFunds)
            XCTAssertTrue(e.reason.hasPrefix("no Dust coin of this wallet holds the fee: the Dust chains that can pay now do not cover the fee"), e.reason)
        }
    }

    /// The example counter's deploy carrying Dust toward its fee (spec 00105, Decision 6): the whole value of one chain of
    /// the fee case `twoChains`, and the web wallet's draft of each fee (`scripts/dapp-carried-web-wallet.mts`).
    static let carried: JSONValue = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/dapp-carried.json")
        return try! JSON.value(String(decoding: try! Data(contentsOf: url), as: UTF8.self))
    }()

    /// The fee drafted for `name`'s transaction of `dapp-carried.json` from `wallet`'s last sync, at the fixture's time.
    private static func draftCarried(_ name: String, keys: WalletKeys? = nil, wallet: Wallet) throws -> DraftedDappBalance {
        let transaction = Data(try hex(carried[name]?["transaction"]))
        return try draftDappBalance(keys: keys ?? wallet.keys, dust: keys == nil ? wallet.dust : nil, network: wallet.network,
                                    parameters: fixture["sync"]!["parameters"]!, transaction: transaction,
                                    night: wallet.nightOutputs(now: UInt64(fixture["now"]!.int!)), now: UInt64(fixture["now"]!.int!))
    }

    /// Two fees in specks within 0.1% of each other: the bindings drawn when pricing move a fee by a few bytes' price.
    private static func near(_ a: String, _ b: String?) -> Bool {
        guard let x = Decimal(string: a), let y = b.flatMap({ Decimal(string: $0) }), y > 0 else { return false }
        let gap = x > y ? x - y : y - x
        return gap * 1000 <= y
    }

    /// The use case of Decision 6: the deploy carries chain 0's whole value (0.500046 DUST), less than its fee. The wallet
    /// hands the library its whole pool, chain 0 included; the library leaves out the chain the deploy spends, nets what
    /// it carries and takes chain 1 for the rest, so the shares add up to the fee less the carried Dust, as the web
    /// wallet's draft (the same carried Dust, chains and passes; the fee within 0.1%). There is an intent to prove, and
    /// the approval says both parts. With chain 1 held, the one chain left is the deploy's own: refused, `InsufficientFunds`.
    func testADappFeeNetsTheDustItsTransactionCarries() throws {
        let wallet = try Self.seeded(MemoryStorage(), feeCase: Self.twoChains)
        let pool = try feeChains(keys: wallet.keys, wallet: wallet.dust!)
        XCTAssertEqual(pool.map(\.chain.index), [0, 1])
        let part = Self.carried["part"]!
        XCTAssertEqual(part["chain"]?.int, 0)
        XCTAssertEqual(part["carries"]?.string, pool[0].value)
        let drafted = try Self.draftCarried("part", wallet: wallet)
        let r = drafted.review
        XCTAssertEqual(r.carried, pool[0].value, "what the deploy carries counts toward its fee")
        XCTAssertEqual(r.feeChains.map(\.chain), [1], "the chain the deploy spends is not taken again")
        let shares = r.feeChains.reduce(Decimal(0)) { $0 + Decimal(string: $1.pays)! }
        XCTAssertEqual(shares, Decimal(string: r.fee)! - Decimal(string: r.carried)!, "the shares add up to the fee less the carried Dust")
        XCTAssertGreaterThanOrEqual(r.feeRounds, 1)
        let web = part["web"]!
        XCTAssertEqual(web["carried"]?.string, r.carried)
        XCTAssertEqual(web["feeChains"]?.array?.compactMap { $0["chain"]?.int }, r.feeChains.map { Int($0.chain) })
        XCTAssertEqual(web["passes"]?.int, Int(r.feeRounds))
        XCTAssertTrue(Self.near(r.fee, web["fee"]?.string), "the fee \(r.fee) against the web wallet's \(web["fee"]?.string ?? "none")")
        print("DAPP-FEE-CARRIED part: fee \(r.fee), carried \(r.carried), \(r.feeChains.map { "chain \($0.chain) pays \($0.pays)" }.joined(separator: ", "))")
        // An intent of this wallet's to prove before the seal.
        XCTAssertTrue(drafted.proves)
        XCTAssertFalse(try drafted.withTransaction { $0 }.isEmpty)
        for none in [nil, Data()] {
            XCTAssertThrowsError(try drafted.seal(provedFee: none)) { error in
                XCTAssertEqual((error as? WalletError)?.message, "the fee's intent was not proved: ask again", "\(String(describing: none))")
            }
        }
        drafted.clear()
        // The approval: what the carried Dust pays, and what this wallet pays.
        XCTAssertEqual(dappBalanceRequestText(origin: "http://127.0.0.1:10001", review: r),
                       "http://127.0.0.1:10001 asks this wallet to pay the fee of a transaction it built, and to hand it back unsubmitted.")
        XCTAssertEqual(dappDustText(r.carried), "0.500046029")
        XCTAssertEqual(dappFeeText(r), "The fee is \(dappDustText(r.fee)) DUST: 0.500046029 DUST paid by the Dust the transaction carries, "
                       + "\(dappDustText(r.feeChains[0].pays)) DUST from this wallet.")
        // Chain 1 held by a transfer sent: the one chain left is the one the deploy spends, so none can pay the rest.
        try wallet.markSent("aa", positions: [], chains: [1])
        XCTAssertThrowsError(try Self.draftCarried("part", wallet: wallet)) { error in
            guard let e = error as? ConnectorError else { return XCTFail("\(error)") }
            XCTAssertEqual(e.code, .insufficientFunds)
            XCTAssertEqual(e.reason, "no Dust coin of this wallet can pay a fee now: each is waiting for a sync to read its paths, or pays a transaction "
                           + "already handed out")
        }
    }

    /// A deploy whose own Dust covers its fee (it carries chain 1's whole value, 5.0 DUST, against a fee of about 2.13):
    /// with the pool handed over [0, 1], [1] (chain 0 held) or empty (both held), no chain is taken (chain 1 is the
    /// deploy's own, left out by the library) and there is nothing to prove; the review's fee is the
    /// deploy's own, all of it carried, as the web wallet's draft. The deploy is sealed alone (no proved intent), its time
    /// to live and the carried spend's window kept, and passes the wallet's check; the approval says the transaction's
    /// Dust pays the fee. Its record keeps no chain and holds nothing. A wallet opened from a Zswap seed is still refused,
    /// as the library refuses it.
    func testADappFeeTheTransactionsOwnDustCoversTakesNoChain() throws {
        let wallet = try Self.seeded(MemoryStorage(), feeCase: Self.twoChains)
        let whole = Self.carried["whole"]!
        XCTAssertEqual(whole["chain"]?.int, 1)
        let now = UInt64(Self.fixture["now"]!.int!)
        // The carried spend is dated at the fee case's Dust sync (its block time), and the chain takes it for the grace period.
        let feeCase = try XCTUnwrap(Self.fixture["feeCases"]!.array!.first { $0["name"]?.string == Self.twoChains })
        let window = UInt64(try millisecondsOf(iso: feeCase["manifest"]!["blockTime"]!.string!) / 1000)
            + UInt64(feeCase["manifest"]!["parameters"]!["dustGracePeriodSeconds"]!.string!)!
        for pool: [Int] in [[0, 1], [1], []] {
            if pool == [1] { try wallet.markSent("bb", positions: [], chains: [0]) }
            if pool.isEmpty { try wallet.markSent("cc", positions: [], chains: [1]) }
            XCTAssertEqual(try feeChains(keys: wallet.keys, wallet: wallet.dust!).map(\.chain.index), pool)
            let drafted = try Self.draftCarried("whole", wallet: wallet)
            defer { drafted.clear() }
            let r = drafted.review
            XCTAssertFalse(drafted.proves, "\(pool): nothing to prove")
            XCTAssertEqual(r.feeChains.count, 0)
            XCTAssertEqual(r.feeRounds, 0)
            XCTAssertEqual(r.carried, r.fee, "the carried Dust pays the whole fee")
            XCTAssertLessThan(Decimal(string: r.fee)!, Decimal(string: whole["carries"]!.string!)!)
            XCTAssertEqual([r.segment], [0])
            XCTAssertEqual([r.dustHeight, r.dustTime], [0, 0])
            XCTAssertEqual(r.goodUntil, min(r.ttl, window))
            let web = whole["web"]!
            XCTAssertEqual(web["feeChains"]?.array?.count, 0)
            XCTAssertEqual(web["passes"]?.int, 0)
            XCTAssertEqual(web["carried"]?.string, web["fee"]?.string)
            XCTAssertTrue(Self.near(r.fee, web["fee"]?.string), "the fee \(r.fee) against the web wallet's \(web["fee"]?.string ?? "none")")
            XCTAssertThrowsError(try drafted.withTransaction { $0 }) { error in
                XCTAssertEqual((error as? WalletError)?.message, "the Dust the dApp's transaction carries pays its fee: there is nothing to prove")
            }
            XCTAssertThrowsError(try drafted.seal(provedFee: Data([1, 2, 3]))) { error in
                XCTAssertEqual((error as? WalletError)?.message, "the Dust the dApp's transaction carries pays its fee: there is no proved intent to add")
            }
            // Sealed alone and checked as the app does before handing it back.
            let sealed = try drafted.seal(provedFee: nil)
            XCTAssertEqual(sealed.earliestTtl, r.ttl)
            XCTAssertGreaterThan(sealed.transaction.count, drafted.transaction.count)
            XCTAssertNoThrow(try drafted.check(sealed, now: now))
            XCTAssertEqual(dappBalanceRequestText(origin: "http://127.0.0.1:10001", review: r),
                           "http://127.0.0.1:10001 asks this wallet to complete a transaction it built, and to hand it back unsubmitted.")
            XCTAssertEqual(dappFeeText(r), "The fee is \(dappDustText(r.fee)) DUST, paid by the Dust the transaction carries: none from this wallet.")
            if pool == [0, 1] {
                print("DAPP-FEE-CARRIED whole: fee \(r.fee), carried \(r.carried), sealed \(sealed.transaction.count) bytes")
                // Its record, as the app keeps it: no chain, so nothing is marked and chain 0 stays free.
                let record = SentTransfer(hash: sealed.hash, at: "2026-12-02T00:01:21.000Z", kind: "fee", type: "", amount: "0", to: "http://127.0.0.1:10001",
                                          fee: r.fee, feeChains: r.feeChains.map { Int($0.chain) }, goodUntil: isoString(milliseconds: Int64(r.goodUntil) * 1000),
                                          status: .returned, positions: [], change: nil)
                try wallet.record(record)
                try wallet.markSent(record.hash, positions: [], chains: record.feeChains ?? [])
                XCTAssertEqual(wallet.transfers.first?.feeChains, [])
                XCTAssertEqual(try feeChains(keys: wallet.keys, wallet: wallet.dust!).map(\.chain.index), [0, 1])
                XCTAssertFalse(try wallet.settleSent(now: Int64(r.goodUntil) * 1000 + 1), "nothing to free or settle")
            }
        }
        // A wallet opened from a Zswap seed has no Dust key: refused, whatever the transaction carries.
        let zswap = try WalletKeys.fromZswapSeed(seed: Data(repeating: 7, count: 32))
        XCTAssertThrowsError(try Self.draftCarried("whole", keys: zswap, wallet: wallet)) { error in
            guard let e = error as? ConnectorError else { return XCTFail("\(error)") }
            XCTAssertEqual(e.code, .internalError)
            XCTAssertEqual(e.reason, "the wallet was opened from a Zswap seed: it has no Dust key to pay a fee")
        }
    }

    /// A record kept when a fee took one chain (`feeChain`, before spec 00105) reads as a list of one, from the store at
    /// a new launch, and marks and settles that chain; it is written back with `feeChains`. A record that names no chain
    /// reads as none.
    func testARecordKeptWithOneChainLoads() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        let type = String(repeating: "0", count: 64)
        let old = #"[{"hash":"aa","at":"2026-12-02T00:01:21.000Z","type":"\#(type)","amount":"1500000","to":"x","fee":"1603812893287250","feeChain":1,"# +
            #""goodUntil":"2026-12-02T03:00:20.000Z","status":"submitted","positions":[3,6],"change":"200000"},"# +
            #"{"hash":"bb","at":"2026-12-02T00:01:22.000Z","type":"\#(type)","amount":"1","to":"x","fee":"1","goodUntil":"2026-12-02T03:00:20.000Z","# +
            #""status":"refused","positions":[1],"change":null}]"#
        try storage.write("\(wallet.storagePrefix)/transfers.json", Data(old.utf8))
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(again.transfers.map(\.feeChains), [[1], nil])
        let record = again.transfers[0]
        try again.markSent(record.hash, positions: record.positions, chains: record.feeChains ?? [])
        XCTAssertEqual(again.dust?.state.chains.map(\.sentIn), ["aa"])
        XCTAssertTrue(try again.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:21Z")))
        XCTAssertEqual(again.dust?.state.chains.map(\.sentIn), [nil])
        XCTAssertEqual(again.transfers[0].settled, "expired")
        XCTAssertEqual(again.transfers[0].json["feeChains"]?.array, [.number(JSONNumber(1))])
        XCTAssertNil(again.transfers[0].json["feeChain"])
        let stored = try JSON.value(String(decoding: try XCTUnwrap(try storage.read("\(wallet.storagePrefix)/transfers.json")), as: UTF8.self))
        XCTAssertEqual(stored.array?[0]["feeChains"]?.array, [.number(JSONNumber(1))])
        XCTAssertNil(stored.array?[0]["feeChain"])
    }

    /// Full Sync (`forget`, then a first sync): the records go with what was synced, in memory and in the store.
    func testForgetDropsTheRecords() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        try wallet.record(Self.record("aa", positions: [3, 6]))
        try wallet.forget()
        XCTAssertEqual(wallet.transfers, [])
        XCTAssertNil(try storage.read("\(wallet.storagePrefix)/transfers.json"))
        XCTAssertEqual(try Self.reopened(storage, like: wallet).transfers, [])
    }

    /// The node's verdicts that mean the transfer must be built again, by the ledger's codes; any other refusal is not.
    func testExpiredVerdicts() {
        XCTAssertNotNil(expiredReason(verdict: "invalid: Custom 241"))
        XCTAssertNotNil(expiredReason(verdict: "invalid: Custom 171"))
        XCTAssertNotNil(expiredReason(verdict: "invalid: Custom 242"))
        XCTAssertNotNil(expiredReason(verdict: "invalid: Custom 228"))
        XCTAssertNil(expiredReason(verdict: "invalid: Custom 42"))
        XCTAssertNil(expiredReason(verdict: "invalid: Custom 24"))
        XCTAssertNil(expiredReason(verdict: "invalid: Payment"))
        XCTAssertNil(expiredReason(verdict: "unknown: NoUnsignedValidator"))
        XCTAssertEqual(verdictOf(answer: [1, 0, 7, 241]), "invalid: Custom 241")
    }

    /// The check before a submission: the Dust spend's time not passed.
    func testCheckBeforeSubmission() throws {
        XCTAssertNoThrow(try checkStillGood(goodUntil: 1_000, now: 1_000_000))
        XCTAssertThrowsError(try checkStillGood(goodUntil: 1_000, now: 1_000_001)) { error in
            XCTAssertEqual((error as? WalletError)?.message, "the transfer's Dust spend is too old for the chain to take: prepare it again")
        }
    }

    /// A fee's text: specks as DUST with 6 decimals, cut, a fee under 1 DUST included (the fee of the transfer made on
    /// Preprod on 2026-12-02 was 385,524,859,401,903 specks).
    func testDustText() {
        XCTAssertEqual(dustText(specks: "385524859401903"), "0.385524")
        XCTAssertEqual(dustText(specks: "1980000000000000"), "1.980000")
        XCTAssertEqual(dustText(specks: "999999999999999"), "0.999999")
        XCTAssertEqual(dustText(specks: "1000000000000000"), "1.000000")
        XCTAssertEqual(dustText(specks: "1000000000"), "0.000001")
        XCTAssertEqual(dustText(specks: "999999999"), "0.000000")
        XCTAssertEqual(dustText(specks: "0"), "0.000000")
        XCTAssertEqual(dustText(specks: "50000000000000000000"), "50000.000000")
        XCTAssertEqual(dustText(specks: "123456789012345678901234567890"), "123456789012345.678901")
        XCTAssertEqual(dustText(specks: ""), "0.000000")
        XCTAssertEqual(dustText(specks: "-5"), "0.000000")
    }
}

/// A store whose writes and deletions fail while `refusing` is set, as a full disk's would.
final class RefusingStorage: Storage, @unchecked Sendable {
    private let base = MemoryStorage()
    var refusing = false

    func read(_ key: String) throws -> Data? { try base.read(key) }

    func write(_ key: String, _ value: Data) throws {
        if refusing { throw WalletError("the store refused the write") }
        try base.write(key, value)
    }

    func delete(_ key: String) throws {
        if refusing { throw WalletError("the store refused the deletion") }
        try base.delete(key)
    }

    func keys(prefix: String) throws -> [String] { try base.keys(prefix: prefix) }
}
