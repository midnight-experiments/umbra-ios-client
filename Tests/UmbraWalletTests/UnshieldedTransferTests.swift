// Unshielded transfers (`Send/UnshieldedTransfer.swift`) and the marks and settling of the outputs they spend
// (`Send/SentTransfer.swift`), over the synthetic chain of `SentTransferTests` (`Fixtures/transfer-web-wallet.json`) with
// made-up NIGHT outputs in the wallet's unshielded rows: that chain has none, and neither the Rust library's draft nor
// its `checkWellFormed` reads a ledger state that would hold them.
//
// - What a draft takes: the rows given are the unspent, unmarked ones of the token, in the order held, with the height
//   they are synced to; the refusals before the library is asked, in the web wallet's order.
// - A draft of the Rust library: the outputs its review spends, the change, the limits; the bytes cleared.
// - `chooseOutputs`, the Send form's choice, is the library's for every amount tried, ties included.
// - Marks: kept over a new launch, the outputs not offered again, taken off after a refusal; two transfers in a row do
//   not spend one output.
// - Settling (the web wallet's `#settleSent`): an output seen spent unmarked and the record `spent`; a transfer past its
//   limit freeing its outputs and the record `expired`; the unshielded scope leaving the coins and the Dust chains, a
//   sync's leaving an unshielded transfer's outputs and record to the read that follows it.
// - The record: `kind` and `outputs` kept and read back, the web wallet's key order, a record of before read as shielded.
//
// `UnshieldedTransferLiveTests`, with the proving material's stand-in (`UMBRA_MATERIAL_STAND_IN`, as
// `scripts/test-material.sh` runs it): one output with change, drafted, proved by the Rust library's prover, and checked
// as the app checks it before the node (`checkWellFormed`); three outputs with change cost more to dismiss than the
// chain's parameters allow, and the draft refuses them before any proof (spec 00099, decision 3). Nothing is submitted
// anywhere.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

private let night = String(repeating: "0", count: 64)
private let otherToken = String(repeating: "7c", count: 32)

/// An error's own words: a wallet's message, or the library's reason.
private func words(_ error: Error) -> String {
    switch error {
    case let e as WalletError: return e.message
    case let PsError.Failed(reason): return reason
    default: return "\(error)"
    }
}

/// A made-up intent hash.
private func intent(_ name: String) -> String { Bytes.sha256Hex(Array("unshielded transfer test \(name)".utf8)) }

private func row(_ name: String, _ value: String, at height: Int, outputNo: Int = 0, type: String = night, spentAt: Int? = nil) -> UnshieldedRow {
    UnshieldedRow(intentHash: intent(name), outputNo: outputNo, tokenType: type, value: value, height: height, txIndex: 0,
                  blockTime: "2026-12-02T00:00:00Z", spentHeight: spentAt, spentTxIndex: spentAt.map { _ in 0 })
}

/// The rows: four NIGHT outputs that can be spent (two of one intent), one spent, one in a transfer already sent, one
/// of another token.
private let a = row("a", "5000000", at: 990)
private let b = row("b", "2000000", at: 991)
private let c = row("c", "1500000", at: 992)
private let d = row("c", "500000", at: 992, outputNo: 1)
private let spentRow = row("e", "9000000", at: 980, spentAt: 995)
private let markedRow = row("f", "7000000", at: 985)
private let otherRow = row("g", "42", at: 994, type: otherToken)

final class UnshieldedTransferTests: XCTestCase {
    private static let now = UInt64(SentTransferTests.fixture["now"]!.int!)
    private static let parameters = SentTransferTests.fixture["sync"]!["parameters"]!
    /// Another wallet's unshielded address on the chain's network: the public test phrase's (`abandon … about`).
    private static let recipient: String = {
        let phrase = Array(repeating: "abandon", count: 11).joined(separator: " ") + " about"
        return try! keysFromSecret(phrase).addresses(network: SentTransferTests.fixture["network"]!.string!).unshielded!
    }()

