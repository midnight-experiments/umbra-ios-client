// A dApp's transaction whose Dust registration lets NIGHT pay part of its fee (spec 00105, Decisions 10 and 11): the
// library counts that NIGHT from this wallet's unshielded rows, at the draft and at the check, from the same rows. The
// transactions and the web wallet's draft, seal, check and refusals of each are `Fixtures/dapp-allowance.json`
// (`scripts/dapp-allowance-web-wallet.mts`): the example counter's deploy with a registration of made-up NIGHT of the
// transfer fixture's wallet (`own`), of another key's (`foreign`).
//
// - `nightOutputs`: every unspent NIGHT row, to the millisecond, one without a block time at the draft's time, its flag
//   as held; a probe's rows (`countsNightOf`).
// - The registration drafts with no chain (its allowance is above the fee) and passes the check, which counts the rows
//   the draft counted; with rows that do not cover the allowance the draft refuses `InvalidRequest` in the web
//   wallet's words: a row a second later, a row marked generating, no row, a row without a block time, a row without
//   the flag, another key's registration.
// - `withNightRows` with `Wallet.readNightRows` against the stand-in `mod-unshielded` (`StandInUnshielded`): the rows
//   the draft counts read before it where they lack a field, and only those; the catch-up after a refusal above what
//   the NIGHT generated; a failed read in the web wallet's words; a refusal for another reason reads nothing.
// - The same on the wallet's own follower: an event of its socket during the catch-up (a frame that cannot be read, a
//   subscription acknowledged, the socket closed, Stop) has the routes read once more; a frame applied after the last
//   look at the rows, refused for its missing flag, has its row read and the fee drafted again, once.
// - `draftConnectorDappFee`: the order of the drafts and the syncs (Decision 8), the syncs of both drafts under one
//   bound.
// - Decision 13: under the chain's parameters with the least time to dismiss lowered to 5 ms, the registration's deploy
//   is refused at the draft, with no chain offered, with the chains offered, through the read of the rows and through
//   the connector's whole draft: `InvalidRequest`, in the library's words, drafted once, nothing read, no sync.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

