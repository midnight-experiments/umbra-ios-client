// Decision 8 of spec 00105: before a draft, every coin it uses is synced. A coin or a Dust chain whose paths a sync left
// for later (more groups than one padded call carries) is synced before the draft, in as many calls as its groups take;
// a chain whose Night record following changed counts as not synced; the wallet refuses only when what it uses still
// cannot be synced, and says what and why. Against a stand-in server whose tables answer real records (`PathsWorld`).
// Ported from the web wallet's `test/spend-sync.test.ts`, at the library's level: `Wallet.syncFor` is what the app's
// step Paths and the connector run before a draft, and the draft is the library's. The web's case of a dApp
// transaction whose own Dust pays its whole fee (Decision 6) is the draft the connector makes before any sync for the
// paths (`draftDappBalanceBeforeSync`), on a deploy of `Fixtures/dapp-carried.json`. This port's own: more groups
// missing than one padded call carries, all read in the one sync before the draft; and the case of B3, a coin found by
// the shielded re-read after a target move. From this port's review: more Dust chains found and not checked than one
// call to `first-coins` carries; a Dust half whose first private read failed; the refusal's words for a dApp's page.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

final class SpendSyncTests: XCTestCase {
    /// A million NIGHT, in stars: Dust for many fees.
    private static let night: UInt64 = 1_000_000_000_000