    /// The synthetic chain's wallet, reading its unshielded tokens, with the made-up rows read up to height 1000. With
    /// `feeCase`, its Dust is that fee case's of the fixture.
    private static func seeded(_ storage: Storage, rows: [UnshieldedRow]? = nil, feeCase: String? = nil) throws -> Wallet {
        let wallet = try SentTransferTests.seeded(storage, unshielded: true, feeCase: feeCase)
        let half = try XCTUnwrap(wallet.unshielded)
        half.state.outputs = (rows ?? [a, b, c, d, spentRow, markedRow, otherRow]).map { UnshieldedOutput(row: $0) }
        if rows == nil, let i = half.state.outputs.firstIndex(where: { $0.row == markedRow }) {
            half.state.outputs[i].sentIn = String(repeating: "f", count: 64)
        }
        half.state.height = 1000
        half.state.hash = String(repeating: "0", count: 64)
        try wallet.saveHalves()
        return wallet
    }

    private static func request(_ amount: String, type: String = night) -> TransferRequest {
        TransferRequest(tokenType: Data(try! Bytes.fromHex(type, length: 32)), amount: amount, to: recipient)
    }

    private static func inputs(_ wallet: Wallet, _ amount: String, type: String = night) throws -> UnshieldedTransferInputs {
        try unshieldedTransferInputs(keys: wallet.keys, unshielded: wallet.unshielded, dust: wallet.dust, network: wallet.network,
                                     parameters: parameters, request: request(amount, type: type), now: now)
    }

    private static func draft(_ wallet: Wallet, _ amount: String, type: String = night) throws -> DraftedUnshieldedTransfer {
        try draftUnshieldedTransfer(keys: wallet.keys, inputs: try inputs(wallet, amount, type: type))
    }

    private func refusal(_ body: () throws -> Any, file: StaticString = #filePath, line: UInt = #line) -> String {
        do {
            _ = try body()
            XCTFail("no refusal", file: file, line: line)
            return ""
        } catch {
            return words(error)
        }
    }

    private static func record(_ hash: String, outputs: [String], goodUntil: String = "2026-12-02T00:31:20.000Z") -> SentTransfer {
        SentTransfer(hash: hash, at: "2026-12-02T00:01:21.000Z", kind: "unshielded", type: night, amount: "1000000", to: recipient,
                     fee: "1603812893287250", feeChains: [1], goodUntil: goodUntil, status: .submitted, positions: [], outputs: outputs, change: "500000")
    }

    // MARK: - what a draft takes

    /// The rows given to the library: the NIGHT rows unspent and not marked, in the order held, and the height they are
    /// synced to; each as the library takes it.
    func testTheRowsGivenAreTheUnspentUnmarkedOnesInTheOrderHeld() throws {
        let wallet = try Self.seeded(MemoryStorage())
        let inputs = try Self.inputs(wallet, "1000000")
        XCTAssertEqual(inputs.outputs.map(\.key), [a, b, c, d].map(\.key))
        XCTAssertEqual(inputs.unshielded.height, 1000)
        XCTAssertEqual(inputs.unshielded.outputs.map { Bytes.hex($0.intentHash) }, [a, b, c, d].map(\.intentHash))
        XCTAssertEqual(inputs.unshielded.outputs.map(\.outputNo), [0, 0, 0, 1])
        XCTAssertEqual(inputs.unshielded.outputs.map(\.value), ["5000000", "2000000", "1500000", "500000"])
        XCTAssertEqual(inputs.unshielded.outputs.map(\.height), [990, 991, 992, 992])
        XCTAssertTrue(inputs.unshielded.outputs.allSatisfy { Bytes.hex($0.tokenType) == night })
        XCTAssertEqual(inputs.feeChains.map(\.chain.index), [1])
        XCTAssertEqual(inputs.dust.map(\.generationIndex), [1])
        XCTAssertEqual(inputs.network, "local-test")
        // The chain the node is checked against: the Dust state's.
        XCTAssertEqual(inputs.genesis, try XCTUnwrap(wallet.dust?.state.manifest?.genesis))
        // The other token's one row, for a transfer of it.
        let other = try unshieldedTransferInputs(keys: wallet.keys, unshielded: wallet.unshielded, dust: wallet.dust, network: wallet.network,
                                                 parameters: Self.parameters, request: Self.request("42", type: otherToken), now: Self.now)
        XCTAssertEqual(other.outputs.map(\.key), [otherRow.key])
    }