final class DappAllowanceTests: XCTestCase {
    static let allowance: JSONValue = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/dapp-allowance.json")
        return try! JSON.value(String(decoding: try! Data(contentsOf: url), as: UTF8.self))
    }()

    private static var night: JSONValue { allowance["night"]! }
    private static var now: UInt64 { UInt64(allowance["now"]!.int!) }

    /// The fixture's NIGHT output as the wallet keeps its row.
    private static func row(blockTime: String?, generates: Bool?, spentHeight: Int? = nil, tokenType: String = nightTokenType,
                            intentHash: String? = nil) -> UnshieldedOutput {
        UnshieldedOutput(row: UnshieldedRow(intentHash: intentHash ?? night["intentHash"]!.string!, outputNo: night["outputNo"]!.int!, tokenType: tokenType,
                                            value: night["value"]!.string!, height: 5, txIndex: 0, blockTime: blockTime, spentHeight: spentHeight,
                                            spentTxIndex: spentHeight.map { _ in 0 }, registeredForDustGeneration: generates))
    }

    /// The transfer fixture's wallet with the fee case's Dust and `outputs` as its unshielded rows.
    private static func wallet(_ outputs: [UnshieldedOutput]) throws -> Wallet {
        let wallet = try SentTransferTests.seeded(MemoryStorage(), unshielded: true, feeCase: allowance["feeCase"]!.string!)
        wallet.unshielded!.state.outputs = outputs
        return wallet
    }

    private static func transaction(_ name: String) throws -> Data {
        Data(try SentTransferTests.hex(allowance[name]?["transaction"]))
    }

    /// The ledger parameters of the transfer fixture's chain (the seeded wallet keeps no sync's).
    private static var parameters: JSONValue { SentTransferTests.fixture["sync"]!["parameters"]! }

    /// The fee of `name`'s transaction drafted from `wallet`'s last sync, at the fixture's time, counting the wallet's
    /// NIGHT rows, as `Wallet.draftDappBalance` drafts it.
    private static func draft(_ name: String, _ wallet: Wallet) throws -> DraftedDappBalance {
        try draft(try transaction(name), wallet)
    }

    private static func draft(_ transaction: Data, _ wallet: Wallet, under: JSONValue = parameters) throws -> DraftedDappBalance {
        try draftDappBalance(keys: wallet.keys, dust: wallet.dust, network: wallet.network, parameters: under, transaction: transaction,
                             night: wallet.nightOutputs(now: now), now: now)
    }

    /// `transaction`'s fee drafted with no chain of `wallet`'s offered (`draftCarriedDappBalance`, as
    /// `Wallet.draftDappBalanceBeforeSync` drafts it).
    private static func carried(_ transaction: Data, _ wallet: Wallet, under: JSONValue = parameters) throws -> DraftedDappBalance? {
        try draftCarriedDappBalance(keys: wallet.keys, network: wallet.network, parameters: under, transaction: transaction,
                                    night: wallet.nightOutputs(now: now), now: now)
    }

    /// The chain's parameters with the ledger's limit on the time to dismiss lowered: at least 5 ms (15 ms) and 0.016 µs
    /// a byte (2 µs). Both are picoseconds in SCALE's compact form, side by side: the time a byte, then the least time.
    private static func slowToDismiss() throws -> JSONValue {
        let hex = try XCTUnwrap(parameters["parameters"]?.string)
        var bytes = try Bytes.fromHex(String(hex.dropFirst(2)))
        let limits = try Bytes.fromHex("02127a00" + "0700d6117e03")
        let at = (0...(bytes.count - limits.count)).filter { i in limits.indices.allSatisfy { bytes[i + $0] == limits[$0] } }
        XCTAssertEqual(at.count, 1, "the limits are found once")
        bytes.replaceSubrange(at[0]..<at[0] + limits.count, with: try Bytes.fromHex("02000100" + "0700f2052a01"))
        return .object([("parameters", .string("0x" + Bytes.hex(bytes)))])
    }

    /// The library's refusal of `name`'s case (`own`'s refusals), `InvalidRequest`.
    private static func refusal(_ name: String) -> ConnectorError {
        ConnectorError(.invalidRequest, allowance["own"]!["refusals"]![name]!["reason"]!.string!)
    }

    private static func near(_ a: String, _ b: String?) -> Bool {
        guard let x = Decimal(string: a), let y = b.flatMap({ Decimal(string: $0) }), y > 0 else { return false }
        return (x > y ? x - y : y - x) * 1000 <= y
    }

    func testTheNightRowsAreEveryUnspentNightRowAndOneWithoutABlockTimeIsAtTheDraftsTime() throws {
        let made = Self.night["blockTime"]!.string!
        XCTAssertTrue(made.hasSuffix(".750Z"), made)
        let other = String(repeating: "cd", count: 32)
        let timeless = String(repeating: "34", count: 32)
        let outputs = [
            Self.row(blockTime: made, generates: false),
            Self.row(blockTime: made, generates: nil, intentHash: other),
            Self.row(blockTime: made, generates: true, spentHeight: 9, intentHash: String(repeating: "ef", count: 32)),
            Self.row(blockTime: made, generates: false, tokenType: String(repeating: "7c", count: 32), intentHash: String(repeating: "12", count: 32)),
            Self.row(blockTime: nil, generates: nil, intentHash: timeless),
            Self.row(blockTime: "not a time", generates: false, intentHash: String(repeating: "56", count: 32)),
        ]
        let night = nightOutputs(outputs, now: Self.now)
        XCTAssertEqual(night.map(\.intentHash), [Self.night["intentHash"]!.string!, other, timeless, String(repeating: "56", count: 32)].map {
            Data(try! Bytes.fromHex($0))
        }, "unspent NIGHT, in the rows' order")
        XCTAssertEqual(night[0], NightOutput(intentHash: Data(try Bytes.fromHex(Self.night["intentHash"]!.string!)), outputNo: UInt32(Self.night["outputNo"]!.int!),
                                             value: Self.night["value"]!.string!, blockTimeMs: UInt64(try millisecondsOf(iso: made)),
                                             registeredForDustGeneration: false))
        XCTAssertEqual(night[0].blockTimeMs % 1000, 750, "to the millisecond: the library rounds down")
        XCTAssertNil(night[1].registeredForDustGeneration, "the flag as held: none")
        XCTAssertEqual(night[2].blockTimeMs, Self.now * 1000, "no block time: the draft's time, so it counts nothing it generated")
        XCTAssertNil(night[2].registeredForDustGeneration)
        XCTAssertEqual(night[3].blockTimeMs, Self.now * 1000, "a block time that does not read: the same")
        XCTAssertEqual(try Self.wallet(outputs).nightOutputs(now: Self.now), night)
        // A probe's rows: the probed without their flag, every other with its flag or false.
        let probe = nightOutputs(outputs, now: Self.now, probing: [outputs[0].row.key])
        XCTAssertEqual(probe.map(\.registeredForDustGeneration), [nil, false, false, false])
        XCTAssertEqual(probe.map(\.blockTimeMs), night.map(\.blockTimeMs))
        XCTAssertEqual(nightOutputs(outputs, now: Self.now, probing: []).map(\.registeredForDustGeneration), [false, false, false, false])
    }

    /// The use case of Decision 10: the registration's allowance is what this wallet's NIGHT generated from its block
    /// (400.250 s before, counted from the second it rounds down to: 401 s) to the registration, more than the fee. No
    /// chain is taken, nothing is proved, the fee is the web wallet's (within 0.1%); sealed alone, it passes the check,
    /// which counts the rows the draft counted. The check without them refuses, as the web wallet's check does.
    func testARegistrationOfThisWalletsNightPaysItsFeeAndPassesTheCheckWithTheSameRows() throws {
        let wallet = try Self.wallet([Self.row(blockTime: Self.night["blockTime"]!.string!, generates: false)])
        let own = Self.allowance["own"]!
        let drafted = try Self.draft("own", wallet)
        defer { drafted.clear() }
        let r = drafted.review
        XCTAssertFalse(drafted.proves)
        XCTAssertEqual(r.feeChains.count, 0)
        XCTAssertEqual(r.carried, r.fee)
        XCTAssertEqual(r.feeRounds, 0)
        XCTAssertLessThan(Decimal(string: r.fee)!, Decimal(string: Self.night["allowance"]!.string!)!)
        XCTAssertTrue(Self.near(r.fee, own["web"]?["fee"]?.string), "the fee \(r.fee) against the web wallet's \(own["web"]?["fee"]?.string ?? "none")")
        XCTAssertEqual(own["web"]?["carried"]?.string, own["web"]?["fee"]?.string)
        XCTAssertEqual(drafted.night, wallet.nightOutputs(now: Self.now), "the draft keeps the rows it counted")
        let sealed = try drafted.seal(provedFee: nil)
        XCTAssertNoThrow(try drafted.check(sealed, now: Self.now))
        print("DAPP-ALLOWANCE own: fee \(r.fee), carried \(r.carried), allowance \(Self.night["allowance"]!.string!), sealed \(sealed.transaction.count) bytes")
        // The same draft holding no rows: the check counts 0 Dust for the registration.
        let bare = DraftedDappBalance(review: r, transaction: drafted.transaction, network: drafted.network, ledgerParameters: drafted.ledgerParameters,
                                      balancing: Data(), keys: wallet.keys, night: [])
        XCTAssertThrowsError(try bare.check(sealed, now: Self.now)) { error in
            XCTAssertTrue(connectorReason(error).contains("insufficient dust to cover registration fee allowance: 0 available"), connectorReason(error))
        }
        XCTAssertTrue(own["web"]?["withoutRows"]?["reason"]?.string?.contains("insufficient dust to cover registration fee allowance: 0 available") ?? false)
    }

    /// Rows that do not cover the allowance refuse the draft `InvalidRequest`, before anything is held or priced, in the
    /// web wallet's words: the row a second later (400 s generated), marked generating, missing, without a block time
    /// (a frame's row: left out, so missing), without the flag; another key's registration whatever the rows.
    func testTheDraftRefusesAnAllowanceItsRowsDoNotCoverInTheWebWalletsWords() throws {
        let made = Self.night["blockTime"]!.string!
        let refusals = Self.allowance["own"]!["refusals"]!
        let cases: [(String, [UnshieldedOutput], String)] = [
            ("a second later", [Self.row(blockTime: Self.night["laterBlockTime"]!.string!, generates: false)], refusals["later"]!["reason"]!.string!),
            ("generating", [Self.row(blockTime: made, generates: true)], refusals["generating"]!["reason"]!.string!),
            ("no row", [], refusals["none"]!["reason"]!.string!),
            ("no block time", [Self.row(blockTime: nil, generates: false)], refusals["none"]!["reason"]!.string!),
            ("spent", [Self.row(blockTime: made, generates: false, spentHeight: 6)], refusals["none"]!["reason"]!.string!),
            ("no flag", [Self.row(blockTime: made, generates: nil)], allowanceFlagUnknown),
            ("no block time, no flag", [Self.row(blockTime: nil, generates: nil)], allowanceFlagUnknown),
        ]
        for (name, outputs, words) in cases {
            let wallet = try Self.wallet(outputs)
            XCTAssertThrowsError(try Self.draft("own", wallet), name) { error in
                guard let e = error as? ConnectorError else { return XCTFail("\(name): \(error)") }
                XCTAssertEqual(e.code, .invalidRequest, name)
                XCTAssertEqual(e.reason, words, name)
            }
            XCTAssertTrue(try XCTUnwrap(wallet.dust).state.chains.allSatisfy { $0.sentIn == nil }, "\(name): no chain held")
        }
        let perSecond = Decimal(string: Self.night["perSecond"]!.string!)!
        XCTAssertTrue(refusals["later"]!["reason"]!.string!.hasSuffix("has generated \(Decimal(string: Self.night["allowance"]!.string!)! - perSecond)"))
        // Another key's registration: refused whatever the rows, with no read of them to come.
        let wallet = try Self.wallet([Self.row(blockTime: made, generates: false)])
        XCTAssertThrowsError(try Self.draft("foreign", wallet)) { error in
            guard let e = error as? ConnectorError else { return XCTFail("\(error)") }
            XCTAssertEqual(e.code, .invalidRequest)
            XCTAssertEqual(e.reason, refusals["foreign"]!["reason"]!.string!)
            XCTAssertTrue(e.reason.contains(Self.allowance["foreign"]!["key"]!.string!))
        }
        // The probe: the draft counts the wallet's row for its registration, none for another key's, none of a deploy
        // that registers nothing.
        let key = Self.row(blockTime: made, generates: false).row.key
        func counts(_ name: String, _ probed: Set<String>, _ w: Wallet = wallet) throws -> Bool {
            countsNightOf(keys: w.keys, network: w.network, parameters: Self.parameters, transaction: try Self.transaction(name),
                          outputs: w.unshielded!.state.outputs, probed: probed, now: Self.now)
        }
        XCTAssertTrue(try counts("own", [key]))
        XCTAssertTrue(try counts("own", [key], try Self.wallet([Self.row(blockTime: Self.night["laterBlockTime"]!.string!, generates: true)])),
                      "counted whatever the row's time and flag")
        XCTAssertFalse(try counts("own", [String(repeating: "ab", count: 32) + "/0"]))
        XCTAssertFalse(try counts("own", []))
        XCTAssertFalse(try counts("foreign", [key]))
        let whole = Data(try SentTransferTests.hex(SentTransferTests.carried["whole"]?["transaction"]))
        XCTAssertFalse(countsNightOf(keys: wallet.keys, network: wallet.network, parameters: Self.parameters, transaction: whole,
                                     outputs: wallet.unshielded!.state.outputs, probed: [key], now: Self.now))
        // The refusals after which the wallet reads its routes again.
        XCTAssertTrue(aboveGenerated(Self.refusal("later")))
        XCTAssertTrue(aboveGenerated(Self.refusal("generating")))
        XCTAssertTrue(aboveGenerated(Self.refusal("none")))
        XCTAssertFalse(aboveGenerated(ConnectorError(.invalidRequest, allowanceFlagUnknown)))
        XCTAssertFalse(aboveGenerated(Self.refusal("foreign")))
        XCTAssertFalse(aboveGenerated(ConnectorError(.internalError, Self.refusal("later").reason)))
    }

    // MARK: - reading the rows the draft counts

    /// The wallet's synced height in the tests below, and the height of the fixture's NIGHT output.
    private static let synced = 7
    private static let made = 5

    /// The fixture's NIGHT output on the stand-in's chain, at `blockTime` (its own by default).
    private static func onChain(_ mock: StandInUnshielded, blockTime: String? = nil, height: Int = made) -> ChainRow {
        let row = ChainRow(intentHash: night["intentHash"]!.string!, outputNo: night["outputNo"]!.int!, tokenType: nightTokenType,
                           value: night["value"]!.string!, height: height, txIndex: 0, spentHeight: nil, spentTxIndex: nil)
        mock.add(row)
        mock.blockTimes[row.key] = blockTime ?? night["blockTime"]!.string!
        return row
    }

    /// The fixture's NIGHT output as the wallet holds it: whole, or as a topic's frame brings it (no block time), or as a
    /// row stored before the wallet kept the flag.
    private static func held(_ blockTime: String?, _ generates: Bool?, height: Int = made) -> UnshieldedOutput {
        var o = row(blockTime: blockTime, generates: generates)
        o.row.height = height
        return o
    }

    /// The transfer fixture's wallet reading its unshielded rows from `mock`, holding `outputs`, synced to `height`.
    private static func served(_ outputs: [UnshieldedOutput], height: Int = synced) throws -> (Wallet, StandInUnshielded) {
        let mock = StandInUnshielded(address: "", height: synced)
        let wallet = try SentTransferTests.seeded(MemoryStorage(), unshielded: true, feeCase: allowance["feeCase"]!.string!, transport: mock)
        let half = try XCTUnwrap(wallet.unshielded)
        mock.address = half.address
        mock.addressPrefix = String(half.address.prefix { $0 != "1" }) + "1"
        half.state.outputs = outputs
        half.state.height = height
        half.state.hash = mock.hash(height)
        try half.save()
        return (wallet, mock)
    }

    /// The fee of `transaction` drafted from `wallet` with its NIGHT rows read where the draft counts one they lack
    /// (`withNightRows`, as the connector drafts it); `drafts` counts the drafts.
    private static func read(_ wallet: Wallet, _ transaction: Data, drafts: inout Int, under: JSONValue = parameters) async throws -> DraftedDappBalance {
        var made = 0
        defer { drafts += made }
        return try await withNightRows({
            made += 1
            return try draft(transaction, wallet, under: under)
        }, read: { since, catchUp in await wallet.readNightRows(transaction, now: now, since: since, catchUp: catchUp, parameters: under) })
    }

    private static func refused(_ body: () async throws -> Any) async -> Error? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }

    func testTheRowsTheDraftCountsAreReadBeforeItWhereTheyLackAField() async throws {
        let own = try Self.transaction("own")
        var drafts = 0
        // A row a topic's frame brought (no block time, no flag): read above the height before its own (5), as the web
        // wallet reads it; no catch-up. The fee is then the registration's, drafted with no chain, and checked.
        var (wallet, mock) = try Self.served([Self.held(nil, nil)])
        let whole = Self.onChain(mock).key
        let drafted = try await Self.read(wallet, own, drafts: &drafts)
        defer { drafted.clear() }
        XCTAssertEqual(mock.requests, ["changes since=4 200"])
        XCTAssertEqual(wallet.unshielded!.state.outputs.map(\.row), [Self.held(Self.night["blockTime"]!.string!, false).row])
        XCTAssertEqual(drafted.review.fee, drafted.review.carried)
        XCTAssertEqual(drafted.review.feeChains.count, 0)
        XCTAssertNoThrow(try drafted.check(try drafted.seal(provedFee: nil), now: Self.now))
        XCTAssertEqual(drafts, 1)
        // Held whole now: drafted again with no read.
        _ = try await Self.read(wallet, own, drafts: &drafts)
        XCTAssertEqual(mock.requests.count, 1)

        // Only the rows the draft counts: a row of other NIGHT lower down without its flag is not read for; the read
        // starts above the counted row.
        let other = UnshieldedOutput(row: UnshieldedRow(intentHash: String(repeating: "cd", count: 32), outputNo: 0, tokenType: nightTokenType, value: "9",
                                                        height: 2, txIndex: 0, blockTime: nil, spentHeight: nil, spentTxIndex: nil))
        (wallet, mock) = try Self.served([other, Self.held(nil, false)])
        _ = Self.onChain(mock)
        _ = try await Self.read(wallet, own, drafts: &drafts)
        XCTAssertEqual(mock.requests, ["changes since=4 200"])
        XCTAssertNil(wallet.unshielded!.state.outputs[0].row.blockTime, "a row the draft does not count is not read for")

        // Read, and still above what the NIGHT generated (a second later): a catch-up of the routes, which brings
        // nothing; refused as the library refuses.
        (wallet, mock) = try Self.served([Self.held(nil, nil)])
        _ = Self.onChain(mock, blockTime: Self.night["laterBlockTime"]!.string!)
        drafts = 0
        var error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        XCTAssertEqual(error as? ConnectorError, Self.refusal("later"))
        XCTAssertEqual(mock.requests, ["changes since=4 200", "changes since=\(Self.synced) 200"])
        XCTAssertEqual(drafts, 1, "the catch-up brought nothing: no draft again")
        // Held whole and above: the catch-up alone.
        (wallet, mock) = try Self.served([Self.held(Self.night["laterBlockTime"]!.string!, false)])
        _ = Self.onChain(mock, blockTime: Self.night["laterBlockTime"]!.string!)
        error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        XCTAssertEqual(error as? ConnectorError, Self.refusal("later"))
        XCTAssertEqual(mock.requests, ["changes since=\(Self.synced) 200"])
        // The server says it generates: the library's refusal for NIGHT that generates.
        (wallet, mock) = try Self.served([Self.held(Self.night["blockTime"]!.string!, nil)])
        _ = Self.onChain(mock)
        mock.registered = "true"
        error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        XCTAssertEqual(error as? ConnectorError, Self.refusal("generating"))
        XCTAssertEqual(mock.requests, ["changes since=4 200", "changes since=\(Self.synced) 200"])
        // The server does not say: the allowance cannot be checked (Decision 11), refused at the draft.
        (wallet, mock) = try Self.served([Self.held(nil, nil)])
        _ = Self.onChain(mock)
        mock.registered = "null"
        error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        XCTAssertEqual(error as? ConnectorError, ConnectorError(.invalidRequest, allowanceFlagUnknown))
        XCTAssertEqual(mock.requests, ["changes since=4 200"])
        XCTAssertEqual(wallet.unshielded!.state.outputs.map(\.row.blockTime), [Self.night["blockTime"]!.string!], "the block time taken, the flag none")

        // NIGHT the wallet does not hold yet (a frame missed since its sync at 6): the catch-up brings it, drafted again.
        (wallet, mock) = try Self.served([], height: 6)
        _ = Self.onChain(mock, height: 7)
        drafts = 0
        let caught = try await Self.read(wallet, own, drafts: &drafts)
        defer { caught.clear() }
        XCTAssertEqual(drafts, 2)
        XCTAssertEqual(caught.review.fee, caught.review.carried)
        XCTAssertEqual(mock.requests, ["changes since=6 200"])
        XCTAssertEqual(wallet.unshielded!.state.outputs.map(\.row.key), [whole])
    }

    /// The catch-up's rows compared with those the read before the draft left, not with those it starts from: NIGHT a
    /// message brings between the refused draft and the catch-up (the follower applies it there) counts, and the fee is
    /// drafted again.
    func testNightTheFollowerBringsAfterTheRefusedDraftIsDraftedAgain() async throws {
        let own = try Self.transaction("own")
        let (wallet, mock) = try Self.served([])
        _ = Self.onChain(mock)
        var drafts = 0
        let drafted = try await withNightRows({ () -> DraftedDappBalance in
            drafts += 1
            do {
                return try Self.draft(own, wallet)
            } catch {
                // The follower applies a frame of the next height with the row, whole as a route gives it.
                let half = wallet.unshielded!
                half.state.outputs = [Self.held(Self.night["blockTime"]!.string!, false)]
                half.state.height = Self.synced
                half.state.hash = mock.hash(Self.synced)
                throw error
            }
        }, read: { since, catchUp in await wallet.readNightRows(own, now: Self.now, since: since, catchUp: catchUp, parameters: Self.parameters) })
        defer { drafted.clear() }
        XCTAssertEqual(drafts, 2)
        XCTAssertEqual(mock.requests, ["changes since=\(Self.synced) 200"], "the catch-up brought nothing new")
        XCTAssertEqual(drafted.review.fee, drafted.review.carried)
    }

    /// A hold of the follower's frames (`Wallet.readNightRows`' `hold`, the app model's): it counts the reads it holds and
    /// applies, at the end of its `at`-th, a frame with the registered row (no block time, no flag), as the model applies
    /// the frames it held.
    private final class FrameHold {
        let wallet: Wallet
        let at: Int
        var holds = 0
        init(_ wallet: Wallet, at: Int) {
            self.wallet = wallet
            self.at = at
        }
        func hold(_ read: () async -> Void) async -> Bool {
            holds += 1
            await read()
            if holds == at { wallet.unshielded!.state.outputs.append(DappAllowanceTests.held(nil, nil)) }
            return true
        }
    }

    /// The fee of `own` drafted through `withNightRows` with each read held by `frames`; `drafts` counts the drafts.
    private static func heldDraft(_ wallet: Wallet, _ frames: FrameHold, drafts: inout Int) async throws -> DraftedDappBalance {
        let own = try transaction("own")
        var made = 0
        defer { drafts += made }
        return try await withNightRows({
            made += 1
            return try draft(own, wallet)
        }, read: { since, catchUp in await wallet.readNightRows(own, now: now, since: since, catchUp: catchUp, parameters: parameters, hold: frames.hold) })
    }

    /// NIGHT a frame held during the catch-up brings, the routes bringing nothing: once the frame is applied, its row is
    /// read and the fee drafted again. With no frame, one hold and nothing more read.
    func testNightAFrameHeldDuringTheCatchUpBringsIsReadAndDraftedAgain() async throws {
        let own = try Self.transaction("own")
        let (wallet, mock) = try Self.served([])
        _ = Self.onChain(mock)
        let none = FrameHold(wallet, at: 0)
        _ = await wallet.readNightRows(own, now: Self.now, since: nil, parameters: Self.parameters, hold: none.hold)
        XCTAssertEqual(none.holds, 2, "the read, the look at the rows after it")
        XCTAssertEqual(mock.requests, [], "no frame: nothing read")
        let frames = FrameHold(wallet, at: 3)
        var drafts = 0
        let drafted = try await Self.heldDraft(wallet, frames, drafts: &drafts)
        defer { drafted.clear() }
        XCTAssertEqual(drafts, 2)
        XCTAssertEqual(frames.holds, 4, "the read before and its look, the catch-up and its look with the frame's fields")
        XCTAssertEqual(mock.requests, ["changes since=\(Self.synced) 200", "changes since=4 200"],
                       "the catch-up brought nothing new; the frame's row is read above the height before its own")
        XCTAssertEqual(wallet.unshielded!.state.outputs.map(\.row), [Self.held(Self.night["blockTime"]!.string!, false).row])
        XCTAssertEqual(drafted.review.fee, drafted.review.carried)
    }

    /// NIGHT a frame held during the read before the draft brings: its row is read before the draft, which would refuse
    /// it for the flag, and the fee is drafted once.
    func testNightAFrameHeldDuringTheFirstReadBringsIsReadBeforeTheDraft() async throws {
        let (wallet, mock) = try Self.served([])
        _ = Self.onChain(mock)
        let frames = FrameHold(wallet, at: 1)
        var drafts = 0
        let drafted = try await Self.heldDraft(wallet, frames, drafts: &drafts)
        defer { drafted.clear() }
        XCTAssertEqual(drafts, 1)
        XCTAssertEqual(frames.holds, 2, "the read, its look with the frame's fields")
        XCTAssertEqual(mock.requests, ["changes since=4 200"])
        XCTAssertEqual(wallet.unshielded!.state.outputs.map(\.row), [Self.held(Self.night["blockTime"]!.string!, false).row])
        XCTAssertEqual(drafted.review.fee, drafted.review.carried)
    }

    /// NIGHT a frame held during a catch-up whose routes changed other rows brings: its row is read too before the
    /// second draft.
    func testNightAFrameHeldDuringACatchUpThatChangedOtherRowsIsReadToo() async throws {
        let (wallet, mock) = try Self.served([])
        _ = Self.onChain(mock)
        // Another NIGHT row of this wallet, whole, that the catch-up's routes bring (above the wallet's height).
        let other = ChainRow(intentHash: String(repeating: "cd", count: 32), outputNo: 0, tokenType: nightTokenType, value: "9",
                             height: Self.synced + 1, txIndex: 0, spentHeight: nil, spentTxIndex: nil)
        mock.add(other)
        mock.blockTimes[other.key] = Self.night["blockTime"]!.string!
        mock.height = Self.synced + 1
        let frames = FrameHold(wallet, at: 3)
        var drafts = 0
        let drafted = try await Self.heldDraft(wallet, frames, drafts: &drafts)
        defer { drafted.clear() }
        XCTAssertEqual(drafts, 2)
        XCTAssertEqual(frames.holds, 4)
        XCTAssertEqual(mock.requests, ["changes since=\(Self.synced) 200", "changes since=4 200"])
        let rows = wallet.unshielded!.state.outputs.map(\.row)
        XCTAssertEqual(rows.map(\.key), [other.key, Self.held(nil, nil).row.key])
        XCTAssertEqual(rows.last, Self.held(Self.night["blockTime"]!.string!, false).row)
        XCTAssertEqual(drafted.review.fee, drafted.review.carried)
    }

    /// The wallet's own follower, its socket opened by hand and in step at the wallet's height, and the hold of its frames
    /// as the app model makes it: `events` runs at the end of the `at`-th read, before the frames are released.
    private final class LiveHold {
        let follow: Follow
        let at: Int
        let events: (Follow) -> Void
        var holds = 0
        init(_ wallet: Wallet, at: Int, _ events: @escaping (Follow) -> Void) async {
            follow = wallet.follow()
            self.at = at
            self.events = events
            follow.connecting()
            _ = follow.opened()
            follow.received(#"{"type":"subscribed","topics":["shielded.generations","unshielded.changes"],"height":"\#(DappAllowanceTests.synced)"}"#)
            follow.holdFrames()
            await wallet.readUnshielded()
            follow.releaseFrames()
            XCTAssertTrue(follow.unshieldedInStep)
        }
        func hold(_ read: () async -> Void) async -> Bool {
            holds += 1
            follow.holdFrames()
            await read()
            if holds == at { events(follow) }
            return follow.releaseFrames()
        }
    }

    /// The next block, made with the fixture's NIGHT output: its frame, which says neither the block time nor the flag.
    private static func nextBlock(_ mock: StandInUnshielded) -> String {
        mock.height = synced + 1
        let entry = StandInUnshielded.entry(onChain(mock, height: synced + 1)).replacingOccurrences(of: #","registeredForDustGeneration":false"#, with: "")
        return mock.frame(synced + 1, created: [entry])
    }

    /// The registered NIGHT's frame arrives during the catch-up's read, whose routes do not have it yet, and an event of
    /// the socket keeps the release from applying it: a frame that cannot be read (the follower's own read is due first), a
    /// subscription acknowledged, the socket closed, Stop. The catch-up reads the routes once more and the fee is drafted
    /// again. With no such event the release applies the frame, and only its row is read.
    func testAnEventOfTheSocketDuringTheCatchUpReadsTheRoutesOnceMore() async throws {
        let subscribed = #"{"type":"subscribed","topics":["shielded.generations","unshielded.changes"],"height":"\#(Self.synced)"}"#
        let events: [(name: String, first: Bool, event: (Follow) -> Void)] = [
            ("no event", false, { _ in }),
            ("a frame that cannot be read", false, { $0.received("{") }),
            ("a subscription", true, { $0.connecting(); _ = $0.opened(); $0.received(subscribed) }),
            ("closed", false, { _ = $0.closed() }),
            ("stopped", false, { $0.stop() }),
        ]
        let own = try Self.transaction("own")
        for (name, first, event) in events {
            let (wallet, mock) = try Self.served([])
            let live = await LiveHold(wallet, at: 3) { follow in
                let frame = Self.nextBlock(mock)
                if first { event(follow) }
                follow.received(frame)
                if !first { event(follow) }
            }
            let settled = mock.requests.count
            var drafts = 0
            let drafted = try await withNightRows({ () -> DraftedDappBalance in
                drafts += 1
                return try Self.draft(own, wallet)
            }, read: { since, catchUp in
                await wallet.readNightRows(own, now: Self.now, since: since, catchUp: catchUp, parameters: Self.parameters, hold: live.hold)
            })
            defer { drafted.clear() }
            XCTAssertEqual(drafts, 2, name)
            XCTAssertEqual(live.holds, 4, name)
            XCTAssertEqual(Array(mock.requests.dropFirst(settled)), ["changes since=\(Self.synced) 200", "changes since=\(Self.synced) 200"],
                           "\(name): the catch-up, then the routes or the frame's row")
            let half = wallet.unshielded!
            XCTAssertEqual(half.state.height, Self.synced + 1, name)
            XCTAssertEqual(half.state.outputs.map(\.row), [Self.held(Self.night["blockTime"]!.string!, false, height: Self.synced + 1).row], name)
            XCTAssertNil(live.follow.unshieldedDueAt, "\(name): the follower owes no read of its own")
            XCTAssertEqual(drafted.review.fee, drafted.review.carried, name)
        }
    }

    /// The registered NIGHT's frame applied after the wallet's last look at its rows and before the draft: between the read
    /// before the draft and the draft, or during the read of another frame's row. Refused for the flag the frame does not
    /// give, its row is read, with no catch-up, and the fee drafted again. One request.
    func testNightAFrameBringsBetweenTheReadAndTheDraftIsReadAndDraftedAgain() async throws {
        let own = try Self.transaction("own")
        for during in [false, true] {
            let (wallet, mock) = try Self.served([])
            let half = wallet.unshielded!
            let live = await LiveHold(wallet, at: during ? 2 : 0) { $0.received(Self.nextBlock(mock)) }
            var other = Self.held(Self.night["blockTime"]!.string!, false)
            other.row.intentHash = String(repeating: "cd", count: 32)
            let settled = mock.requests.count
            var refusals: [String] = []
            var drafts = 0
            let drafted = try await withNightRows({ () -> DraftedDappBalance in
                drafts += 1
                if !during && drafts == 1 { live.follow.received(Self.nextBlock(mock)) }
                do { return try Self.draft(own, wallet) } catch {
                    refusals.append((error as? ConnectorError)?.reason ?? "\(error)")
                    throw error
                }
            }, read: { since, catchUp in
                await wallet.readNightRows(own, now: Self.now, since: since, catchUp: catchUp, parameters: Self.parameters) { read in
                    let covered = await live.hold(read)
                    if during && live.holds == 1 { half.state.outputs = [other] }
                    return covered
                }
            })
            defer { drafted.clear() }
            XCTAssertEqual(drafts, 2)
            XCTAssertEqual(refusals, [allowanceFlagUnknown])
            XCTAssertEqual(Array(mock.requests.dropFirst(settled)), ["changes since=\(Self.synced) 200"], "the frame's row alone")
            XCTAssertEqual(half.state.outputs.map(\.row).filter { $0.height > Self.synced },
                           [Self.held(Self.night["blockTime"]!.string!, false, height: Self.synced + 1).row])
            XCTAssertEqual(drafted.review.fee, drafted.review.carried)
        }
    }

    func testAFailedReadOfTheRowsRefusesInTheWebWalletsWords() async throws {
        let own = try Self.transaction("own")
        var drafts = 0
        var (wallet, mock) = try Self.served([Self.held(nil, nil)])
        _ = Self.onChain(mock)
        mock.failing = true
        mock.failureNamesTheRequest = true
        let address = wallet.unshielded!.address
        func reason() async -> String {
            let probe = UnshieldedClient(base: "http://stand-in", transport: mock)
            let e = await Self.refused { try await probe.changes(address: address, since: 4, limit: unshieldedPageLimit) }
            return describeError(e!).replacingOccurrences(of: address, with: "…")
        }
        var error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        var words = await reason()
        XCTAssertTrue(words.hasPrefix("ServerError: ") && words.contains("…") && !words.contains(address), words)
        XCTAssertEqual(error as? ConnectorError, ConnectorError(.internalError,
            "the creation time of this wallet's NIGHT the transaction registers could not be read: \(words)"))
        XCTAssertEqual(wallet.unshielded!.state.outputs.map(\.row), [Self.held(nil, nil).row], "nothing kept")
        XCTAssertEqual(drafts, 0, "refused before the draft")
        // A row stored before the wallet kept the flag: the flag's words.
        (wallet, mock) = try Self.served([Self.held(Self.night["blockTime"]!.string!, nil)])
        _ = Self.onChain(mock)
        mock.failing = true
        mock.failureNamesTheRequest = true
        error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        words = await reason()
        XCTAssertEqual(error as? ConnectorError, ConnectorError(.internalError,
            "whether this wallet's NIGHT the transaction registers already generates Dust could not be read: \(words)"))
        // The words are chosen among the rows the draft counts: a row it does not count lacks its block time.
        let other = UnshieldedOutput(row: UnshieldedRow(intentHash: String(repeating: "cd", count: 32), outputNo: 0, tokenType: nightTokenType, value: "9",
                                                        height: 6, txIndex: 0, blockTime: nil, spentHeight: nil, spentTxIndex: nil))
        (wallet, mock) = try Self.served([Self.held(Self.night["blockTime"]!.string!, nil), other])
        mock.failing = true
        error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        XCTAssertTrue((error as? ConnectorError)?.reason.hasPrefix("whether this wallet's NIGHT the transaction registers already generates Dust could not "
            + "be read: ") ?? false, "\(String(describing: error))")
        // The module not served, and a synced height above the server's: named as the web wallet names them.
        (wallet, mock) = try Self.served([Self.held(nil, nil)])
        mock.served = false
        error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        XCTAssertTrue((error as? ConnectorError)?.reason.contains(" could not be read: NotServed: the server does not serve ") ?? false,
                      "\(String(describing: error))")
        (wallet, mock) = try Self.served([Self.held(nil, nil)])
        mock.height = 3
        error = await Self.refused { try await Self.read(wallet, own, drafts: &drafts) }
        XCTAssertTrue((error as? ConnectorError)?.reason.contains(" could not be read: SinceAhead: the server has not reached height 4") ?? false,
                      "\(String(describing: error))")
    }

    func testAnAllowanceRefusedForAnotherReasonReadsNothing() async throws {
        let (wallet, mock) = try Self.served([Self.held(nil, nil)])
        _ = Self.onChain(mock)
        var drafts = 0
        let error = await Self.refused { try await Self.read(wallet, try Self.transaction("foreign"), drafts: &drafts) }
        XCTAssertEqual(error as? ConnectorError, Self.refusal("foreign"))
        // A deploy that registers nothing, its fee all carried (`dapp-carried.json`): drafted with no read.
        let whole = Data(try SentTransferTests.hex(SentTransferTests.carried["whole"]?["transaction"]))
        let drafted = try await Self.read(wallet, whole, drafts: &drafts)
        drafted.clear()
        XCTAssertEqual(mock.requests, [])
        XCTAssertEqual(wallet.unshielded!.state.outputs.map(\.row), [Self.held(nil, nil).row])
        // A wallet that reads no unshielded rows: the draft alone.
        let none = try SentTransferTests.seeded(MemoryStorage(), feeCase: Self.allowance["feeCase"]!.string!)
        let nothing = await none.readNightRows(whole, now: Self.now, since: nil)
        XCTAssertNil(nothing)
    }

    /// `withNightRows`' order, its read and drafts stood in for: the read before the draft refuses before it; a refusal
    /// above what the NIGHT generated reads again with the rows the first read left, and drafts again only when they
    /// changed; any other refusal stands with no read.
    func testTheRowsAreReadBeforeTheDraftAndOnceMoreAfterARefusalAboveWhatTheyGenerated() async throws {
        let above = Self.refusal("later")
        let failed = ConnectorError(.internalError, "the creation time of this wallet's NIGHT the transaction registers could not be read: x")
        let rows = [Self.held(nil, nil).row]
        var catchUps: [Bool] = []
        func run(_ refusals: [Error], reads: [NightRowsRead?]) async -> (Result<Int, Error>, drafts: Int, since: [[UnshieldedRow]?]) {
            catchUps = []
            var answers = reads
            var refusals = refusals
            var drafts = 0
            var since: [[UnshieldedRow]?] = []
            do {
                let value = try await withNightRows({ () -> Int in
                    drafts += 1
                    if !refusals.isEmpty { throw refusals.removeFirst() }
                    return drafts
                }, read: { asked, catchUp in
                    since.append(asked)
                    catchUps.append(catchUp)
                    return answers.removeFirst()
                })
                return (.success(value), drafts, since)
            } catch {
                return (.failure(error), drafts, since)
            }
        }
        func read(_ changed: Bool, _ refusal: ConnectorError? = nil) -> NightRowsRead { NightRowsRead(changed: changed, refusal: refusal, rows: rows) }
        var (outcome, drafts, since) = await run([], reads: [read(false)])
        XCTAssertEqual(try outcome.get(), 1)
        XCTAssertEqual(since, [nil])
        (outcome, drafts, since) = await run([], reads: [read(false, failed)])
        XCTAssertEqual((try? outcome.get()), nil)
        XCTAssertEqual(drafts, 0, "a failed read refuses before the draft")
        (outcome, drafts, since) = await run([above], reads: [read(false), read(true)])
        XCTAssertEqual(try outcome.get(), 2)
        XCTAssertEqual(since, [nil, rows], "the catch-up compared with the rows the first read left")
        XCTAssertEqual(catchUps, [false, true])
        // Refused for a row without its flag: the rows compared with no catch-up, and drafted again when they changed.
        let unknown = ConnectorError(.invalidRequest, allowanceFlagUnknown)
        (outcome, drafts, since) = await run([unknown], reads: [read(false), read(true)])
        XCTAssertEqual(try outcome.get(), 2)
        XCTAssertEqual(since, [nil, rows])
        XCTAssertEqual(catchUps, [false, false])
        for (refusals, reads) in [([unknown], [read(false), read(false)]), ([unknown, unknown], [read(false), read(true)]), ([above, unknown], [read(false), read(true)])] {
            (outcome, drafts, since) = await run(refusals, reads: reads)
            guard case let .failure(e) = outcome else { return XCTFail("not refused") }
            XCTAssertEqual(e as? ConnectorError, unknown)
            XCTAssertEqual(drafts, refusals.count, "again once at most, and only when the rows changed")
            XCTAssertEqual(since.count, 2)
        }
        (outcome, drafts, since) = await run([above], reads: [read(false), read(false)])
        guard case let .failure(e) = outcome else { return XCTFail("not refused") }
        XCTAssertEqual(e as? ConnectorError, above)
        XCTAssertEqual(drafts, 1)
        (outcome, drafts, _) = await run([above], reads: [read(false), read(true, failed)])
        guard case let .failure(e) = outcome else { return XCTFail("not refused") }
        XCTAssertEqual(e as? ConnectorError, failed)
        XCTAssertEqual(drafts, 1)
        for other in [Self.refusal("foreign"), ConnectorError(.internalError, allowanceFlagUnknown), ConnectorError(.internalError, above.reason)] {
            (outcome, drafts, since) = await run([other], reads: [read(false), read(true)])
            XCTAssertEqual(since.count, 1, other.reason)
            XCTAssertEqual(drafts, 1, other.reason)
        }
        (outcome, drafts, since) = await run([above], reads: [nil])
        guard case let .failure(e) = outcome else { return XCTFail("not refused") }
        XCTAssertEqual(e as? ConnectorError, above, "a wallet that reads no unshielded rows: the draft alone")
    }

    private struct Refused: Error {}

    /// The connector's order (Decision 8): before any sync, then with the syncs, and, when the syncs leave something not
    /// synced, before any sync once more; the `NotSynced` stands when that gives nothing either.
    func testADappFeeIsPricedBeforeAnySyncAgainWhenTheSyncsLeaveSomethingNotSynced() async throws {
        let notSynced = NotSynced(missing: [Unsynced(module: .dust, why: "Dust chain 0: x")], syncs: 3, failed: "y")
        func run(before: [Int?], synced: Result<Int, Error>) async -> (Result<Int, Error>, calls: [String]) {
            var calls: [String] = []
            var answers = before
            do {
                let value = try await draftDappFeeSyncing(PathSyncs(), beforeSync: { () -> Int? in
                    calls.append("before")
                    return answers.removeFirst()
                }, synced: { after in
                    calls.append("synced")
                    return (after + 1, .success(try synced.get()))
                })
                return (.success(value), calls)
            } catch {
                return (.failure(error), calls)
            }
        }
        var (outcome, calls) = await run(before: [1], synced: .success(2))
        XCTAssertEqual(try outcome.get(), 1)
        XCTAssertEqual(calls, ["before"])
        (outcome, calls) = await run(before: [nil], synced: .success(2))
        XCTAssertEqual(try outcome.get(), 2)
        XCTAssertEqual(calls, ["before", "synced"])
        (outcome, calls) = await run(before: [nil, 3], synced: .failure(notSynced))
        XCTAssertEqual(try outcome.get(), 3, "priced again against the carried Dust")
        XCTAssertEqual(calls, ["before", "synced", "before"])
        (outcome, calls) = await run(before: [nil, nil], synced: .failure(notSynced))
        guard case let .failure(error) = outcome, let refused = error as? NotSynced else { return XCTFail("\(outcome)") }
        XCTAssertEqual(refused.message, notSynced.message)
        XCTAssertEqual(calls, ["before", "synced", "before"])
        // Any other failure of the syncs stands, with no second pricing.
        (outcome, calls) = await run(before: [nil, 3], synced: .failure(Refused()))
        XCTAssertNil(try? outcome.get())
        XCTAssertEqual(calls, ["before", "synced"])
    }

    /// The connector's whole draft (`draftConnectorDappFee`): a fee drafted again after the rows are read counts the
    /// syncs of the first draft against the one bound, whether that draft was refused after its syncs or its syncs
    /// left something not synced; a `NotSynced` that stands is said with counts only.
    func testTheSyncsOfADappFeesDraftsCountAgainstOneBound() async throws {
        let above = Self.refusal("later")
        let rows = [Self.held(nil, nil).row]
        let notSynced = NotSynced(missing: [Unsynced(module: .dust, why: "Dust chain 0: x")], syncs: 3, failed: "y")
        typealias Synced = (Int) throws -> (syncs: Int, value: Result<Int, Error>)
        func run(before: [() throws -> Int?], synced: [Synced]) async -> (Result<Int, Error>, afters: [Int]) {
            var befores = before
            var steps = synced
            var afters: [Int] = []
            do {
                let value = try await draftConnectorDappFee(beforeSync: { try befores.removeFirst()() }, synced: { after in
                    afters.append(after)
                    return try steps.removeFirst()(after)
                }, read: { since, _ in NightRowsRead(changed: since != nil, refusal: nil, rows: rows) })
                return (.success(value), afters)
            } catch {
                return (.failure(error), afters)
            }
        }
        // Refused above what the NIGHT generated after 2 syncs: the second draft's syncs start at 2.
        var (outcome, afters) = await run(before: [{ nil }, { nil }], synced: [{ _ in (2, .failure(above)) }, { after in (after + 1, .success(7)) }])
        XCTAssertEqual(try outcome.get(), 7)
        XCTAssertEqual(afters, [0, 2])
        // The syncs left something not synced, then the carried Dust's draft was refused above what the NIGHT generated:
        // the second draft's syncs start at the `NotSynced`'s count.
        (outcome, afters) = await run(before: [{ nil }, { throw above }, { nil }], synced: [{ _ in throw notSynced }, { after in (after, .success(8)) }])
        XCTAssertEqual(try outcome.get(), 8)
        XCTAssertEqual(afters, [0, 3])
        // That `NotSynced` standing: `InternalError`, counted.
        (outcome, _) = await run(before: [{ nil }, { nil }], synced: [{ _ in throw notSynced }])
        guard case let .failure(e) = outcome else { return XCTFail("not refused") }
        XCTAssertEqual(e as? ConnectorError, ConnectorError(.internalError, "this wallet's Dust could not be synced to pay the fee: \(notSynced.forPage)"))
        // Any other error: a `ConnectorError`.
        (outcome, _) = await run(before: [{ nil }], synced: [{ _ in (1, .failure(BalanceError.Refused(code: "InsufficientFunds", reason: "no Dust"))) }])
        guard case let .failure(f) = outcome else { return XCTFail("not refused") }
        XCTAssertEqual(f as? ConnectorError, ConnectorError(.insufficientFunds, "no Dust"))
    }

    // MARK: - the time to dismiss (Decision 13)

    func testATransactionTooSlowToDismissIsRefusedAtTheDraft() async throws {
        let (wallet, mock) = try Self.served([Self.held(Self.night["blockTime"]!.string!, false)])
        let tx = try Self.transaction("own")
        let slow = try Self.slowToDismiss()
        let words = #"^this transaction would take (\d+\.\d{3})ms to dismiss, more than the 5\.000ms the ledger allows for its size$"#
        func check(_ error: Error?, _ what: String, line: UInt = #line) {
            guard let e = error as? ConnectorError else { return XCTFail("\(what): \(String(describing: error))", line: line) }
            XCTAssertEqual(e.code, .invalidRequest, what, line: line)
            print("DISMISS \(what): \(e.code.rawValue): \(e.reason)")
            guard let found = e.reason.range(of: words, options: .regularExpression) else { return XCTFail("\(what): \(e.reason)", line: line) }
            let took = Double(e.reason[found].dropFirst("this transaction would take ".count).prefix { $0 != "m" }) ?? 0
            XCTAssertGreaterThan(took, 5, e.reason, line: line)
        }
        check(await Self.refused { try Self.carried(tx, wallet, under: slow) as Any }, "no chain offered")
        check(await Self.refused { try Self.draft(tx, wallet, under: slow) }, "the chains offered")
        var drafts = 0
        check(await Self.refused { try await Self.read(wallet, tx, drafts: &drafts, under: slow) }, "with the rows read")
        XCTAssertEqual(drafts, 1, "drafted once, with no catch-up")
        // The connector's whole draft: refused at the first draft, before any sync.
        var synced = 0
        check(await Self.refused {
            try await draftConnectorDappFee(beforeSync: { try Self.carried(tx, wallet, under: slow) }, synced: { after in
                synced += 1
                return (after, Result { try Self.draft(tx, wallet, under: slow) })
            }, read: { since, catchUp in await wallet.readNightRows(tx, now: Self.now, since: since, catchUp: catchUp, parameters: slow) })
        }, "the connector's draft")
        XCTAssertEqual(synced, 0, "no sync")
        XCTAssertEqual(mock.requests, [], "nothing read")
        // Under the chain's own limits it drafts.
        try XCTUnwrap(try Self.carried(tx, wallet)).clear()
    }
}