    /// The example counter's deploy on the synthetic chain, `Fixtures/dapp-counter.json`: proved, unbound, its fee for
    /// the wallet to pay.
    private func deploy() throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/dapp-counter.json")
        let dapp = try JSON.value(String(decoding: try Data(contentsOf: url), as: UTF8.self))
        return Data(try Bytes.fromHex(try XCTUnwrap(dapp["deploy"]?.string)))
    }

    /// 33 coins, one in each of 33 groups: one call to `paths` carries 32 rows. The coin of group 32 alone holds 500.
    private func thirtyThreeGroups() throws -> PathsWorld {
        try PathsWorld(PathsWorld.Shape(height: 100, coins: (0..<33).map { PathsWorld.Coin(position: $0 * 256 + 5, value: $0 == 32 ? 1000 : 1) },
                                        shieldedSize: 33 * 256 + 10, chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: Self.night)],
                                        dustSize: 4, firstCoins: 2))
    }

    /// Two chains whose Night records lie in generation groups 0 and 32, both in table 0 of 32 tables: a call carries one
    /// row of each table, so a sync reads the first chain's generation path and leaves the second's for later. The first
    /// chain holds too little Dust for a fee.
    private func generationGroups(coins: [PathsWorld.Coin] = [PathsWorld.Coin(position: 3, value: 1000)], shieldedSize: Int = 10) throws -> PathsWorld {
        try PathsWorld(PathsWorld.Shape(height: 100, coins: coins, shieldedSize: shieldedSize,
                                        chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: 1000), PathsWorld.Chain(index: 8192, position: 1, nightValue: Self.night)],
                                        dustSize: 4, firstCoins: 8193, generationTables: 32))
    }

    private func sync(_ wallet: Wallet) async throws {
        let report = try await wallet.sync()
        XCTAssertNil(report.error)
    }

    // MARK: - A spend syncs every coin it uses before its draft

    func testACoinWhoseGroupDidNotFitTheSendSyncsOneCallIsSyncedAndSpentFromTheFirstReview() async throws {
        let world = try thirtyThreeGroups()
        let wallet = try world.wallet()
        // The Send sync: one call to `paths`, 32 groups read; the coin of group 32 waits for its path.
        try await sync(wallet)
        XCTAssertEqual(world.calls("shielded", "paths").count, 1)
        let big = 32 * 256 + 5
        XCTAssertNil(wallet.shielded.state.coins.first { $0.position == big }?.pathHeight)
        XCTAssertEqual(wallet.shielded.state.coins.filter { $0.pathHeight == 100 }.count, 32)

        // The review takes it: waiting for its path is no reason to leave it out.
        let request = try world.request("500")
        XCTAssertEqual(try chooseCoins(spendable(wallet.shielded, type: PathsWorld.token), amount: "500").map(\.position), [big])
        XCTAssertEqual(wallet.notSynced(request), [Unsynced(module: .shielded, why: "the coin at position \(big): its group was not read yet")])

        // Before the draft the coin is synced, though the last sync is seconds old, and the draft spends it.
        let from = world.queries.count
        let syncs = try await wallet.syncFor(request)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(wallet.shielded.state.coins.first { $0.position == big }?.pathHeight, 100)
        XCTAssertEqual(world.calls("shielded", "paths", from: from).count, 1)
        let drafted = try wallet.draft(request, now: world.time)
        defer { drafted.clear() }
        XCTAssertEqual(drafted.review.inputs.map(\.position), [UInt64(big)])
    }

    /// This port's own: 65 coins, one in each of 65 groups, the coin of group 64 alone holding 500. The Send sync's one
    /// call reads groups 0 to 31; the 33 left take two padded calls, both in the one sync before the draft.
    func testEveryGroupMissingIsReadInTheOneSyncBeforeTheDraft() async throws {
        let world = try PathsWorld(PathsWorld.Shape(height: 100, coins: (0..<65).map { PathsWorld.Coin(position: $0 * 256 + 5, value: $0 == 64 ? 1000 : 1) },
                                                    shieldedSize: 65 * 256 + 10, chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: Self.night)],
                                                    dustSize: 4, firstCoins: 2))
        let wallet = try world.wallet()
        try await sync(wallet)
        XCTAssertEqual(wallet.shielded.state.coins.filter { $0.pathHeight == 100 }.count, 32)
        let request = try world.request("500")
        XCTAssertEqual(wallet.notSynced(request), [Unsynced(module: .shielded, why: "the coin at position \(64 * 256 + 5): its group was not read yet")])

        let from = world.queries.count
        let syncs = try await wallet.syncFor(request)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(world.calls("shielded", "paths", from: from).count, 2)
        XCTAssertEqual(wallet.shielded.state.coins.filter { $0.pathHeight == 100 }.count, 65)
        let drafted = try wallet.draft(request, now: world.time)
        defer { drafted.clear() }
        XCTAssertEqual(drafted.review.inputs.map(\.position), [UInt64(64 * 256 + 5)])
    }

    func testADustChainWaitingForItsPathsIsSyncedAndCanPay() async throws {
        let world = try generationGroups()
        let wallet = try world.wallet()
        try await sync(wallet)
        let dust = try XCTUnwrap(wallet.dust)
        func waiting() -> DustChain? { dust.state.chains.first { $0.index == 8192 } }
        XCTAssertEqual(dust.state.chains.map(\.index), [0, 8192])
        XCTAssertNil(waiting()?.generationPath)
        XCTAssertEqual(world.calls("dust", "generation-paths").count, 1)
        let request = try world.request("500")
        XCTAssertEqual(wallet.notSynced(request), [Unsynced(module: .dust, why: "Dust chain 8192: its Night record has no generation path at the sync's height")])

        // The chain is synced first, the generation paths read in two calls (one row of table 0 each), and the chain pays.
        let from = world.queries.count
        let syncs = try await wallet.syncFor(request)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(waiting()?.generationPathHeight, 100)
        XCTAssertEqual(world.calls("dust", "generation-paths", from: from).count, 2)
        let drafted = try wallet.draft(request, now: world.time)
        defer { drafted.clear() }
        XCTAssertTrue(drafted.review.feeChains.map(\.chain).contains(8192))
    }

    func testAChainWhoseRecordFollowingChangedIsSyncedBeforeItsFeeDraft() async throws {
        let world = try PathsWorld(PathsWorld.Shape(height: 100, coins: [PathsWorld.Coin(position: 3, value: 1000)], shieldedSize: 10,
                                                    chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: Self.night)], dustSize: 4, firstCoins: 2))
        let wallet = try world.wallet()
        try await sync(wallet)
        let dust = try XCTUnwrap(wallet.dust)
        func chain() -> DustChain { dust.state.chains[0] }
        XCTAssertEqual(chain().generationPathHeight, 100)
        let follow = wallet.follow()

        // Height 101: the chain's Night is spent; the change log's entry rewrites its record, as following applies it.
        let change = try world.spendNight(0, at: world.time - 60)
        follow.received(#"{"type":"height","messages":[{"topic":"dust.generations","value":{"height":101,"entries":{"first-coins":"","first-coins-changes":"\#(Bytes.hex(change))","spends":""}}}]}"#)
        XCTAssertEqual(follow.socketView.log.last?.messages.first?.outcome, .applied)
        XCTAssertEqual(wallet.filesAt.dust, 101)
        XCTAssertNil(chain().generationPath)
        XCTAssertEqual(wallet.notSynced(nil), [Unsynced(module: .dust, why: "Dust chain 0: its Night record has no generation path at the sync's height")])

        // A dApp's fee: the chain is synced at 101 before the draft, its generation path read for the new record, and it
        // pays.
        let from = world.queries.count
        let syncs = try await wallet.syncFor(nil)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(chain().generationPathHeight, 101)
        XCTAssertEqual(world.calls("dust", "generation-paths", from: from).map(\.height), [101])
        let drafted = try wallet.draftDappBalance(try deploy(), now: world.time)
        defer { drafted.clear() }
        XCTAssertEqual(drafted.review.feeChains.map(\.chain), [0])
    }

    func testRefusesAfterABoundedNumberOfSyncsWithWhatAndWhyWhenTheServerKeepsFailing() async throws {
        let world = try thirtyThreeGroups()
        let wallet = try world.wallet()
        try await sync(wallet)
        // From now on every call to the shielded `paths` fails.
        world.failing = { area, name in area == "shielded" && name == "paths" }
        let from = world.queries.count
        do {
            _ = try await wallet.syncFor(try world.request("500"))
            XCTFail("synced")
        } catch let error as NotSynced {
            let prefix = "the coin at position 8197: its group was not read yet (after 3 syncs for the paths; the last failed: shielded sync: "
            XCTAssertTrue(error.message.hasPrefix(prefix) && error.message.hasSuffix(")"), error.message)
            // A dApp's page is told how many, not which: no position, no sync's failure.
            XCTAssertEqual(error.forPage, "1 coin not synced (after 3 syncs for the paths, the last of which failed)")
        }
        // Three syncs, each stopped at its failed call.
        XCTAssertEqual(world.calls("shielded", "paths", from: from).map(\.status), [500, 500, 500])
    }

    // MARK: - What a spend's syncs for its paths read, and when they stop (the review of Decision 8)

    func testACoinWhoseGroupsAnswerFailedItsCheckIsReadAgainWithinTheBoundAndSpent() async throws {
        // One coin, in the open group: every sync reads that group again.
        let world = try PathsWorld(PathsWorld.Shape(height: 100, coins: [PathsWorld.Coin(position: 5, value: 1000)], shieldedSize: 10,
                                                    chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: Self.night)], dustSize: 4, firstCoins: 2))
        let wallet = try world.wallet()
        try await sync(wallet)
        func coin() -> WalletCoin { wallet.shielded.state.coins[0] }
        XCTAssertEqual(coin().pathHeight, 100)
        // A second sync at the same height gets a wrong answer: the group is dropped, and with it the coin's path (B2).
        world.wrong = { area, name in area == "shielded" && name == "paths" }
        try await sync(wallet)
        XCTAssertNil(coin().pathHeight)
        XCTAssertNil(wallet.shielded.groups[0])
        let request = try world.request("500")
        XCTAssertEqual(wallet.notSynced(request), [Unsynced(module: .shielded, why: "the coin at position 5: its group was not read yet")])

        // The coin is synced: the first answer is wrong again, the second right.
        var wrong = 1
        world.wrong = { area, name in
            guard area == "shielded" && name == "paths" && wrong > 0 else { return false }
            wrong -= 1
            return true
        }
        let from = world.queries.count
        let syncs = try await wallet.syncFor(request)
        XCTAssertEqual(syncs, 2)
        XCTAssertEqual(world.calls("shielded", "paths", from: from).count, 2)
        let drafted = try wallet.draft(request, now: world.time)
        defer { drafted.clear() }
        XCTAssertEqual(drafted.review.inputs.map(\.position), [5])
    }

    func testADustChainFoundAndNotCheckedYetIsSyncedAndPays() async throws {
        // First coins at positions 0 and 8192 of the Dust tree: groups 0 and 32, both in table 0 of 32 tables, one row of
        // each a call. The sync checks the first chain and leaves the second found and not checked. The first holds too
        // little Dust for a fee.
        let world = try PathsWorld(PathsWorld.Shape(height: 100, coins: [PathsWorld.Coin(position: 3, value: 1000)], shieldedSize: 10,
                                                    chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: 1000),
                                                             PathsWorld.Chain(index: 1, position: 8192, nightValue: Self.night)],
                                                    dustSize: 8194, firstCoins: 2, dustTables: 32))
        let wallet = try world.wallet()
        try await sync(wallet)
        let dust = try XCTUnwrap(wallet.dust)
        XCTAssertEqual(dust.state.chains.map(\.index), [0])
        XCTAssertEqual(dust.state.candidates.map(\.index), [1])
        let request = try world.request("500")
        XCTAssertEqual(wallet.notSynced(request), [Unsynced(module: .dust, why: "Dust chain 1: found, its first coin not checked yet")])

        let from = world.queries.count
        let syncs = try await wallet.syncFor(request)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(dust.state.chains.map(\.index), [0, 1])
        XCTAssertEqual(world.calls("dust", "paths", from: from).count, 2)
        let drafted = try wallet.draft(request, now: world.time)
        defer { drafted.clear() }
        XCTAssertTrue(drafted.review.feeChains.map(\.chain).contains(1))
    }

    /// The draft before any sync (`draftDappBalanceBeforeSync`, the connector's first) offers no chain while one is not
    /// synced: the deploy that spends another wallet's Dust worth more than its fee (`Fixtures/dapp-carried.json`) is
    /// drafted, nothing asked of the server and no chain taken; the counter's deploy, which carries none, is not (nil):
    /// its fee takes a chain, and waits for the sync for the paths, though the chain synced could pay it alone.
    func testADappsTransactionWhoseOwnDustPaysItsWholeFeeIsDraftedWithNoSyncThoughAChainIsNotSynced() async throws {
        // As `generationGroups`, but the first chain, synced, holds Dust for a fee too.
        let world = try PathsWorld(PathsWorld.Shape(height: 100, coins: [PathsWorld.Coin(position: 3, value: 1000)], shieldedSize: 10,
                                                    chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: Self.night),
                                                             PathsWorld.Chain(index: 8192, position: 1, nightValue: Self.night)],
                                                    dustSize: 4, firstCoins: 8193, generationTables: 32))
        let wallet = try world.wallet()
        try await sync(wallet)
        XCTAssertNil(wallet.dust?.state.chains.first { $0.index == 8192 }?.generationPath)
        XCTAssertEqual(wallet.notSynced(nil), [Unsynced(module: .dust, why: "Dust chain 8192: its Night record has no generation path at the sync's height")])
        let whole = SentTransferTests.carried["whole"]!
        let carried = Data(try Bytes.fromHex(try XCTUnwrap(whole["transaction"]?.string)))
        let from = world.queries.count
        let drafted = try XCTUnwrap(try wallet.draftDappBalanceBeforeSync(carried, now: UInt64(SentTransferTests.fixture["now"]!.int!)),
                                    "drafted with no sync")
        defer { drafted.clear() }
        XCTAssertEqual(drafted.review.carried, drafted.review.fee)
        XCTAssertEqual(drafted.review.carried, whole["web"]?["carried"]?.string)
        XCTAssertFalse(drafted.proves)
        XCTAssertEqual(drafted.review.feeChains.count, 0)
        // Drafted from the chains that can pay now, the counter's fee would take chain 0, chain 8192 never weighed.
        let partial = try wallet.draftDappBalance(try deploy(), now: world.time)
        defer { partial.clear() }
        XCTAssertEqual(partial.review.feeChains.map(\.chain), [0])
        XCTAssertNil(try wallet.draftDappBalanceBeforeSync(try deploy(), now: world.time), "a fee that takes a chain waits for the sync")
        XCTAssertEqual(world.queries.count, from, "nothing asked of the server")
        XCTAssertTrue(try XCTUnwrap(wallet.dust).state.chains.allSatisfy { $0.sentIn == nil }, "no chain held")
        XCTAssertNil(wallet.dust?.state.chains.first { $0.index == 8192 }?.generationPath)
    }

    /// Claim 3 of Android's review (Decision 8), as the web wallet's check of it: the deploy carries X specks of another
    /// wallet's Dust (`Fixtures/dapp-allowance.json`, `between`), less than its fee at Preprod's prices, more than at
    /// Preview's. The first sync reads Preprod's; chain 8192 waits for its generation path, so the draft before any
    /// sync offers no chain, and the carried Dust does not cover the fee. The syncs for the path all fail, and read
    /// Preview's prices: priced once more against the carried Dust, the fee is drafted, no chain taken or held.
    func testADappFeeTheCarriedDustCoversOnlyAtThePricesTheSyncsReadIsDraftedThoughAPathStaysUnread() async throws {
        let answers = try vectorJSON("parameters/parameters.json")["answers"]!.array!
        func prices(_ network: String) throws -> String {
            try XCTUnwrap(answers.first { $0["network"]?.string == network && $0["ledger"]?.string == "v9" }?["answer"]).compactText
        }
        let between = DappAllowanceTests.allowance["between"]!
        let carried = Data(try Bytes.fromHex(try XCTUnwrap(between["transaction"]?.string)))
        let x = try XCTUnwrap(Decimal(string: try XCTUnwrap(between["carries"]?.string)))
        let now = UInt64(SentTransferTests.fixture["now"]!.int!)
        let world = try generationGroups()
        world.parametersText = try prices("preprod")
        let wallet = try world.wallet()
        try await sync(wallet)
        XCTAssertNil(wallet.dust?.state.chains.first { $0.index == 8192 }?.generationPath)
        XCTAssertNil(try wallet.draftDappBalanceBeforeSync(carried, now: now), "at Preprod's prices the carried Dust does not cover the fee")

        world.failing = { area, name in area == "dust" && name == "generation-paths" }
        world.parametersText = try prices("preview")
        let from = world.queries.count
        var synced = 0
        let drafted = try await draftDappFeeSyncing(PathSyncs(), beforeSync: { try wallet.draftDappBalanceBeforeSync(carried, now: now) }, synced: { after in
            synced += 1
            return (try await wallet.syncFor(nil, after: after), Result { try wallet.draftDappBalance(carried, now: now) })
        })
        defer { drafted.clear() }
        XCTAssertEqual(synced, 1)
        XCTAssertEqual(world.calls("dust", "generation-paths", from: from).map(\.status), [500, 500, 500])
        XCTAssertNil(wallet.dust?.state.chains.first { $0.index == 8192 }?.generationPath)
        let r = drafted.review
        XCTAssertLessThan(try XCTUnwrap(Decimal(string: r.fee)), x)
        XCTAssertEqual(r.carried, r.fee)
        XCTAssertEqual(r.feeChains.count, 0)
        XCTAssertFalse(drafted.proves)
        XCTAssertEqual(r.feeRounds, 0)
        XCTAssertTrue(try XCTUnwrap(wallet.dust).state.chains.allSatisfy { $0.sentIn == nil }, "no chain held")
        print("DAPP-FEE-PRICES carries \(x): fee \(r.fee) at Preview's prices; the web wallet's \(between["web"]!["preview"]!["fee"]!.string!)")
    }

    func testASyncForADustChainsPathsReadsTheShieldedGroupTableAsAnySyncDoes() async throws {
        // 65 shielded coins, one in each of 65 groups: a sync's one call reads 32 groups. A Dust chain waits for its
        // generation path (as above).
        let world = try generationGroups(coins: (0..<65).map { PathsWorld.Coin(position: $0 * 256 + 5, value: 1) }, shieldedSize: 65 * 256 + 10)
        let wallet = try world.wallet()
        try await sync(wallet)
        // A dApp's fee needs the chain, not the shielded coins: the shielded table gets its one call.
        let from = world.queries.count
        let syncs = try await wallet.syncFor(nil)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(wallet.dust?.state.chains.first { $0.index == 8192 }?.generationPathHeight, 100)
        XCTAssertEqual(world.calls("dust", "generation-paths", from: from).count, 2)
        XCTAssertEqual(world.calls("shielded", "paths", from: from).count, 1)
        let drafted = try wallet.draftDappBalance(try deploy(), now: world.time)
        defer { drafted.clear() }
        XCTAssertTrue(drafted.review.feeChains.map(\.chain).contains(8192))
    }

    func testATransferWhoseDustModuleTheServerStopsServingIsRefusedTheModuleNamed() async throws {
        let world = try generationGroups()
        let wallet = try world.wallet()
        try await sync(wallet)
        world.dustGone = true
        do {
            _ = try await wallet.syncFor(try world.request("500"))
            XCTFail("synced")
        } catch let error as NotSynced {
            XCTAssertTrue(error.message.hasPrefix("the server does not serve mod-dust (404): the Dust chains cannot be synced (after 1 sync for the paths"),
                          error.message)
            XCTAssertTrue(error.forPage.hasPrefix("the server does not serve mod-dust (404): the Dust chains cannot be synced (after 1 sync for the paths"),
                          error.forPage)
        }
    }

    func testManyDustChainsFoundAndNotCheckedAreReadInTheOneSyncBeforeTheDraft() async throws {
        // 66 chains whose first-coin records lie in 66 rows of the one `first-coins` table (64 records a row): a sync's
        // call carries 32 rows, so it checks 32 chains and leaves 34 found and not checked.
        let world = try PathsWorld(PathsWorld.Shape(height: 100, coins: [PathsWorld.Coin(position: 3, value: 1000)], shieldedSize: 10,
                                                    chains: (0..<66).map { PathsWorld.Chain(index: $0 * 64, position: $0, nightValue: Self.night) },
                                                    dustSize: 100, firstCoins: 65 * 64 + 1))
        let wallet = try world.wallet()
        try await sync(wallet)
        let dust = try XCTUnwrap(wallet.dust)
        XCTAssertEqual(dust.state.chains.count, 32)
        XCTAssertEqual(dust.state.candidates.count, 34)
        let request = try world.request("500")
        XCTAssertEqual(wallet.notSynced(request).count, 34)
        XCTAssertEqual(wallet.notSynced(request).first, Unsynced(module: .dust, why: "Dust chain 2048: found, its first coin not checked yet"))

        // The sync before the draft reads every candidate's record, in two calls.
        let from = world.queries.count
        let syncs = try await wallet.syncFor(request)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(world.calls("dust", "first-coins", from: from).count, 2)
        XCTAssertEqual(dust.state.chains.count, 66)
        XCTAssertEqual(dust.state.candidates.count, 0)
        let drafted = try wallet.draft(request, now: world.time)
        defer { drafted.clear() }
        XCTAssertFalse(drafted.review.feeChains.isEmpty)
    }

    func testADustHalfWhoseFirstPrivateReadFailedIsSyncedBeforeTheDraft() async throws {
        // The first sync's Dust read fails at its call to `paths`: the scan found the chain, and no private read of the
        // Dust half passed (no manifest held), so which chains can pay is not known.
        let world = try PathsWorld(PathsWorld.Shape(height: 100, coins: [PathsWorld.Coin(position: 3, value: 1000)], shieldedSize: 10,
                                                    chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: Self.night)], dustSize: 4, firstCoins: 2))
        let wallet = try world.wallet()
        world.failing = { area, name in area == "dust" && name == "paths" }
        let report = try await wallet.sync()
        XCTAssertNotNil(report.error)
        let dust = try XCTUnwrap(wallet.dust)
        XCTAssertNil(dust.state.manifest)
        XCTAssertEqual(dust.state.candidates.map(\.index), [0])
        XCTAssertEqual(wallet.shielded.state.coins.map(\.pathHeight), [100])
        let request = try world.request("500")
        XCTAssertEqual(wallet.notSynced(request), [Unsynced(module: .dust, why: "the wallet's Dust has not synced yet")])

        // The server answers again: one sync before the draft checks the chain, which pays.
        world.failing = nil
        let syncs = try await wallet.syncFor(request)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(dust.state.chains.map(\.index), [0])
        let drafted = try wallet.draft(request, now: world.time)
        defer { drafted.clear() }
        XCTAssertEqual(drafted.review.feeChains.map(\.chain), [0])
    }

    // MARK: - B3: a coin found by the shielded re-read after a target move

    /// The Send sync's shielded half reads privately at 100; Dust's private read is refused `410` and the target moves to
    /// 101, where an output to the wallet arrived. The shielded re-read at 101 finds and settles the coin and sends no
    /// second `paths` call, so the coin has no path yet: it is synced before the draft, and spent from the first review.
    func testACoinFoundByTheShieldedReReadAfterATargetMoveIsSyncedBeforeTheDraft() async throws {
        // A coin of 1 in the full group 0; the open group 1 holds positions 256 to 299.
        let world = try PathsWorld(PathsWorld.Shape(height: 100, coins: [PathsWorld.Coin(position: 5, value: 1)], shieldedSize: 300,
                                                    chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: Self.night)], dustSize: 4, firstCoins: 2))
        // Height 101 is ready, with the output at position 300; the server shows 100 until Dust's first masks of 100.
        let received = try world.receive(1000)
        XCTAssertEqual(received, 300)
        world.height = 100
        world.moveOn = (prefix: "/dust/100/masks/", height: 101)
        let wallet = try world.wallet()
        try await sync(wallet)
        XCTAssertEqual(wallet.shielded.state.manifest?.height, 101)
        XCTAssertEqual(wallet.dust?.state.manifest?.height, 101)
        // One `paths` call, at 100: the re-read sent none. A call to `commitments` each private read, the one at 101
        // settling the coin found. The coin of group 0 is at 101 from its full record; the coin found has no path.
        XCTAssertEqual(world.calls("shielded", "paths").map(\.height), [100])
        XCTAssertEqual(world.calls("shielded", "commitments").map(\.height), [100, 101])
        XCTAssertEqual(wallet.shielded.state.coins.map(\.position), [5, 300])
        XCTAssertEqual(wallet.shielded.state.coins.map(\.pathHeight), [101, nil])
        let request = try world.request("500")
        XCTAssertEqual(wallet.notSynced(request), [Unsynced(module: .shielded, why: "the coin at position 300: its group was not read yet")])

        let from = world.queries.count
        let syncs = try await wallet.syncFor(request)
        XCTAssertEqual(syncs, 1)
        XCTAssertEqual(world.calls("shielded", "paths", from: from).map(\.height), [101])
        XCTAssertEqual(wallet.shielded.state.coins.map(\.pathHeight), [101, 101])
        let drafted = try wallet.draft(request, now: world.time)
        defer { drafted.clear() }
        XCTAssertEqual(drafted.review.inputs.map(\.position), [300])
    }
}