    /// The refusals before the library is asked, in the web wallet's order.
    func testTheRefusalsBeforeTheDraft() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        let half = try XCTUnwrap(wallet.unshielded)
        func asked(keys: WalletKeys? = nil, half: UnshieldedWallet?, dust: DustWallet?, parameters: JSONValue? = Self.parameters) -> String {
            refusal {
                try unshieldedTransferInputs(keys: keys ?? wallet.keys, unshielded: half, dust: dust, network: wallet.network, parameters: parameters,
                                             request: Self.request("1000000"), now: Self.now)
            }
        }
        XCTAssertEqual(asked(half: half, dust: wallet.dust, parameters: nil), "the server gave no ledger parameters: the fee cannot be priced")
        XCTAssertEqual(asked(half: half, dust: nil), "the wallet has no Dust key: it cannot pay a fee")
        XCTAssertEqual(asked(half: nil, dust: wallet.dust),
                       "this wallet does not read its unshielded tokens: their reading must be turned on before one is sent")
        let zswapKeys = try keysFromSecret(String(repeating: "01", count: 32))
        XCTAssertNil(try zswapKeys.addresses(network: wallet.network).unshielded)
        XCTAssertEqual(asked(keys: zswapKeys, half: nil, dust: wallet.dust), "the wallet has no unshielded key: it was opened from a Zswap seed")
        half.served = false
        XCTAssertEqual(asked(half: half, dust: wallet.dust),
                       "the server does not serve unshielded tokens (mod-unshielded): the wallet cannot tell which outputs are unspent")
        half.served = true
        half.problem = "unshielded/changes: a failure of the test"
        XCTAssertEqual(asked(half: half, dust: wallet.dust), "the unshielded outputs could not be read: unshielded/changes: a failure of the test")
        half.problem = nil
        half.state.height = nil
        XCTAssertEqual(asked(half: half, dust: wallet.dust), "the wallet's unshielded outputs are not synced yet")
        half.state.height = 1000
        // The library's own: an amount not positive, more than the outputs hold.
        XCTAssertTrue(refusal { try Self.draft(wallet, "0") }.contains("the amount must be positive"))
        XCTAssertTrue(refusal { try Self.draft(wallet, "9000001") }.contains("the outputs that can be spent now hold 9000000, less than 9000001"))
        // An output number of the routes that the ledger's 32 bits do not hold.
        let i = try XCTUnwrap(half.state.outputs.firstIndex { $0.row.key == d.key })
        half.state.outputs[i].row.outputNo = Int(UInt32.max) + 1
        XCTAssertEqual(asked(half: half, dust: wallet.dust),
                       "the server gave the output \(half.state.outputs[i].row.key) a number the ledger does not hold")
        half.state.outputs[i].row.outputNo = 1
        // A Dust chain that pays a transfer already sent cannot pay this one.
        try wallet.markSent("aa", positions: [], chains: [1])
        XCTAssertEqual(asked(half: half, dust: wallet.dust),
                       "no Dust coin of this wallet can pay a fee now: it holds none, or each pays a transfer already sent")
    }

    // MARK: - the draft

    /// The fee from every Dust chain that can pay (spec 00105, F1): the library is given the pool, in ascending index,
    /// and takes the smaller chain whole, then the larger; given the larger alone, it would pay it all.
    func testTheFeeIsPaidByTheChainsTheLibraryChooses() throws {
        let wallet = try Self.seeded(MemoryStorage(), feeCase: "coins worth less than the fee taken first, completed by the next")
        let inputs = try Self.inputs(wallet, "1000000")
        XCTAssertEqual(inputs.feeChains.map(\.chain.index), [0, 1])
        XCTAssertEqual(inputs.dust.map(\.generationIndex), [0, 1])
        let drafted = try draftUnshieldedTransfer(keys: wallet.keys, inputs: inputs)
        drafted.clear()
        let r = drafted.review
        XCTAssertEqual(r.feeChains.map(\.chain), [0, 1])
        XCTAssertEqual(r.feeChains.first?.pays, inputs.feeChains[0].value, "the smaller chain pays its whole value")
        XCTAssertEqual(r.feeChains.reduce(Decimal(0)) { $0 + Decimal(string: $1.pays)! }, Decimal(string: r.fee)!)
    }

    /// The library's draft: the output its review spends, the change, the height, the limits; the bytes held until
    /// cleared.
    func testADraftSpendsWhatItsReviewSays() throws {
        let wallet = try Self.seeded(MemoryStorage())
        let drafted = try Self.draft(wallet, "1000000")
        defer { drafted.clear() }
        let r = drafted.review
        XCTAssertEqual(drafted.outputKeys, [c.key], "the smallest output that holds the amount")
        XCTAssertEqual(r.outputs.map(\.value), ["1500000"])
        XCTAssertEqual(r.change, "500000")
        XCTAssertEqual(r.amount, "1000000")
        XCTAssertEqual(r.to, Self.recipient)
        XCTAssertEqual(Bytes.hex(r.tokenType), night)
        XCTAssertEqual(r.syncedHeight, 1000)
        XCTAssertEqual(r.feeChains.map(\.chain), [1])
        XCTAssertEqual(r.feeChains.map(\.pays), [r.fee])
        XCTAssertGreaterThan(compareDecimal(r.fee, "0"), 0)
        XCTAssertEqual(r.ttl, Self.now + 30 * 60)
        XCTAssertEqual(r.goodUntil, min(drafted.inputs.dustGoodUntil, r.ttl))
        XCTAssertTrue(drafted.held)
        XCTAssertGreaterThan(drafted.size, 0)
        XCTAssertEqual(try drafted.withTransaction { $0.count }, drafted.size)
        drafted.clear()
        XCTAssertFalse(drafted.held)
        XCTAssertThrowsError(try drafted.withTransaction { _ in () })
        // The amount held exactly: no change.
        let exact = try Self.draft(wallet, "2000000")
        defer { exact.clear() }
        XCTAssertEqual(exact.outputKeys, [b.key])
        XCTAssertNil(exact.review.change)
        // Another unshielded token: its own row, its own type, change in its base units.
        let other = try Self.draft(wallet, "40", type: otherToken)
        defer { other.clear() }
        XCTAssertEqual(other.outputKeys, [otherRow.key])
        XCTAssertEqual(Bytes.hex(other.review.tokenType), otherToken)
        XCTAssertEqual(other.review.change, "2")
    }

    /// The Send form's choice (`chooseOutputs`) is the library's, for every amount tried: the smallest output that holds
    /// it, else the largest first; outputs of one value by height, then number, then as held.
    func testChooseOutputsIsTheLibrarysChoice() throws {
        let wallet = try Self.seeded(MemoryStorage())
        let rows = try Self.inputs(wallet, "1").outputs
        let amounts = ["1", "500000", "500001", "1000000", "2000000", "2000001", "5000000", "5000001", "7000001", "8200000", "9000000"]
        for amount in amounts { try Self.assertTheLibraryChooses(rows, wallet, amount) }
        XCTAssertEqual(try chooseOutputs(rows, amount: "8200000").map(\.key), [a, b, c].map(\.key))
        XCTAssertThrowsError(try chooseOutputs(rows, amount: "9000001")) { error in
            XCTAssertEqual(words(error), "the outputs that can be spent now hold 9000000, less than 9000001")
        }
        XCTAssertThrowsError(try chooseOutputs(rows, amount: "0"))
        // Ties: three outputs of one value, held out of order.
        let tied = [row("t1", "1000000", at: 5, outputNo: 1), row("t2", "1000000", at: 5, outputNo: 0), row("t3", "1000000", at: 4, outputNo: 3),
                    row("t4", "1000000", at: 5, outputNo: 0)]
        let tiedWallet = try Self.seeded(MemoryStorage(), rows: tied)
        for amount in ["1000000", "2500000", "4000000"] { try Self.assertTheLibraryChooses(tied, tiedWallet, amount) }
        XCTAssertEqual(try chooseOutputs(tied, amount: "1000000").map(\.key), [tied[2].key])
    }

    /// The outputs `chooseOutputs` picks for `amount` are those the library's draft spends. A transfer of more than two
    /// outputs costs more to dismiss than the ledger allows: the draft refuses it before any proof (spec 00099,
    /// decision 3), naming as many outputs as were chosen.
    private static func assertTheLibraryChooses(_ rows: [UnshieldedRow], _ wallet: Wallet, _ amount: String,
                                                file: StaticString = #filePath, line: UInt = #line) throws {
        let chosen = try chooseOutputs(rows, amount: amount)
        do {
            let drafted = try draft(wallet, amount)
            defer { drafted.clear() }
            XCTAssertEqual(chosen.map(\.key), drafted.outputKeys, amount, file: file, line: line)
        } catch {
            XCTAssertGreaterThan(chosen.count, 2, "\(amount): \(words(error))", file: file, line: line)
            XCTAssertTrue(words(error).hasPrefix("spending \(chosen.count) outputs, this transfer would take "), words(error), file: file, line: line)
        }
    }

    // MARK: - marks

    /// The marks a transfer puts on its outputs and chain are kept over a new launch, keep the outputs from the next
    /// transfer, and come off after a refusal.
    func testMarksKeepTheOutputsFromTheNextTransferUntilTakenOff() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        try wallet.markSent("aa", positions: [], outputs: [c.key], chains: [1])
        let again = try Self.reopened(storage, like: wallet)
        let half = try XCTUnwrap(again.unshielded)
        XCTAssertEqual(half.state.outputs.first { $0.row.key == c.key }?.sentIn, "aa")
        XCTAssertEqual(half.spendable(type: night).map(\.row.key), [a, b, d].map(\.key))
        XCTAssertEqual(try again.view().unshielded?.outputs.first { $0.intentHash == c.intentHash && $0.outputNo == 0 }?.sentIn, "aa")
        XCTAssertEqual(again.dust?.state.chains.first?.sentIn, "aa")
        XCTAssertEqual(again.shielded.state.coins.filter { $0.sentIn != nil }.count, 0, "an unshielded transfer marks no coin")
        // A refusal: the marks off.
        try again.markSent(nil, positions: [], outputs: [c.key], chains: [1])
        let third = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(third.unshielded?.spendable(type: night).map(\.row.key), [a, b, c, d].map(\.key))
        XCTAssertNil(third.dust?.state.chains.first?.sentIn)
        XCTAssertEqual(third.unshielded?.state.outputs.first { $0.row == markedRow }?.sentIn, String(repeating: "f", count: 64),
                       "another transfer's mark is left")
    }

    /// Two transfers in a row: the second does not spend the output the first spends. (The Dust chain is left unmarked
    /// here, so that the second can pay its fee: the wallet's one chain pays the first.)
    func testTwoTransfersDoNotSpendOneOutput() throws {
        let wallet = try Self.seeded(MemoryStorage())
        let first = try Self.draft(wallet, "1000000")
        defer { first.clear() }
        XCTAssertEqual(first.outputKeys, [c.key])
        try wallet.markSent("aa", positions: [], outputs: first.outputKeys, chains: [])
        let second = try Self.draft(wallet, "1000000")
        defer { second.clear() }
        XCTAssertEqual(second.outputKeys, [b.key])
        XCTAssertTrue(Set(first.outputKeys).isDisjoint(with: second.outputKeys))
        try wallet.markSent("bb", positions: [], outputs: second.outputKeys, chains: [])
        XCTAssertTrue(refusal { try Self.draft(wallet, "5500001") }.contains("the outputs that can be spent now hold 5500000, less than 5500001"))
    }

    // MARK: - settling

    /// An output seen spent is unmarked and the record says `spent`; the chain stays marked until a sync's settling or
    /// the limit; before either, nothing changes.
    func testAnOutputSeenSpentIsSettled() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        try wallet.record(Self.record("aa", outputs: [c.key]))
        try wallet.markSent("aa", positions: [], outputs: [c.key], chains: [1])
        let before = try millisecondsOf(iso: "2026-12-02T00:05:00Z")
        XCTAssertFalse(try wallet.settleSent(now: before, scope: .unshielded))
        XCTAssertFalse(try wallet.settleSent(now: before))
        let half = try XCTUnwrap(wallet.unshielded)
        let i = try XCTUnwrap(half.state.outputs.firstIndex { $0.row.key == c.key })
        // A read of the unshielded routes sees it spent.
        half.state.outputs[i].row.spentHeight = 1001
        half.state.outputs[i].row.spentTxIndex = 0
        XCTAssertTrue(try wallet.settleSent(now: before, scope: .unshielded))
        XCTAssertNil(half.state.outputs[i].sentIn)
        XCTAssertEqual(wallet.transfers[0].settled, "spent")
        XCTAssertEqual(wallet.dust?.state.chains.first?.sentIn, "aa", "the unshielded scope leaves the chain")
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(again.transfers[0].settled, "spent")
        XCTAssertNil(again.unshielded?.state.outputs.first { $0.row.key == c.key }?.sentIn)
        // Past its limit, a sync's settling frees the chain; the record keeps what was found first.
        XCTAssertTrue(try again.settleSent(now: try millisecondsOf(iso: "2026-12-02T00:31:21Z")))
        XCTAssertNil(again.dust?.state.chains.first?.sentIn)
        XCTAssertEqual(again.transfers[0].settled, "spent")
    }

    /// A sync settles before it reads the unshielded routes: past an unshielded transfer's limit it frees the transfer's
    /// chain and leaves its outputs and its record, which the rows it holds, older than the limit, cannot settle. The
    /// read that follows sees the outputs spent, and the record says `spent`.
    func testASyncLeavesAnUnshieldedTransferToTheRead() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        try wallet.record(Self.record("aa", outputs: [c.key]))
        try wallet.markSent("aa", positions: [], outputs: [c.key], chains: [1])
        let after = try millisecondsOf(iso: "2026-12-02T00:31:21Z")
        XCTAssertTrue(try wallet.settleSent(now: after))
        XCTAssertNil(wallet.dust?.state.chains.first?.sentIn, "the chain is the sync's")
        let half = try XCTUnwrap(wallet.unshielded)
        let i = try XCTUnwrap(half.state.outputs.firstIndex { $0.row.key == c.key })
        XCTAssertEqual(half.state.outputs[i].sentIn, "aa")
        XCTAssertNil(wallet.transfers[0].settled)
        XCTAssertFalse(try wallet.settleSent(now: after), "a second sync changes nothing")
        // The read: the transfer landed before its limit.
        half.state.outputs[i].row.spentHeight = 1001
        half.state.outputs[i].row.spentTxIndex = 0
        XCTAssertTrue(try wallet.settleSent(now: after, scope: .unshielded))
        XCTAssertNil(half.state.outputs[i].sentIn)
        XCTAssertEqual(wallet.transfers[0].settled, "spent")
        XCTAssertEqual(try Self.reopened(storage, like: wallet).transfers.map(\.settled), ["spent"])
    }

    /// A transfer that never reached a block: past its limit, its outputs are free again, unspent, and the record says
    /// `expired`; the unshielded scope leaves the chain and a shielded transfer's coins to a sync's settling.
    func testAnUnshieldedTransferThatNeverArrivedFreesItsOutputs() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        try wallet.record(Self.record("aa", outputs: [c.key]))
        try wallet.markSent("aa", positions: [], outputs: [c.key], chains: [1])
        var shielded = SentTransfer(hash: "bb", at: "2026-12-02T00:01:22.000Z", type: night, amount: "1", to: "x", fee: "1", feeChains: nil,
                                    goodUntil: "2026-12-02T00:31:20.000Z", status: .submitted, positions: [3], change: nil)
        try wallet.record(shielded)
        try wallet.markSent("bb", positions: [3], chains: [])
        XCTAssertFalse(try wallet.settleSent(now: try millisecondsOf(iso: "2026-12-02T00:31:20Z"), scope: .unshielded), "not past its limit yet")
        let after = try millisecondsOf(iso: "2026-12-02T00:31:21Z")
        XCTAssertTrue(try wallet.settleSent(now: after, scope: .unshielded))
        XCTAssertEqual(wallet.unshielded?.spendable(type: night).map(\.row.key), [a, b, c, d].map(\.key))
        XCTAssertEqual(wallet.transfers[0].settled, "expired")
        XCTAssertEqual(wallet.dust?.state.chains.first?.sentIn, "aa")
        XCTAssertEqual(wallet.shielded.state.coins.first { $0.position == 3 }?.sentIn, "bb")
        XCTAssertNil(wallet.transfers[1].settled)
        // A sync's settling: the chain and the coin.
        XCTAssertTrue(try wallet.settleSent(now: after))
        XCTAssertNil(wallet.dust?.state.chains.first?.sentIn)
        XCTAssertNil(wallet.shielded.state.coins.first { $0.position == 3 }?.sentIn)
        shielded.settled = "expired"
        XCTAssertEqual(wallet.transfers[1], shielded)
        XCTAssertEqual(try Self.reopened(storage, like: wallet).transfers.map(\.settled), ["expired", "expired"])
    }

    // MARK: - the record

    /// An unshielded transfer's record is kept and read back with its kind and outputs, written in the web wallet's key
    /// order; a record kept before unshielded transfers existed reads as shielded.
    func testTheRecordOfAnUnshieldedTransfer() throws {
        let storage = MemoryStorage()
        let wallet = try Self.seeded(storage)
        let r = Self.record("aa", outputs: [c.key])
        try wallet.record(r)
        let again = try Self.reopened(storage, like: wallet)
        XCTAssertEqual(again.transfers, [r])
        XCTAssertTrue(again.transfers[0].isUnshielded)
        guard case let .object(fields) = r.json else { return XCTFail("not an object") }
        XCTAssertEqual(fields.map(\.0), ["hash", "at", "kind", "type", "amount", "to", "fee", "feeChains", "goodUntil", "status", "positions", "outputs",
                                         "change"])
        XCTAssertEqual(r.json["kind"]?.string, "unshielded")
        XCTAssertEqual(r.json["outputs"]?.array, [.string(c.key)])
        XCTAssertEqual(try again.view().json["send"]?["sent"]?.array?.first?["kind"]?.string, "unshielded")
        let shielded = SentTransfer(hash: "bb", at: "2026-12-02T00:01:22.000Z", type: night, amount: "1", to: "x", fee: "1", feeChains: [1],
                                    goodUntil: "2026-12-02T03:00:20.000Z", status: .submitted, positions: [3], change: nil)
        guard case let .object(plain) = shielded.json else { return XCTFail("not an object") }
        XCTAssertEqual(plain.map(\.0), ["hash", "at", "type", "amount", "to", "fee", "feeChains", "goodUntil", "status", "positions", "change"])
        let before = #"{"hash":"cc","at":"2026-12-02T00:01:23.000Z","type":"\#(night)","amount":"1","to":"x","fee":"1","feeChain":1,"# +
            #""goodUntil":"2026-12-02T03:00:20.000Z","status":"submitted","positions":[3],"change":null}"#
        let old = try JSONDecoder().decode(SentTransfer.self, from: Data(before.utf8))
        XCTAssertNil(old.kind)
        XCTAssertNil(old.outputs)
        XCTAssertFalse(old.isUnshielded)
        XCTAssertEqual(old.feeChains, [1])
    }

    private static func reopened(_ storage: Storage, like wallet: Wallet) throws -> Wallet {
        try SentTransferTests.reopened(storage, like: wallet)
    }
}

