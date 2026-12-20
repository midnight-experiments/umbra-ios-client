// The transfers sent (`Send/SentTransfer.swift`) and the steps around a submission (`Send/Sending.swift`), over the
// synthetic chain of made-up keys of `TransferTests` (`Fixtures/transfer-web-wallet.json`), seeded into a wallet whose
// store is then read back as a new launch reads it:
//
// - a record kept and read back with the wallet's data, a record replaced by its hash, Logout's deletion and Full Sync's
//   (`forget`) taking it;
// - the marks on the coins and the Dust chain a transfer spends, kept over a new launch, and taken off after a refusal;
// - settling after a sync (the web wallet's `#settleSent`): a coin seen spent unmarked and the record `spent`, a transfer
//   past its `goodUntil` freeing its coins and its chain and the record `expired`, nothing changed before either;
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
    /// leave it, written to `storage`. With `unshielded`, it reads its unshielded tokens (none read yet).
    static func seeded(_ storage: Storage, unshielded: Bool = false) throws -> Wallet {
        let f = fixture
        var options = WalletOptions()
        options.network = f["network"]!.string!
        options.unshielded = unshielded
        let wallet = try Wallet.open(server: "http://127.0.0.1:1", secret: f["secret"]!.string!, options: options, storage: storage)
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
        let d = f["sync"]!["dust"]!, dm = d["manifest"]!, p = dm["parameters"]!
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

    private static func record(_ hash: String, positions: [Int], goodUntil: String = "2026-12-02T03:00:20.000Z") -> SentTransfer {
        SentTransfer(hash: hash, at: "2026-12-02T00:01:21.000Z", type: String(repeating: "0", count: 64), amount: "1500000",
                     to: fixture["recipient"]!.string!, fee: "1603812893287250", feeChain: 1, goodUntil: goodUntil, status: .submitted,
                     positions: positions, change: "200000")
    }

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
        try wallet.markSent("aa", positions: [3, 6], chain: 1)
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(spendable(again.shielded, type: type).map(\.position), [1])
        XCTAssertEqual(again.shielded.state.coins.filter { $0.sentIn == "aa" }.map(\.position), [3, 6])
        XCTAssertEqual(try feeChains(keys: again.keys, wallet: again.dust!).count, 0, "the chain pays the transfer sent")
        XCTAssertEqual(try again.view().coins.filter { $0.sentIn == "aa" }.count, 2)
        // A refusal: the marks off, the coins and the chain free again.
        try again.markSent(nil, positions: [3, 6], chain: 1)
        let third = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(spendable(third.shielded, type: type).map(\.position), [1, 3, 6])
        XCTAssertEqual(try feeChains(keys: third.keys, wallet: third.dust!).map(\.chain.index), [1])
    }

    /// Settling: nothing changes while the coins are not seen spent and the time is good; a coin seen spent is unmarked
    /// and the record says `spent`; the chain stays marked until its own sync walks past it or the time runs out, and the
    /// record keeps `spent`.
    func testACoinSeenSpentIsSettled() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        try wallet.record(Self.record("aa", positions: [3, 6]))
        try wallet.markSent("aa", positions: [3, 6], chain: 1)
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
        try wallet.markSent("aa", positions: [3, 6], chain: 1)
        XCTAssertFalse(try wallet.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:20Z")), "not past goodUntil yet")
        XCTAssertTrue(try wallet.settleSent(now: try millisecondsOf(iso: "2026-12-02T03:00:21Z")))
        XCTAssertEqual(wallet.shielded.state.coins.filter { $0.sentIn != nil }.count, 0)
        XCTAssertEqual(wallet.shielded.state.coins.filter(\.isSpent).count, 0)
        XCTAssertNil(wallet.dust?.state.chains[0].sentIn)
        XCTAssertEqual(wallet.transfers[0].settled, "expired")
        XCTAssertEqual(spendable(wallet.shielded, type: String(repeating: "0", count: 64)).map(\.position), [1, 3, 6])
        XCTAssertEqual(try Self.reopened(storage, like: wallet).transfers[0].settled, "expired")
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