final class UnshieldedTransferLiveTests: XCTestCase {
    /// One output with change: drafted, proved by the Rust library's prover, and checked as the app checks it before the
    /// node. Three outputs with change: refused by the draft for the ledger's limit on the time to dismiss them, with
    /// what one transfer can send, and no proof is made (decision 3).
    func testProvedTransfersAreCheckedBeforeTheNode() async throws {
        let standIn = try materialStandIn()
        let folder = try temporaryFolder("material-unshielded")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try MaterialStore(folder: folder)
        try await store.download(from: "\(standIn)/good/")
        let material = try store.material()
        let wallet = try SentTransferTests.seeded(MemoryStorage(), unshielded: true)
        let half = try XCTUnwrap(wallet.unshielded)
        half.state.outputs = [a, b, c, d].map { UnshieldedOutput(row: $0) }
        half.state.height = 1000
        let now = UInt64(SentTransferTests.fixture["now"]!.int!)
        let parameters = SentTransferTests.fixture["sync"]!["parameters"]!
        let recipient = try keysFromSecret(Array(repeating: "abandon", count: 11).joined(separator: " ") + " about")
            .addresses(network: wallet.network).unshielded!
        for (amount, spends, passes) in [("1000000", 1, true), ("8200000", 3, false)] {
            let request = TransferRequest(tokenType: Data(count: 32), amount: amount, to: recipient)
            let inputs = try unshieldedTransferInputs(keys: wallet.keys, unshielded: half, dust: wallet.dust, network: wallet.network,
                                                      parameters: parameters, request: request, now: now)
            if !passes {
                XCTAssertThrowsError(try draftUnshieldedTransfer(keys: wallet.keys, inputs: inputs)) { error in
                    // The two largest outputs, 5 and 2 NIGHT, with change are within the limit.
                    XCTAssertEqual(words(error), "spending 3 outputs, this transfer would take 16.023ms to dismiss, more than the 15.000ms the "
                        + "ledger allows for its size: one transfer can send any amount up to 7 NIGHT")
                }
                print("UNSHIELDED \(spends) in, 2 out: refused by the draft, nothing proved")
                continue
            }
            let drafted = try draftUnshieldedTransfer(keys: wallet.keys, inputs: inputs)
            XCTAssertEqual(drafted.review.outputs.count, spends)
            XCTAssertNotNil(drafted.review.change)
            let started = Date()
            let proved = try drafted.withTransaction { try prove(unproven: $0, material: material, threads: 4) }
            drafted.clear()
            let ledgerParameters = Data(drafted.inputs.ledgerParameters)
            var verdict = "well formed"
            do {
                try checkWellFormed(proved: proved, networkId: wallet.network, ledgerParameters: ledgerParameters, now: now)
            } catch {
                verdict = words(error)
            }
            print("UNSHIELDED \(spends) in, 2 out: \(proved.count) bytes proved in \(String(format: "%.2f", Date().timeIntervalSince(started))) s; \(verdict)")
            if passes {
                XCTAssertEqual(verdict, "well formed")
            } else {
                // The ledger's dismissal limit, not any other reason a transaction is not well formed.
                XCTAssertTrue(verdict.contains("the transaction is not well formed: exceeded the maximum time to dismiss"), verdict)
            }
        }
    }
}
