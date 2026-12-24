// The wallet's unshielded part: the requests to `mod-unshielded` (`Net/UnshieldedClient.swift`), the rows a wallet
// holds of its address (`Sync/Unshielded.swift`), and their place in a sync, an update, the view and the following of
// new heights (`Wallet.swift`, `Follow.swift`). Ported from the web wallet's `test/unshielded.test.ts` (all but the
// building of a transfer) and from the unshielded case of its `test/follow.test.ts`, against the stand-ins of
// `StandInUnshielded.swift`.
//
// The names the server gives (the two routes, the topic, the NIGHT token type, the addresses) are written out here and
// not taken from the wallet's own constants. Where the Swift port differs from the web wallet, the cases assert the
// port: the read is off unless a wallet is opened to it, an address is Bech32m text, a value is decimal text, the state
// is a member of the wallet's record, a sync reads the rows after its two halves, and the follower's reads are asked of
// its owner and run by it (`tick`, `work`).
//
// The wallets are BIP-39's own test phrases (public); the storage is in memory. Needs no server.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// The NIGHT token type, and another.
private let night = "0000000000000000000000000000000000000000000000000000000000000000"
private let otherToken = "7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c"

/// The unshielded address of `followPhrase` on Preprod, on Preview and on Mainnet, and that of the 12-word test phrase
/// (`abandon … about`) on Preprod.
private let followAddress = "mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"
private let followAddressPreview = "mn_addr_preview19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq8xczf2"
private let followAddressMainnet = "mn_addr19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpqunjqeq"
private let aboutPhrase = Array(repeating: "abandon", count: 11).joined(separator: " ") + " about"
private let aboutAddress = "mn_addr_preprod1dwv2rta0a2skyhrvukaw2q9r2sq6yc4jhj63rf7afxpkrrv6g35q49ekgd"

/// The subscription a wallet with no Dust half sends for its files.
private let shieldedSubscription = #"{"type":"subscribe","topics":["shielded.generations"]}"#

final class UnshieldedTests: XCTestCase {
    // MARK: - the rows alone

    /// A wallet's rows alone: the routes of a stand-in, read by the client, kept in a record of their own.
    private struct Alone {
        let mock: StandInUnshielded
        let storage: MemoryStorage
        let client: UnshieldedClient
        let wallet: UnshieldedWallet
    }

    private static let aloneKey = "w/wallet.plist"

    private func alone(_ height: Int) throws -> Alone {
        let mock = StandInUnshielded(address: followAddress, height: height)
        let storage = MemoryStorage()
        return Alone(mock: mock, storage: storage, client: UnshieldedClient(base: "http://stand-in", transport: mock),
                     wallet: UnshieldedWallet(address: followAddress, stateFile: try WalletStateFile(storage: storage, key: Self.aloneKey)))
    }

    /// What another session's wallet of `address` loads from the record.
    private func stored(_ storage: Storage, address: String = followAddress) throws -> UnshieldedWallet {
        let wallet = UnshieldedWallet(address: address, stateFile: try WalletStateFile(storage: storage, key: Self.aloneKey))
        wallet.load()
        return wallet
    }

    /// A wallet's balances as `type=value`, and a view's as `type=value/spendable`.
    private func sums(_ wallet: UnshieldedWallet) -> [String] { wallet.balances().map { "\($0.type)=\($0.value)" } }
    private func sums(_ view: UnshieldedView) -> [String] { view.balances.map { "\($0.type)=\($0.value)/\($0.spendable)" } }

    /// The error `body` throws; nil, and a failure, when it throws none.
    private func failure<T>(_ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async -> Error? {
        do {
            _ = try await body()
            XCTFail("no error was thrown", file: file, line: line)
            return nil
        } catch {
            return error
        }
    }

    /// A frame as the follower reads it; nil for one it cannot read.
    private func frameOf(_ raw: String, _ wallet: Wallet) -> FrameRead? {
        if case let .frame(frame) = Follow.read(raw, wallet: wallet) { return frame }
        return nil
    }

    /// A wallet to read frames with: the follower's reader takes one, and reads the same for any.
    private func anyWallet() throws -> Wallet {
        try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
    }

    func testEveryPageOfOutputsAsOfTheFirstPagesHeightThenTheChangesSinceThatHeight() async throws {
        let t = try alone(20)
        let (mock, wallet) = (t.mock, t.wallet)
        let a = mock.create(3, 0, "1000000")
        let b = mock.create(5, 1, "400000")
        mock.create(9, 0, "250", otherToken)
        let d = mock.create(12, 2, "70")
        mock.create(15, 0, "9")
        mock.spend(b, 14, 1)
        // The chain moves after the first page is answered: block 21 spends an output of the second page and creates one.
        mock.afterAnswer = { [unowned mock] answers in
            guard answers == 1 else { return }
            mock.height = 21
            mock.spend(d, 21, 0)
            mock.create(21, 0, "5")
        }
        let read = try await readUnshielded(t.client, wallet)
        XCTAssertEqual(mock.requests, ["outputs 200", "outputs cursor 200", "outputs cursor 200", "changes since=20 200"])
        XCTAssertTrue(mock.wire.allSatisfy { $0.hasSuffix("&limit=1000") }, "every page is asked for at the longest the server gives: \(mock.wire)")
        // Five rows as of 20, and block 21's two: the output it spent, the one it created.
        XCTAssertEqual(read, UnshieldedRead(kind: "outputs", pages: 4, rows: 7, changed: 7, height: 21))
        XCTAssertEqual(wallet.state.height, 21)
        XCTAssertEqual(wallet.state.hash, mock.hash(21))
        XCTAssertEqual(wallet.state.address, followAddress)
        // In creation order, each by its intent hash and output number; a spent row keeps its spent height.
        XCTAssertEqual(wallet.state.outputs.map(\.row.key), mock.rows.map(\.key))
        XCTAssertEqual(wallet.state.outputs.map(\.row.spentHeight), [nil, 14, nil, 21, nil, nil])
        XCTAssertEqual(wallet.state.outputs[1], UnshieldedOutput(row: UnshieldedRow(
            intentHash: b.intentHash, outputNo: b.outputNo, tokenType: night, value: "400000", height: 5, txIndex: 1,
            blockTime: "2026-12-01T00:00:30.000Z", spentHeight: 14, spentTxIndex: 1, registeredForDustGeneration: false)))
        XCTAssertEqual(wallet.state.outputs[1].row.key, "\(b.intentHash)/\(b.outputNo)")
        // The balance of a token type: the sum of its rows with no spent height.
        XCTAssertEqual(sums(wallet), ["\(night)=1000014", "\(otherToken)=250"])
        XCTAssertEqual(wallet.spendable(type: night).map(\.row.key), [a.key, mock.rows[4].key, mock.rows[5].key])
        XCTAssertEqual(wallet.lastRead?.read, read)
        // Kept in the wallet's record: another session's wallet of the address loads them.
        let again = try stored(t.storage)
        XCTAssertEqual(again.state, wallet.state)
        XCTAssertEqual(try WalletStateFile(storage: t.storage, key: Self.aloneKey).record.unshielded, wallet.state)
        // Another address's wallet over the same record holds nothing of them.
        let stranger = try stored(t.storage, address: aboutAddress)
        XCTAssertEqual(stranger.state.outputs, [])
        XCTAssertNil(stranger.state.height)
        XCTAssertEqual(stranger.state.address, aboutAddress)
    }

    func testChangesSinceTheSyncedHeightReplaceTheWalletsCopyOfTheSameOutput() async throws {
        let t = try alone(20)
        let (mock, wallet) = (t.mock, t.wallet)
        let a = mock.create(3, 0, "100")
        let b = mock.create(5, 1, "40")
        _ = try await readUnshielded(t.client, wallet)
        let first = mock.requests.count
        // Three changes above 20, two pages of them: an output spent, two created.
        mock.height = 23
        mock.spend(a, 22, 4)
        mock.create(22, 4, "60")
        mock.create(23, 0, "7")
        let read = try await readUnshielded(t.client, wallet)
        XCTAssertEqual(Array(mock.requests[first...]), ["changes since=20 200", "changes since=20 cursor 200"])
        XCTAssertTrue(mock.wire.allSatisfy { $0.hasSuffix("&limit=1000") }, "every page is asked for at the longest the server gives: \(mock.wire)")
        XCTAssertEqual(read, UnshieldedRead(kind: "changes", pages: 2, rows: 3, changed: 3, height: 23))
        XCTAssertEqual(wallet.state.outputs.count, 4)
        XCTAssertEqual(wallet.state.outputs[0].row.intentHash, a.intentHash)
        XCTAssertEqual(wallet.state.outputs[0].row.spentHeight, 22)
        XCTAssertEqual(wallet.state.outputs[0].row.spentTxIndex, 4)
        XCTAssertEqual(sums(wallet), ["\(night)=107"])
        // Nothing changed since: one request, no row, the height the server is at.
        mock.height = 30
        let quiet = try await readUnshielded(t.client, wallet)
        XCTAssertEqual(mock.requests.last, "changes since=23 200")
        XCTAssertEqual(quiet, UnshieldedRead(kind: "changes", pages: 1, rows: 0, changed: 0, height: 30))
        XCTAssertEqual(wallet.state.height, 30)
        XCTAssertEqual(wallet.state.hash, mock.hash(30))
        XCTAssertEqual(wallet.state.outputs.map(\.row.key), [a.key, b.key, mock.rows[2].key, mock.rows[3].key])
        XCTAssertEqual(try stored(t.storage).state, wallet.state)
        // A row given twice in one pass (the server gives an output created and spent above `since` in both parts of its
        // answer, the same row both times) is held once.
        var twice = wallet.state.outputs[0].row
        twice.intentHash = String(repeating: "cd", count: 32)
        twice.height = 31
        twice.spentHeight = 32
        XCTAssertEqual(wallet.apply([twice, twice]), 1)
        XCTAssertEqual(wallet.state.outputs.filter { $0.row.intentHash == twice.intentHash }.count, 1)
        XCTAssertEqual(wallet.state.outputs.last?.row, twice, "in creation order: the last")
        XCTAssertEqual(sums(wallet), ["\(night)=107"])
        // The same rows again change nothing.
        XCTAssertEqual(wallet.apply(wallet.state.outputs.map(\.row)), 0)
    }

    func testNothingIsKeptOfAReadThatFailsPartWayAndPagesThatDoNotEndAreRefused() async throws {
        let t = try alone(20)
        let (mock, wallet) = (t.mock, t.wallet)
        for i in 0..<5 { mock.create(3 + i, 0, "10") }
        mock.failAt = 2
        let failed = await failure { try await readUnshielded(t.client, wallet) }
        XCTAssertTrue(failed.map(describeError)?.contains("unshielded/outputs: a failure of the test") == true, "\(String(describing: failed))")
        XCTAssertEqual(mock.requests, ["outputs 200", "outputs cursor 500"])
        XCTAssertNil(wallet.state.height)
        XCTAssertEqual(wallet.state.outputs, [])
        XCTAssertNil(wallet.lastRead)
        XCTAssertNil(try t.storage.read(Self.aloneKey), "nothing was written")
        mock.failAt = nil
        mock.loop = true
        let endless = await failure { try await readUnshielded(t.client, wallet) }
        XCTAssertTrue(endless is UnshieldedPagesDoNotEnd, "\(String(describing: endless))")
        XCTAssertTrue(endless.map { "\($0)" }?.contains("the same cursor twice") == true, "\(String(describing: endless))")
        XCTAssertNil(wallet.state.height)
        XCTAssertEqual(wallet.state.outputs, [])
        XCTAssertNil(try t.storage.read(Self.aloneKey))

        // A wallet that holds rows, one of them marked: a read of the changes that fails at its second page, and one
        // whose pages do not end, leave the rows, the height and the mark, in memory and in the record.
        mock.loop = false
        _ = try await readUnshielded(t.client, wallet)
        wallet.state.outputs[0].sentIn = "aa"
        try wallet.save()
        let before = wallet.state
        let lastRead = wallet.lastRead?.read
        XCTAssertEqual(before.height, 20)
        XCTAssertEqual(before.outputs.count, 5)
        mock.height = 23
        mock.spend(mock.rows[0], 21, 0)
        mock.create(22, 0, "60")
        mock.create(23, 0, "7")
        mock.failAt = mock.requests.count + 2
        let partWay = await failure { try await readUnshielded(t.client, wallet) }
        XCTAssertTrue(partWay.map(describeError)?.contains("unshielded/changes: a failure of the test") == true, "\(String(describing: partWay))")
        XCTAssertEqual(Array(mock.requests.suffix(2)), ["changes since=20 200", "changes since=20 cursor 500"])
        XCTAssertEqual(wallet.state, before)
        XCTAssertEqual(try stored(t.storage).state, before)
        mock.failAt = nil
        mock.loop = true
        let again = await failure { try await readUnshielded(t.client, wallet) }
        XCTAssertTrue(again is UnshieldedPagesDoNotEnd, "\(String(describing: again))")
        XCTAssertEqual(wallet.state, before)
        XCTAssertEqual(try stored(t.storage).state, before)
        XCTAssertEqual(wallet.lastRead?.read, lastRead, "the last read that passed")
        // The next read that passes takes the three changes.
        mock.loop = false
        let read = try await readUnshielded(t.client, wallet)
        XCTAssertEqual(read, UnshieldedRead(kind: "changes", pages: 2, rows: 3, changed: 3, height: 23))
        XCTAssertEqual(wallet.state.outputs[0].sentIn, "aa")
    }

    /// A pass is of one height: a later page that states another, a row created or spent above the pass's height, or
    /// changes at a height below the one asked since, leave the rows, the height and the store as they were.
    func testAPassThatIsNotOfOneHeightIsRefusedAndNothingOfItIsKept() async throws {
        let t = try alone(7)
        let (mock, storage, client, wallet) = (t.mock, t.storage, t.client, t.wallet)
        mock.create(3, 0, "100")
        mock.create(4, 0, "50")
        mock.create(5, 0, "25")
        // The second page of `outputs` states the height committed meanwhile.
        mock.cursorForgetsHeight = true
        mock.afterAnswer = { (n: Int) in if n == 1 { mock.height = 9 } }
        var thrown: Error?
        do { _ = try await readUnshielded(client, wallet) } catch { thrown = error }
        XCTAssertEqual((thrown as? UnshieldedPassInvalid)?.reason, "page 2 is of height 9, the first of height 7")
        XCTAssertNil(wallet.state.height)
        XCTAssertEqual(wallet.state.outputs.count, 0)
        XCTAssertEqual(try stored(storage).state.outputs.count, 0)
        // A whole pass, then answers that break the rule against the rows held at height 9.
        mock.cursorForgetsHeight = false
        mock.afterAnswer = nil
        _ = try await readUnshielded(client, wallet)
        XCTAssertEqual(wallet.state.height, 9)
        let held = wallet.state
        let row = #"{"intentHash":"0x\#(String(repeating: "ab", count: 32))","outputNo":0,"tokenType":"0x\#(night)","value":"1","height":"12","#
            + #""txIndex":0,"blockTime":null,"spentHeight":null,"spentTxIndex":null,"registeredForDustGeneration":false}"#
        let cases: [(body: String, reason: String)] = [
            (#"{"height":"8","hash":"0x\#(mock.hash(8))","outputs":[],"nextCursor":null}"#, "changes since 9 at height 8"),
            (#"{"height":"10","hash":"0x\#(mock.hash(10))","outputs":[\#(row)],"nextCursor":null}"#, "a row created at height 12 in a pass of height 10"),
            (#"{"height":"10","hash":"0x\#(mock.hash(10))","outputs":[\#(row.replacingOccurrences(of: #""height":"12""#, with: #""height":"10""#).replacingOccurrences(of: #""spentHeight":null,"spentTxIndex":null"#, with: #""spentHeight":"11","spentTxIndex":0"#))],"nextCursor":null}"#,
             "a row created at height 10, spent at 11 in a pass of height 10"),
        ]
        for c in cases {
            mock.body = c.body
            thrown = nil
            do { _ = try await readUnshielded(client, wallet) } catch { thrown = error }
            XCTAssertEqual((thrown as? UnshieldedPassInvalid)?.reason, c.reason)
            XCTAssertEqual(wallet.state, held, c.reason)
            XCTAssertEqual(try stored(storage).state, held, c.reason)
        }
    }

    // MARK: - rows that contradict each other

    /// A row of a route's answer for the output `row`, as the server writes one, with another value or a spend when
    /// given.
    private func routeRow(_ row: ChainRow, value: String? = nil, spent: (height: Int, txIndex: Int)? = nil) -> String {
        #"{"intentHash":"0x\#(row.intentHash)","outputNo":\#(row.outputNo),"tokenType":"0x\#(row.tokenType)","value":"\#(value ?? row.value)","#
            + #""height":"\#(row.height)","txIndex":\#(row.txIndex),"blockTime":"\#(StandInUnshielded.blockTime(row.height))","#
            + #""spentHeight":\#(spent.map { "\"\($0.height)\"" } ?? "null"),"spentTxIndex":\#(spent.map { String($0.txIndex) } ?? "null"),"#
            + #""registeredForDustGeneration":false}"#
    }

    /// A route's answer of one page at `height` with `rows`.
    private func onePage(_ mock: StandInUnshielded, _ height: Int, _ rows: [String]) -> String {
        #"{"height":"\#(height)","hash":"0x\#(mock.hash(height))","outputs":[\#(rows.joined(separator: ","))],"nextCursor":null}"#
    }

    /// What made an output never changes, and a spend is never taken back or moved: a pass of `changes` whose row says
    /// otherwise of an output the wallet holds, or whose two rows of one output disagree, is refused whole, and the
    /// rows, the height, the last read and the record stay as they were. A row that adds a spend to an output held
    /// unspent is taken.
    func testARowThatContradictsTheWalletsCopyRefusesTheWholePassAndASpendAddedIsTaken() async throws {
        let t = try alone(7)
        let (mock, storage, client, wallet) = (t.mock, t.storage, t.client, t.wallet)
        let a = mock.create(3, 0, "100")
        let b = mock.create(5, 1, "40")
        mock.spend(b, 6, 2)
        _ = try await readUnshielded(client, wallet)
        let held = wallet.state
        let lastRead = wallet.lastRead?.read
        XCTAssertEqual(held.height, 7)
        XCTAssertEqual(held.outputs.map(\.row.spentHeight), [nil, 6])
        let fresh = ChainRow(intentHash: String(repeating: "cd", count: 32), outputNo: 0, tokenType: night, value: "5", height: 8, txIndex: 0,
                             spentHeight: nil, spentTxIndex: nil)
        let cases: [(rows: [String], reason: String)] = [
            // The output a, held unspent, given with another value as it is spent.
            ([routeRow(a, value: "999", spent: (8, 0))],
             "output \(a.outputNo) of intent \(a.intentHash.prefix(12))… is given with another type, value or creation than before"),
            // The output b, held spent at 6: given unspent, then spent elsewhere.
            ([routeRow(b)], "output \(b.outputNo) of intent \(b.intentHash.prefix(12))…, spent at 6, is given unspent"),
            ([routeRow(b, spent: (8, 0))], "output \(b.outputNo) of intent \(b.intentHash.prefix(12))…, spent at 6, is given spent at 8"),
            // An output not held, given twice in the pass with two values.
            ([routeRow(fresh), routeRow(fresh, value: "6")], "output 0 of intent cdcdcdcdcdcd… is given with another type, value or creation than before"),
        ]
        for c in cases {
            mock.body = onePage(mock, 8, c.rows)
            var thrown: Error?
            do { _ = try await readUnshielded(client, wallet) } catch { thrown = error }
            XCTAssertEqual((thrown as? UnshieldedPassInvalid)?.reason, c.reason)
            XCTAssertEqual(thrown.map { "\($0)" }, "the pass cannot be applied: \(c.reason)")
            XCTAssertEqual(mock.requests.last, "changes since=7 200", c.reason)
            XCTAssertEqual(wallet.state, held, c.reason)
            XCTAssertEqual(try stored(storage).state, held, c.reason)
            XCTAssertEqual(wallet.lastRead?.read, lastRead, c.reason)
        }
        // A spend added to the output a, held unspent: taken, and stored.
        mock.body = onePage(mock, 8, [routeRow(a, spent: (8, 1))])
        let read = try await readUnshielded(client, wallet)
        XCTAssertEqual(read, UnshieldedRead(kind: "changes", pages: 1, rows: 1, changed: 1, height: 8))
        XCTAssertEqual(wallet.state.outputs.map(\.row.spentHeight), [8, 6])
        XCTAssertEqual(wallet.state.outputs.map(\.row.spentTxIndex), [1, 2])
        XCTAssertEqual(sums(wallet), [])
        XCTAssertEqual(try stored(storage).state, wallet.state)
    }

    /// A first read takes its `outputs` rows, then its `changes` rows: a row of the changes that contradicts a row of the
    /// outputs (another value) refuses the read, and nothing of it is kept.
    func testAFirstReadWhoseChangesContradictItsOutputsKeepsNothing() async throws {
        let t = try alone(7)
        let (mock, storage, client, wallet) = (t.mock, t.storage, t.client, t.wallet)
        let a = mock.create(3, 0, "100")
        // Once the one page of outputs is answered, the changes since 7 give the output a with another value, spent at 8.
        let changes = onePage(mock, 8, [routeRow(a, value: "999", spent: (8, 0))])
        mock.afterAnswer = { [unowned mock] answers in
            if answers == 1 { mock.body = changes }
        }
        var thrown: Error?
        do { _ = try await readUnshielded(client, wallet) } catch { thrown = error }
        XCTAssertEqual(mock.requests, ["outputs 200", "changes since=7 200"])
        XCTAssertEqual((thrown as? UnshieldedPassInvalid)?.reason,
                       "output \(a.outputNo) of intent \(a.intentHash.prefix(12))… is given with another type, value or creation than before")
        XCTAssertNil(wallet.state.height)
        XCTAssertNil(wallet.state.hash)
        XCTAssertEqual(wallet.state.outputs, [])
        XCTAssertNil(wallet.lastRead)
        XCTAssertNil(try storage.read(Self.aloneKey), "nothing was written")
    }

    /// `changes` gives an output created and spent above `since` in both of its parts, here on two pages: the wallet
    /// holds it once.
    func testAnOutputGivenInBothPartsOfChangesOnTwoPagesIsHeldOnce() async throws {
        let t = try alone(7)
        let (mock, client, wallet) = (t.mock, t.client, t.wallet)
        mock.create(3, 0, "100")
        _ = try await readUnshielded(client, wallet)
        mock.twoParts = true
        mock.height = 12
        let spent = mock.create(9, 0, "40")
        mock.create(10, 0, "5")
        mock.spend(spent, 11, 0)
        let read = try await readUnshielded(client, wallet)
        // Three rows in two pages: the two created above 7, then the one spent above it again.
        XCTAssertEqual(read.rows, 3)
        XCTAssertEqual(read.pages, 2)
        XCTAssertEqual(read.changed, 2)
        XCTAssertEqual(wallet.state.outputs.count, 3)
        XCTAssertEqual(wallet.state.outputs.filter { $0.row.key == spent.key }.count, 1)
        XCTAssertEqual(wallet.state.outputs.first { $0.row.key == spent.key }?.row.spentHeight, 11)
        XCTAssertEqual(sums(wallet), ["\(night)=105"])
    }

    /// A number no integer field takes, the smallest a 64-bit integer holds among them, is refused where it is read: in a
    /// row, and in a frame's height.
    func testAnIntegerOutOfRangeIsRefusedInARowAndInAFrame() async throws {
        XCTAssertNil(JSONNumber(text: "-9223372036854775808").safeInteger)
        XCTAssertNil(JSONNumber(text: "-9007199254740992").safeInteger)
        XCTAssertEqual(JSONNumber(text: "-9007199254740991").safeInteger, -9_007_199_254_740_991)
        let t = try alone(7)
        let (mock, wallet) = (t.mock, t.wallet)
        mock.body = #"{"height":"7","hash":"0x\#(mock.hash(7))","outputs":[{"intentHash":"0x\#(String(repeating: "ab", count: 32))","#
            + #""outputNo":-9223372036854775808,"tokenType":"0x\#(night)","value":"1","height":"3","txIndex":0,"blockTime":null,"#
            + #""spentHeight":null,"spentTxIndex":null,"registeredForDustGeneration":false}],"nextCursor":null}"#
        var thrown: Error?
        do { _ = try await readUnshielded(t.client, wallet) } catch { thrown = error }
        XCTAssertNotNil(thrown)
        XCTAssertNil(wallet.state.height)
        // The frame: its height is not one, and nothing of it is applied.
        let stand = try setup()
        let (follow, _) = await following(stand)
        let before = stand.half.state
        follow.received(#"{"type":"height","height":-9223372036854775808,"hash":"0x\#(stand.mock.hash(8))","messages":[]}"#)
        XCTAssertEqual(stand.half.state, before)
    }

    /// A failure whose text names the request, its address and its cursor with it, shows neither in what the wallet
    /// keeps: the read's error, the sync's report, the view.
    func testAFailureThatNamesTheRequestShowsNeitherTheAddressNorTheCursor() async throws {
        let stand = try setup()
        let (mock, wallet) = (stand.mock, stand.wallet)
        mock.create(3, 0, "100")
        mock.create(4, 0, "50")
        mock.create(5, 0, "25")
        mock.failureNamesTheRequest = true
        // The second page fails: its request carries a cursor.
        mock.failAt = 2
        let report = try await wallet.sync()
        XCTAssertEqual(mock.requests, ["outputs 200", "outputs cursor 500"])
        XCTAssertTrue(mock.wire[1].contains("cursor=7.2"), mock.wire[1])
        let problem = try XCTUnwrap(report.unshielded?.error)
        XCTAssertTrue(problem.contains("a failure of the test at "), problem)
        // The view names the wallet's own address (Receive shows it); its problem does not.
        let shown = try stand.view().problem ?? ""
        let saved = report.json.compactText
        for text in [problem, shown, saved] { XCTAssertFalse(text.contains(mock.address), text) }
        XCTAssertFalse(problem.contains("7.2"), problem)
        XCTAssertFalse(shown.contains("7.2"), shown)
        XCTAssertFalse(saved.contains("cursor=7.2"), saved)
    }

    func testAServerWithoutTheModuleIsToldFromAHeightTheServerHasNotReached() async throws {
        let t = try alone(20)
        let (mock, wallet) = (t.mock, t.wallet)
        mock.create(3, 0, "100")
        mock.served = false
        let notServed = await failure { try await readUnshielded(t.client, wallet) }
        XCTAssertTrue(notServed is UnshieldedNotServed, "\(String(describing: notServed))")
        XCTAssertEqual((notServed as? UnshieldedNotServed)?.path, "unshielded/outputs")
        let changes = await failure { try await t.client.changes(address: followAddress, since: 5) }
        XCTAssertTrue(changes is UnshieldedNotServed, "\(String(describing: changes))")
        XCTAssertEqual(mock.requests, ["outputs 404", "changes since=5 404"])
        mock.served = true
        _ = try await readUnshielded(t.client, wallet)
        // A server behind the wallet: its rows stay as they are.
        mock.height = 12
        let ahead = await failure { try await readUnshielded(t.client, wallet) }
        XCTAssertEqual((ahead as? SinceAhead)?.since, 20, "\(String(describing: ahead))")
        mock.aheadCode = "out-of-range"
        let kind = await failure { try await readUnshielded(t.client, wallet) }
        XCTAssertTrue(kind is SinceAhead, "\(String(describing: kind))")
        XCTAssertTrue(kind.map { "\($0)" }?.contains("the server has not reached height 20") == true, "\(String(describing: kind))")
        XCTAssertEqual(Array(mock.requests.suffix(2)), ["changes since=20 400", "changes since=20 400"])
        XCTAssertEqual(wallet.state.height, 20)
        XCTAssertEqual(wallet.state.outputs.count, 1)
        XCTAssertEqual(try stored(t.storage).state, wallet.state)
        // Another refusal of `400` is not that one.
        let hex = await failure { try await t.client.changes(address: "0x" + String(repeating: "ab", count: 32), since: 5) }
        XCTAssertFalse(hex is SinceAhead)
        XCTAssertEqual(hex as? RouteAnswerError, .server(status: 400, code: "invalid-request",
                                                         message: "unshielded/changes: input/address: expected an unshielded address of this network"))
    }

    func testTheAddressGoesAsBech32mTextAndTheRequestsAreNamedAsTheServerNamesThem() async throws {
        let mock = StandInUnshielded(address: followAddress, height: 20)
        let meter = Meter()
        let client = UnshieldedClient(base: "http://stand-in/", transport: mock, meter: meter)
        for i in 0..<3 { mock.create(3 + i, 0, "100") }
        let page = try await client.outputs(address: followAddress)
        XCTAssertEqual(page.outputs.count, 2)
        XCTAssertEqual(page.height, 20)
        XCTAssertEqual(page.hash, mock.hash(20))
        XCTAssertEqual(page.nextCursor, "20.2")
        // The server refuses the hex form and another network's address.
        let hex = await failure { try await client.outputs(address: "0x" + String(repeating: "ab", count: 32)) }
        XCTAssertEqual(hex as? RouteAnswerError, .server(status: 400, code: "invalid-request",
                                                         message: "unshielded/outputs: input/address: expected an unshielded address of this network"))
        let preview = await failure { try await client.outputs(address: followAddressPreview) }
        XCTAssertTrue(preview.map(describeError)?.contains("expected an unshielded address of this network") == true, "\(String(describing: preview))")
        XCTAssertEqual(mock.requests, ["outputs 200", "outputs 400", "outputs 400"])
        // Another address of the network has no row.
        let other = try await client.outputs(address: aboutAddress)
        XCTAssertEqual(other.outputs, [])
        _ = try await client.changes(address: followAddress, since: 7)
        _ = try await client.changes(address: followAddress, since: 7, cursor: "20.2", limit: 1)
        _ = try await client.outputs(address: followAddress, cursor: "a b/c+d=")
        // What was sent, as written on the wire: the address as its text, a cursor with every other byte escaped.
        XCTAssertEqual(mock.wire, [
            "GET /unshielded/outputs?address=mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h",
            "GET /unshielded/outputs?address=0xabababababababababababababababababababababababababababababababab",
            "GET /unshielded/outputs?address=mn_addr_preview19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq8xczf2",
            "GET /unshielded/outputs?address=mn_addr_preprod1dwv2rta0a2skyhrvukaw2q9r2sq6yc4jhj63rf7afxpkrrv6g35q49ekgd",
            "GET /unshielded/changes?address=mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h&since=7",
            "GET /unshielded/changes?address=mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h&since=7&cursor=20.2&limit=1",
            "GET /unshielded/outputs?address=mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h&cursor=a%20b%2Fc%2Bd%3D",
        ])
        XCTAssertEqual(mock.others, [], "nothing but the module's two routes")
        // What the meter keeps, and so what a report and Details show: the route and its parameters' names, never the
        // address or a cursor.
        XCTAssertEqual(meter.requests.map { "\($0.method) \($0.path) \($0.status)" }, [
            "GET unshielded/outputs?address=… 200",
            "GET unshielded/outputs?address=… 400",
            "GET unshielded/outputs?address=… 400",
            "GET unshielded/outputs?address=… 200",
            "GET unshielded/changes?address=…&since=7 200",
            "GET unshielded/changes?address=…&since=7&cursor=… 200",
            "GET unshielded/outputs?address=…&cursor=… 200",
        ])
        for request in meter.requests {
            XCTAssertFalse(request.path.contains("mn_addr") || request.path.contains("0xab") || request.path.contains("20.2") || request.path.contains("a%20b"),
                           request.path)
        }
        // The names the wallet shows and subscribes with.
        XCTAssertEqual(unshieldedModule, "mod-unshielded")
        XCTAssertEqual(unshieldedTopic, "unshielded.changes")
        XCTAssertEqual(nightTokenType, night)
    }

    // MARK: - the routes' shape

    private static let rowFields: [(String, String)] = [
        ("intentHash", "\"0xabababababababababababababababababababababababababababababababab\""), ("outputNo", "1"), ("tokenType", "\"0x\(night)\""),
        ("value", "\"400000\""), ("height", "\"3672993\""), ("txIndex", "0"), ("blockTime", "\"2026-12-02T14:03:12Z\""), ("spentHeight", "null"),
        ("spentTxIndex", "null"),
    ]

    /// A row as the routes give one, as JSON: each field of `changes` as the text given, the fields of `without` left
    /// out.
    private func rowText(_ changes: [String: String] = [:], without: [String] = []) -> String {
        var members = Self.rowFields.filter { !without.contains($0.0) }.map { ($0.0, changes[$0.0] ?? $0.1) }
        for (name, text) in changes.sorted(by: { $0.key < $1.key }) where !Self.rowFields.contains(where: { $0.0 == name }) {
            members.append((name, text))
        }
        return "{" + members.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}"
    }

    private func row(_ changes: [String: String] = [:], without: [String] = []) throws -> UnshieldedRow? {
        readUnshieldedRow(try JSON.value(rowText(changes, without: without)))
    }

    func testAnAnswerThatIsNotOfTheRoutesShapeIsRefused() async throws {
        let ab = String(repeating: "ab", count: 32)
        let whole = UnshieldedRow(intentHash: ab, outputNo: 1, tokenType: night, value: "400000", height: 3_672_993, txIndex: 0,
                                  blockTime: "2026-12-02T14:03:12Z", spentHeight: nil, spentTxIndex: nil)
        XCTAssertEqual(try row(), whole)
        // Integers as numbers are taken as well as decimal strings; a value up to 2^128 − 1 is kept whole.
        let large = try XCTUnwrap(try row(["value": "\"340282366920938463463374607431768211455\"", "height": "7", "spentHeight": "\"9\"", "spentTxIndex": "\"2\""]))
        XCTAssertEqual(large.value, "340282366920938463463374607431768211455")
        XCTAssertEqual(large.height, 7)
        XCTAssertEqual(large.spentHeight, 9)
        XCTAssertEqual(large.spentTxIndex, 2)
        XCTAssertEqual(try row(["value": "400000", "outputNo": "\"1\"", "txIndex": "\"0\""]), whole)
        let timeless = try XCTUnwrap(try row(["blockTime": "null"]))
        XCTAssertNil(timeless.blockTime)
        // Hex that is not `0x` and 32 bytes of lower-case digits.
        XCTAssertNil(try row(["intentHash": "\"0x\(ab.uppercased())\""]))
        XCTAssertNil(try row(["intentHash": "\"\(ab)\""]))
        XCTAssertNil(try row(["intentHash": "\"0x\(ab.dropLast(2))\""]))
        XCTAssertNil(try row(["tokenType": "\"0x\(night)00\""]))
        XCTAssertNil(try row(["tokenType": "7"]))
        // A value that is not a non-negative integer of at most 2^128 − 1.
        XCTAssertNil(try row(["value": "\"-1\""]))
        XCTAssertNil(try row(["value": "\"1.5\""]))
        XCTAssertNil(try row(["value": "\"340282366920938463463374607431768211456\""]))
        XCTAssertNil(try row(["value": "-1"]))
        XCTAssertNil(try row(["value": "1.5"]))
        XCTAssertNil(try row(["value": "\"\""]))
        XCTAssertNil(try row(["value": "null"]))
        // A height or an index that is not a non-negative integer.
        XCTAssertNil(try row(["height": "\"-1\""]))
        XCTAssertNil(try row(["height": "1.5"]))
        XCTAssertNil(try row(["outputNo": "\"x\""]))
        XCTAssertNil(try row(["txIndex": "null"]))
        XCTAssertNil(try row(["blockTime": "7"]))
        // Spent at a height and an index, or at neither; never below the height that created it.
        XCTAssertNil(try row(["spentHeight": "\"3672999\""]))
        XCTAssertNil(try row(["spentTxIndex": "0"]))
        XCTAssertNil(try row(["spentHeight": "\"5\"", "spentTxIndex": "0"]))
        XCTAssertNotNil(try row(["spentHeight": "\"3672993\"", "spentTxIndex": "0"]), "spent in the block that created it")
        // A field left out, and a value that is no object.
        for field in ["intentHash", "outputNo", "tokenType", "value", "height", "txIndex"] {
            XCTAssertNil(try row(without: [field]), field)
        }
        XCTAssertNil(readUnshieldedRow(try JSON.value("[]")))
        XCTAssertNil(readUnshieldedRow(try JSON.value("\"row\"")))

        // Through the client: one row of another shape, or an answer that is not `{ height, hash, outputs, nextCursor }`,
        // refuses the whole answer, and the read keeps nothing of it.
        let t = try alone(20)
        let hash = "\"0x\(t.mock.hash(20))\""
        func answer(_ outputs: String, height: String = "\"20\"", hash given: String? = nil, cursor: String? = "null") -> String {
            "{\"height\":\(height),\"hash\":\(given ?? hash),\"outputs\":\(outputs)" + (cursor.map { ",\"nextCursor\":\($0)" } ?? "") + "}"
        }
        t.mock.body = answer("[\(rowText())]")
        let taken = try await t.client.outputs(address: followAddress)
        XCTAssertEqual(taken.outputs, [whole])
        XCTAssertNil(taken.nextCursor)
        let unreadable: [(String, String)] = [
            (answer("[\(rowText()),\(rowText(["value": "\"-1\""]))]"), "a row is not of the route's shape"),
            (answer("[\(rowText(["spentHeight": "\"5\"", "spentTxIndex": "0"]))]"), "a row is not of the route's shape"),
            (answer("[7]"), "a row is not of the route's shape"),
            (answer("{}"), "the answer is not { height, hash, outputs, nextCursor }"),
            (answer("[]", cursor: nil), "the answer is not { height, hash, outputs, nextCursor }"),
            (answer("[]", cursor: "7"), "the answer is not { height, hash, outputs, nextCursor }"),
            (answer("[]", height: "\"x\""), "the answer is not { height, hash, outputs, nextCursor }"),
            (answer("[]", hash: "\"\(t.mock.hash(20))\""), "the answer is not { height, hash, outputs, nextCursor }"),
            ("[]", "the answer is not { height, hash, outputs, nextCursor }"),
            ("not JSON", "the answer is not { height, hash, outputs, nextCursor }"),
        ]
        for (body, why) in unreadable {
            t.mock.body = body
            let refused = await failure { try await t.client.outputs(address: followAddress) }
            XCTAssertEqual(refused as? RouteAnswerError, .server(status: 200, code: "unreadable", message: "unshielded/outputs: \(why)"), body)
            let read = await failure { try await readUnshielded(t.client, t.wallet) }
            XCTAssertTrue(read is RouteAnswerError, body)
        }
        XCTAssertNil(t.wallet.state.height)
        XCTAssertEqual(t.wallet.state.outputs, [])
        XCTAssertNil(try t.storage.read(Self.aloneKey))
    }

    /// Whether the output generates Dust (spec 00105, Decision 11): `true` and `false` are kept, null (a server that does
    /// not run `core-dust-generations`) and no field are none, and another value refuses the row or the change.
    func testARowAndAChangeKeepWhetherTheirOutputGeneratesDust() throws {
        let read = try XCTUnwrap(try row())
        XCTAssertNil(read.registeredForDustGeneration, "no field: the server does not say")
        for (registered, kept) in [("true", true), ("false", false), ("null", nil)] as [(String, Bool?)] {
            var expected = read
            expected.registeredForDustGeneration = kept
            XCTAssertEqual(try row(["registeredForDustGeneration": registered]), expected, registered)
        }
        for other in ["1", "\"true\"", "{}"] {
            XCTAssertNil(try row(["registeredForDustGeneration": other]), other)
        }
        let ab = String(repeating: "ab", count: 32)
        func change(_ registered: String?) -> String {
            #"{"intentHash":"0x\#(ab)","outputNo":1,"tokenType":"0x\#(night)","value":"400000","txIndex":0"#
                + (registered.map { ",\"registeredForDustGeneration\":\($0)" } ?? "") + "}"
        }
        func taken(_ registered: Bool?) -> UnshieldedChange {
            UnshieldedChange(intentHash: ab, outputNo: 1, tokenType: night, value: "400000", txIndex: 0, blockTime: nil, registeredForDustGeneration: registered)
        }
        let changes = readUnshieldedChanges(try JSON.value(#"{"address":"\#(followAddress)","spent":[],"created":[\#(change(nil))]}"#))
        XCTAssertEqual(changes, UnshieldedChanges(address: followAddress, incompleteResponse: false, spent: [], created: [taken(nil)]))
        for (registered, kept) in [("true", true), ("false", false), ("null", nil)] as [(String, Bool?)] {
            let both = readUnshieldedChanges(try JSON.value(
                #"{"address":"\#(followAddress)","spent":[\#(change(registered))],"created":[\#(change(registered))]}"#))
            XCTAssertEqual(both, UnshieldedChanges(address: followAddress, incompleteResponse: false, spent: [taken(kept)], created: [taken(kept)]), registered)
        }
        XCTAssertNil(readUnshieldedChanges(try JSON.value(#"{"address":"\#(followAddress)","spent":[],"created":[\#(change("7"))]}"#)))
    }

    /// A row that does not say whether its output generates Dust (a frame's, or a server's without the module) never
    /// takes the flag held away, as it never takes the block time away; a row that says so gives it to a row that had
    /// none. The flag is stored with the row.
    func testARowWithoutTheFlagKeepsTheFlagHeld() throws {
        let t = try alone(7)
        let made = UnshieldedRow(intentHash: String(repeating: "ab", count: 32), outputNo: 1, tokenType: night, value: "400000", height: 3, txIndex: 0,
                                 blockTime: "2026-12-02T14:03:12Z", spentHeight: nil, spentTxIndex: nil)
        var flagged = made
        flagged.registeredForDustGeneration = true
        var bare = made
        bare.blockTime = nil
        XCTAssertEqual(t.wallet.apply([made]), 1)
        XCTAssertNil(t.wallet.state.outputs[0].row.registeredForDustGeneration)
        XCTAssertEqual(t.wallet.apply([flagged]), 1, "the flag given")
        XCTAssertEqual(t.wallet.state.outputs[0].row, flagged)
        XCTAssertEqual(t.wallet.apply([made, bare]), 0, "neither the flag nor the block time taken away")
        XCTAssertEqual(t.wallet.state.outputs[0].row, flagged)
        try t.wallet.save()
        XCTAssertEqual(try stored(t.storage).state.outputs.map(\.row), [flagged])
    }

    /// The wallet's copy of the stand-in's `row`: as a route gives it, or as a topic's frame brings it (`framed`: no
    /// block time); `generates` nil for a row stored before the wallet kept the flag.
    private func held(_ row: ChainRow, framed: Bool = false, generates: Bool? = false) -> UnshieldedOutput {
        UnshieldedOutput(row: UnshieldedRow(intentHash: row.intentHash, outputNo: row.outputNo, tokenType: row.tokenType, value: row.value,
                                            height: row.height, txIndex: row.txIndex, blockTime: framed ? nil : StandInUnshielded.blockTime(row.height),
                                            spentHeight: nil, spentTxIndex: nil, registeredForDustGeneration: generates))
    }

    /// The block time and the flag of the NIGHT rows a dApp's fee counts (spec 00105, Decisions 10 and 11;
    /// `readNightFields`, the library's draft stood in for by `counted`): read from `changes` above the height before
    /// the lowest counted row that lacks one, every page; only those two fields taken, the rows saved; nothing read when
    /// the draft counts none of them.
    func testWhatTheRowsLackIsReadFromTheChangesAboveTheLowestCountedRow() async throws {
        let t = try alone(20)
        let low = t.mock.create(3, 0, "100")
        let counted = t.mock.create(5, 0, "200")
        let high = t.mock.create(9, 0, "300")
        let other = t.mock.create(10, 0, "7", otherToken)
        t.wallet.state.outputs = [held(low, framed: true, generates: nil), held(counted, generates: nil), held(high, framed: true),
                                  held(other, framed: true, generates: nil)]
        t.wallet.state.height = 20
        t.wallet.state.hash = t.mock.hash(20)
        // The draft counts none of them: nothing is read.
        var probed: [Set<String>] = []
        var read = await readNightFields(t.client, t.wallet) { probed.append($0); return false }
        XCTAssertFalse(read.changed)
        XCTAssertNil(read.refusal)
        XCTAssertEqual(t.mock.requests, [])
        XCTAssertEqual(probed, [[low.key, counted.key, high.key]], "unspent NIGHT that lacks a field, nothing else")
        // It counts the row at 5: read above 4, every page, though the row at 3 lacks its block time too.
        t.mock.registered = "true"
        probed = []
        read = await readNightFields(t.client, t.wallet) { probed.append($0); return $0.contains(counted.key) }
        XCTAssertTrue(read.changed)
        XCTAssertNil(read.refusal)
        XCTAssertEqual(t.mock.requests, ["changes since=4 200", "changes since=4 cursor 200"])
        XCTAssertTrue(t.mock.wire.allSatisfy { $0.hasSuffix("&limit=1000") }, "every page is asked for at the longest the server gives: \(t.mock.wire)")
        XCTAssertEqual(probed.first, [low.key, counted.key, high.key])
        XCTAssertEqual(t.wallet.state.outputs.map(\.row.registeredForDustGeneration), [nil, true, false, nil], "only what a row lacked is taken")
        XCTAssertEqual(t.wallet.state.outputs.map(\.row.blockTime), [nil, StandInUnshielded.blockTime(5), StandInUnshielded.blockTime(9), nil])
        XCTAssertEqual(try stored(t.storage).state.outputs, t.wallet.state.outputs, "saved")
    }

    func testARowAtHeightZeroIsReadFromEveryOutput() async throws {
        let t = try alone(20)
        let zero = t.mock.create(0, 0, "100")
        t.mock.create(4, 0, "5")
        t.wallet.state.outputs = [held(zero, framed: true)]
        t.wallet.state.height = 20
        let read = await readNightFields(t.client, t.wallet) { _ in true }
        XCTAssertTrue(read.changed)
        XCTAssertEqual(t.mock.requests, ["outputs 200"])
        XCTAssertTrue(t.mock.wire.allSatisfy { $0.hasSuffix("&limit=1000") }, "every page is asked for at the longest the server gives: \(t.mock.wire)")
        XCTAssertEqual(t.wallet.state.outputs.map(\.row.blockTime), [StandInUnshielded.blockTime(0)])
    }

    func testNothingIsReadWhenNoUnspentNightRowLacksAField() async throws {
        let t = try alone(20)
        let whole = t.mock.create(3, 0, "100")
        var spent = held(t.mock.create(5, 0, "200"), framed: true, generates: nil)
        spent.row.spentHeight = 8
        spent.row.spentTxIndex = 0
        t.wallet.state.outputs = [held(whole), spent, held(t.mock.create(6, 0, "7", otherToken), framed: true, generates: nil)]
        let read = await readNightFields(t.client, t.wallet) { _ in
            XCTFail("no probe")
            return true
        }
        XCTAssertFalse(read.changed)
        XCTAssertNil(read.refusal)
        XCTAssertEqual(t.mock.requests, [])
    }

    /// A read that fails, or whose rows cannot be saved, keeps nothing and refuses `InternalError` in the web wallet's
    /// words, never with the address: the creation time when a counted row lacks its block time, else the flag; the two
    /// errors of the module named as the web wallet names them.
    func testAFailedReadKeepsNothingAndGivesTheWebWalletsWords() async throws {
        let storage = FailingStorage()
        let mock = StandInUnshielded(address: followAddress, height: 20)
        let client = UnshieldedClient(base: "http://stand-in", transport: mock)
        let wallet = UnshieldedWallet(address: followAddress, stateFile: try WalletStateFile(storage: storage, key: Self.aloneKey))
        let framed = mock.create(5, 0, "200")
        let unsaid = mock.create(9, 0, "300")
        wallet.state.outputs = [held(framed, framed: true), held(unsaid, generates: nil)]
        wallet.state.height = 20
        try wallet.save()
        let before = wallet.state
        mock.failing = true
        mock.failureNamesTheRequest = true
        let time = "the creation time of this wallet's NIGHT the transaction registers could not be read: "
        let flag = "whether this wallet's NIGHT the transaction registers already generates Dust could not be read: "
        // Both counted: the creation time's words.
        var read = await readNightFields(client, wallet) { _ in true }
        XCTAssertFalse(read.changed)
        var reason = try XCTUnwrap(read.refusal?.reason)
        XCTAssertEqual(read.refusal?.code, .internalError)
        XCTAssertTrue(reason.hasPrefix(time + "ServerError: "), reason)
        XCTAssertTrue(reason.contains("…") && !reason.contains(followAddress), reason)
        XCTAssertEqual(wallet.state, before, "nothing kept")
        // Only the row without its flag counted: the flag's words.
        read = await readNightFields(client, wallet) { $0.contains(unsaid.key) }
        reason = try XCTUnwrap(read.refusal?.reason)
        XCTAssertTrue(reason.hasPrefix(flag + "ServerError: "), reason)
        // The module not served; `since` above the server's height.
        mock.failing = false
        mock.served = false
        read = await readNightFields(client, wallet) { _ in true }
        reason = try XCTUnwrap(read.refusal?.reason)
        XCTAssertTrue(reason.hasPrefix(time + "NotServed: the server does not serve "), reason)
        mock.served = true
        mock.height = 3
        read = await readNightFields(client, wallet) { _ in true }
        reason = try XCTUnwrap(read.refusal?.reason)
        XCTAssertTrue(reason.hasPrefix(time + "SinceAhead: the server has not reached height 4"), reason)
        XCTAssertEqual(wallet.state, before)
        // The rows read and not saved: nothing kept.
        mock.height = 20
        storage.failingSuffix = Self.aloneKey
        read = await readNightFields(client, wallet) { _ in true }
        reason = try XCTUnwrap(read.refusal?.reason)
        XCTAssertTrue(reason.hasPrefix(time + "Error: the store is full"), reason)
        XCTAssertEqual(wallet.state, before)
    }

    // MARK: - a frame of the topic

    func testAFrameIsReadWithItsOwnHeightAndHashAndAMessageOfAnotherShapeBreaksTheFrame() throws {
        let wallet = try anyWallet()
        let mock = StandInUnshielded(address: followAddress, height: 7)
        let a = mock.create(3, 0, "100")
        let frame = try XCTUnwrap(frameOf(mock.block(created: [("40", night)], spent: [a]), wallet))
        XCTAssertEqual(frame.type, "height")
        XCTAssertEqual(frame.height, 8)
        XCTAssertEqual(frame.hash, mock.hash(8))
        XCTAssertEqual(frame.messages.count, 0)
        XCTAssertEqual(frame.unshielded, [UnshieldedChanges(
            address: followAddress, incompleteResponse: false,
            spent: [UnshieldedChange(intentHash: a.intentHash, outputNo: a.outputNo, tokenType: night, value: "100", txIndex: 0, blockTime: nil,
                                     registeredForDustGeneration: false)],
            created: [UnshieldedChange(intentHash: mock.rows[1].intentHash, outputNo: mock.rows[1].outputNo, tokenType: night, value: "40", txIndex: 0,
                                       blockTime: nil, registeredForDustGeneration: false)])])
        XCTAssertEqual(frame.unshielded.first?.created.first?.key, mock.rows[1].key)
        // A height with no change of the address: a frame with no message.
        let quiet = try XCTUnwrap(frameOf(mock.block(), wallet))
        XCTAssertEqual(quiet.type, "height")
        XCTAssertEqual(quiet.height, 9)
        XCTAssertEqual(quiet.hash, mock.hash(9))
        XCTAssertEqual(quiet.messages.count, 0)
        XCTAssertEqual(quiet.unshielded, [])
        // The acknowledgement names the topics the connection holds; a refusal carries its code and message.
        let subscribed = try XCTUnwrap(frameOf(#"{"type":"subscribed","topics":["shielded.generations","unshielded.changes"],"height":"9"}"#, wallet))
        XCTAssertEqual(subscribed.type, "subscribed")
        XCTAssertEqual(subscribed.topics, ["shielded.generations", "unshielded.changes"])
        XCTAssertEqual(subscribed.height, 9)
        let refusal = try XCTUnwrap(frameOf(#"{"type":"error","error":{"code":"not-found","message":"no topic is named unshielded.changes"}}"#, wallet))
        XCTAssertEqual(refusal.type, "error")
        XCTAssertEqual(refusal.error?.code, "not-found")
        XCTAssertEqual(refusal.error?.message, "no topic is named unshielded.changes")
        XCTAssertNil(refusal.height)
        func message(_ value: String) -> String {
            #"{"type":"height","height":"10","hash":"0x\#(mock.hash(10))","messages":[{"topic":"unshielded.changes","value":\#(value)}]}"#
        }
        // A block with more changes of the address than a message carries: `incompleteResponse` and no rows.
        let incomplete = try XCTUnwrap(frameOf(message(#"{"address":"\#(followAddress)","incompleteResponse":true,"spent":[],"created":[]}"#), wallet))
        XCTAssertEqual(incomplete.unshielded, [UnshieldedChanges(address: followAddress, incompleteResponse: true, spent: [], created: [])])
        // The field is in no other message.
        XCTAssertEqual(readUnshieldedChanges(try JSON.value(#"{"address":"\#(followAddress)","spent":[],"created":[]}"#)),
                       UnshieldedChanges(address: followAddress, incompleteResponse: false, spent: [], created: []))
        // Mainnet's address has no network in its prefix.
        XCTAssertEqual(readUnshieldedChanges(try JSON.value(#"{"address":"\#(followAddressMainnet)","spent":[],"created":[]}"#))?.address,
                       "mn_addr19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpqunjqeq")
        let entry = StandInUnshielded.entry(a)
        let tooLarge = entry.replacingOccurrences(of: "\"value\":\"100\"", with: "\"value\":\"340282366920938463463374607431768211456\"")
        XCTAssertNotEqual(tooLarge, entry)
        let broken = [
            #"{"address":"\#(followAddress)","incompleteResponse":"no","spent":[],"created":[]}"#,
            // An address that is not the text of an unshielded address: hex, another kind of address, upper case.
            #"{"address":"0x\#(String(repeating: "ab", count: 32))","spent":[],"created":[]}"#,
            #"{"address":"\#(followAddress.replacingOccurrences(of: "mn_addr_", with: "mn_dust_"))","spent":[],"created":[]}"#,
            #"{"address":"\#(followAddress.uppercased())","spent":[],"created":[]}"#,
            #"{"spent":[],"created":[]}"#,
            // A row that is not a change, a list left out or of another kind, a value above 2^128 − 1.
            #"{"address":"\#(followAddress)","spent":[{"intentHash":"0x12"}],"created":[]}"#,
            #"{"address":"\#(followAddress)","spent":[]}"#,
            #"{"address":"\#(followAddress)","spent":[],"created":{}}"#,
            #"{"address":"\#(followAddress)","spent":[],"created":[\#(tooLarge)]}"#,
            "[]",
        ]
        for value in broken {
            XCTAssertNil(frameOf(message(value), wallet), value)
            XCTAssertNil(readUnshieldedChanges(try JSON.value(value)), value)
        }
        // One message of another shape breaks the frame, whatever its other messages hold.
        let good = #"{"topic":"unshielded.changes","value":{"address":"\#(followAddress)","spent":[],"created":[\#(entry)]}}"#
        let bad = #"{"topic":"unshielded.changes","value":{"address":"\#(followAddress)","spent":[{"intentHash":"0x12"}],"created":[]}}"#
        XCTAssertNotNil(frameOf(#"{"type":"height","height":"10","messages":[\#(good)]}"#, wallet))
        XCTAssertNil(frameOf(#"{"type":"height","height":"10","messages":[\#(good),\#(bad)]}"#, wallet))
        XCTAssertNil(frameOf(#"{"type":"height","height":"10","messages":[{"topic":"unshielded.changes"}]}"#, wallet))
    }

    func testAFrameOfTheNextHeightAppliesWithNoRequest() async throws {
        let t = try alone(7)
        let (mock, wallet) = (t.mock, t.wallet)
        let reader = try anyWallet()
        let a = mock.create(3, 0, "100")
        let b = mock.create(5, 1, "40")
        // Nothing read yet: a frame cannot be placed.
        var outcome = wallet.applyFrame(height: 8, hash: nil, message: nil)
        XCTAssertEqual(outcome.outcome, .outOfStep)
        XCTAssertEqual(outcome.changed, 0)
        _ = try await readUnshielded(t.client, wallet)
        let requests = mock.requests.count
        func apply(_ raw: String) throws -> (outcome: UnshieldedFrameOutcome, changed: Int) {
            let frame = try XCTUnwrap(frameOf(raw, reader))
            return wallet.applyFrame(height: try XCTUnwrap(frame.height), hash: frame.hash, message: frame.unshielded.first)
        }
        // Block 8 spends one output and creates two.
        let spending = mock.block(created: [("60", night), ("3", otherToken)], spent: [a])
        outcome = try apply(spending)
        XCTAssertEqual(outcome.outcome, .applied)
        XCTAssertEqual(outcome.changed, 3)
        XCTAssertEqual(wallet.state.height, 8)
        XCTAssertEqual(wallet.state.hash, mock.hash(8))
        XCTAssertEqual(wallet.state.outputs[0].row.intentHash, a.intentHash)
        XCTAssertEqual(wallet.state.outputs[0].row.spentHeight, 8)
        XCTAssertEqual(wallet.state.outputs[0].row.spentTxIndex, 0)
        XCTAssertEqual(wallet.state.outputs[0].row.blockTime, "2026-12-01T00:00:18.000Z", "the block time a route gave stays")
        // A row a frame brought: the frame's height, no block time, the message's flag.
        XCTAssertEqual(wallet.state.outputs[2], UnshieldedOutput(row: UnshieldedRow(
            intentHash: mock.rows[2].intentHash, outputNo: mock.rows[2].outputNo, tokenType: night, value: "60", height: 8, txIndex: 0, blockTime: nil,
            spentHeight: nil, spentTxIndex: nil, registeredForDustGeneration: false)))
        XCTAssertEqual(sums(wallet), ["\(night)=100", "\(otherToken)=3"])
        // The same frame again changes nothing; a height with no message moves the height alone.
        outcome = try apply(spending)
        XCTAssertEqual(outcome.outcome, .alreadyHeld)
        XCTAssertEqual(outcome.changed, 0)
        outcome = try apply(mock.block())
        XCTAssertEqual(outcome.outcome, .applied)
        XCTAssertEqual(outcome.changed, 0)
        XCTAssertEqual(wallet.state.height, 9)
        XCTAssertEqual(wallet.state.hash, mock.hash(9))
        // An output created and spent in one block is added, then marked.
        let made = mock.create(10, 0, "11")
        mock.spend(made, 10, 1)
        mock.height = 10
        outcome = try apply(mock.frame(10, spent: [StandInUnshielded.entry(made, txIndex: 1)], created: [StandInUnshielded.entry(made)]))
        XCTAssertEqual(outcome.outcome, .applied)
        XCTAssertEqual(outcome.changed, 2)
        XCTAssertEqual(wallet.state.outputs.last?.row.value, "11")
        XCTAssertEqual(wallet.state.outputs.last?.row.height, 10)
        XCTAssertEqual(wallet.state.outputs.last?.row.spentHeight, 10)
        XCTAssertEqual(wallet.state.outputs.last?.row.spentTxIndex, 1)
        XCTAssertEqual(sums(wallet), ["\(night)=100", "\(otherToken)=3"])
        // None of these sent a request.
        XCTAssertEqual(mock.requests.count, requests)
        // The rows the frames made are the rows the routes give.
        let fresh = UnshieldedWallet(address: followAddress, stateFile: try WalletStateFile(storage: MemoryStorage(), key: Self.aloneKey))
        _ = try await readUnshielded(t.client, fresh)
        func timeless(_ outputs: [UnshieldedOutput]) -> [UnshieldedRow] {
            outputs.map { output in
                var row = output.row
                row.blockTime = nil
                return row
            }
        }
        XCTAssertEqual(timeless(wallet.state.outputs), timeless(fresh.state.outputs))
        XCTAssertEqual(wallet.state.height, fresh.state.height)
        XCTAssertEqual(wallet.state.hash, fresh.state.hash)
        XCTAssertNil(mock.now(b)?.spentHeight)
    }

    func testAFrameThatMissesAHeightIsIncompleteOrSpendsAnOutputNotHeldAppliesNothing() async throws {
        let t = try alone(7)
        let (mock, wallet) = (t.mock, t.wallet)
        let reader = try anyWallet()
        let a = mock.create(3, 0, "100")
        _ = try await readUnshielded(t.client, wallet)
        func apply(_ raw: String) throws -> (outcome: UnshieldedFrameOutcome, changed: Int) {
            let frame = try XCTUnwrap(frameOf(raw, reader))
            return wallet.applyFrame(height: try XCTUnwrap(frame.height), hash: frame.hash, message: frame.unshielded.first)
        }
        // Height 8 never arrived: the frame of 9 is not the next height.
        mock.block(created: [("5", night)])
        var outcome = try apply(mock.block(spent: [a]))
        XCTAssertEqual(outcome.outcome, .gap)
        XCTAssertEqual(outcome.changed, 0)
        XCTAssertEqual(wallet.state.height, 7)
        XCTAssertEqual(sums(wallet), ["\(night)=100"])
        var read = try await readUnshielded(t.client, wallet)
        XCTAssertEqual(read, UnshieldedRead(kind: "changes", pages: 1, rows: 2, changed: 2, height: 9))
        XCTAssertEqual(mock.requests.last, "changes since=7 200")
        XCTAssertEqual(sums(wallet), ["\(night)=5"])
        // A block with more changes of the address than a message carries: the message says so and has no rows.
        outcome = try apply(mock.block(created: [("1", night), ("2", night), ("3", night)], incomplete: true))
        XCTAssertEqual(outcome.outcome, .incomplete)
        XCTAssertEqual(outcome.changed, 0)
        XCTAssertEqual(wallet.state.height, 9)
        read = try await readUnshielded(t.client, wallet)
        XCTAssertEqual(read, UnshieldedRead(kind: "changes", pages: 2, rows: 3, changed: 3, height: 10))
        XCTAssertEqual(sums(wallet), ["\(night)=11"])
        // A spend of an output the wallet has no row of: its rows are behind.
        let unknown = ChainRow(intentHash: String(repeating: "ee", count: 32), outputNo: 0, tokenType: night, value: "9", height: 2, txIndex: 0,
                               spentHeight: nil, spentTxIndex: nil)
        let before = wallet.state
        outcome = try apply(mock.block(spent: [unknown]))
        XCTAssertEqual(outcome.outcome, .gap)
        XCTAssertEqual(outcome.changed, 0)
        XCTAssertEqual(wallet.state, before)
        // A spend that names an output the wallet holds with another value: nothing of the frame applies, its created row
        // neither.
        let held = try XCTUnwrap(mock.rows.last)
        let other = ChainRow(intentHash: held.intentHash, outputNo: held.outputNo, tokenType: night, value: "4", height: held.height, txIndex: 0,
                             spentHeight: nil, spentTxIndex: nil)
        outcome = try apply(mock.frame(11, spent: [StandInUnshielded.entry(other)], created: [StandInUnshielded.entry(unknown)]))
        XCTAssertEqual(outcome.outcome, .gap)
        XCTAssertEqual(wallet.state, before)
        // A frame of a height the wallet is at or past is already held.
        outcome = try apply(mock.frame(10, created: [StandInUnshielded.entry(unknown)]))
        XCTAssertEqual(outcome.outcome, .alreadyHeld)
        XCTAssertEqual(wallet.state, before)
    }

    // MARK: - the wallet

    /// A wallet against the stand-in `mod-shielded` at height 7 (the fixture chain's files, its masks and calls answered
    /// as zeros) and a stand-in `mod-unshielded` at height 7 for the wallet's address.
    private struct Stand {
        let module: StandInShielded
        let shielded: ShieldedWithTables
        let mock: StandInUnshielded
        let wallet: Wallet
        let storage: Storage
        let options: WalletOptions

        var half: UnshieldedWallet { wallet.unshielded! }

        func view() throws -> UnshieldedView { try XCTUnwrap(try wallet.view().unshielded) }

        /// The wallet another session opens over the same store, on `network` when given.
        func reopened(network: String? = nil) throws -> Wallet {
            var options = self.options
            if let network { options.network = network }
            return try Wallet.withKeys(server: "http://stand-in", keys: wallet.keys, options: options, storage: storage, transport: mock,
                                       scanner: CoreScanner(threads: 2))
        }
    }

    /// The wallet of `secret` (the BIP-39 test phrase of `FollowTests` by default, whose scan finds nothing on the
    /// stand-in) with no Dust half unless `dust` is set, opened to read unshielded tokens unless `unshielded` is false,
    /// holding the shielded module's files as a sync at height 7 leaves them unless `held` is false.
    private func setup(storage: Storage = MemoryStorage(), unshielded: Bool = true, secret: String = followPhrase, held: Bool = true,
                       dust: Bool = false) throws -> Stand {
        let module = try StandInShielded(height: 7)
        let shielded = ShieldedWithTables(module)
        let keys = try keysFromSecret(secret)
        let mock = StandInUnshielded(address: try keys.addresses(network: "preprod").unshielded ?? "", height: 7, inner: shielded)
        var options = WalletOptions()
        options.dust = dust
        options.unshielded = unshielded
        options.sync.expectedGenesis = StandInShielded.genesis
        options.sync.heightAheadSeconds = 0.02
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: keys, options: options, storage: storage, transport: mock,
                                         scanner: CoreScanner(threads: 2))
        if held {
            let w = wallet.shielded
            w.state.genesis = StandInShielded.genesis
            w.state.manifest = module.manifest(at: 7)
            w.commitments = module.file("commitments", at: 7)
            w.nullifiers = module.file("nullifiers", at: 7)
            w.state.scanned = w.commitmentsHeld
            w.state.filesHeight = 7
            wallet.filesAt = (7, nil)
            wallet.see(7)
        }
        return Stand(module: module, shielded: shielded, mock: mock, wallet: wallet, storage: storage, options: options)
    }

    /// The seconds a follower's clock gives, moved by the test.
    private final class Clock {
        var now = 1000.0
    }

    /// A follower of `wallet` on a clock the test moves; its socket is opened by hand (`open`).
    private func follower(_ wallet: Wallet, tailReadSeconds: Double = 10) -> (follow: Follow, clock: Clock) {
        let follow = wallet.follow()
        let clock = Clock()
        follow.clock = { clock.now }
        follow.tailReadSeconds = tailReadSeconds
        return (follow, clock)
    }

    /// What the server answers the subscription to the unshielded topic with.
    private enum TopicAnswer {
        case subscribed, refused, none
    }

    /// Opens a follower's socket by hand and delivers what the server answers the wallet's subscriptions with: the
    /// acknowledgement of the `files` topics (when there are any), then that of the unshielded topic, which names every
    /// topic the connection holds, or its refusal. Returns the subscriptions the wallet sent.
    @discardableResult
    private func open(_ follow: Follow, files: [String] = ["shielded.generations"], unshielded: TopicAnswer, at height: Int) -> [String] {
        follow.connecting()
        let sent = follow.opened()
        let named = files.map { "\"\($0)\"" }.joined(separator: ",")
        if !files.isEmpty { follow.received(#"{"type":"subscribed","topics":[\#(named)],"height":"\#(height)"}"#) }
        switch unshielded {
        case .subscribed:
            follow.received(#"{"type":"subscribed","topics":[\#(files.isEmpty ? "" : named + ",")"unshielded.changes"],"height":"\#(height)"}"#)
        case .refused:
            follow.received(#"{"type":"error","error":{"code":"not-found","message":"no topic is named unshielded.changes"}}"#)
        case .none:
            break
        }
        return sent
    }

    /// One turn of the follower's owner: the clock's tick, and the follower's work when it asks for it. Returns whether
    /// it asked.
    @discardableResult
    private func step(_ follow: Follow) async -> Bool {
        var asked = false
        _ = follow.tick { asked = true }
        if asked { await follow.work() }
        return asked
    }

    /// A follower of the stand's wallet with both subscriptions acknowledged and the routes read once: in step.
    private func following(_ stand: Stand, file: StaticString = #filePath, line: UInt = #line) async -> (follow: Follow, clock: Clock) {
        let made = follower(stand.wallet)
        open(made.follow, unshielded: .subscribed, at: stand.mock.height)
        let asked = await step(made.follow)
        XCTAssertTrue(asked, "the read of the routes that follows the acknowledgement", file: file, line: line)
        XCTAssertTrue(made.follow.unshieldedInStep, file: file, line: line)
        return made
    }

    /// The outcome of the last message of each of the last `count` frames in the socket's log.
    private func outcomes(_ follow: Follow, last count: Int = 1) -> [SocketOutcome?] {
        follow.socketView.log.suffix(count).map { $0.messages.last?.outcome }
    }

    /// A message of `shielded.generations` at `height` that brings no entry.
    private func shieldedMessage(_ height: Int) -> String {
        #"{"topic":"shielded.generations","value":{"height":\#(height),"entries":{"commitments":"","nullifiers":""}}}"#
    }

    private func until(_ what: String, seconds: Double = 8, _ condition: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("waited for: \(what)")
    }

    /// The follower's owner, an actor as the app's model is (`TopicTests.TopicOwner`, with the owner's syncs): every call
    /// to the follower runs on it, the follower's work too (its isolation is this actor), so a frame that arrives while
    /// the work waits for an answer is taken on the same actor, between the work's steps. `run` follows through stand-in
    /// sockets; a test that opens the socket by hand delivers the frames itself (`received`).
    private actor Owner {
        let follow: Follow
        var sockets: [FollowTests.StandInSocket] = []
        private var busy = false
        init(_ follow: Follow) { self.follow = follow }

        func run(tailReadSeconds: Double) async {
            await follow.run(open: { _ in
                let socket = FollowTests.StandInSocket()
                self.sockets.append(socket)
                return socket
            }, reconnectSeconds: 0.015, tailReadSeconds: tailReadSeconds, due: { Task { await self.work() } }, changed: {})
        }

        /// The follower's work, one at a time with the owner's syncs.
        func work() async {
            while busy { try? await Task.sleep(nanoseconds: 5_000_000) }
            busy = true
            await follow.work()
            busy = false
        }

        /// One turn of the owner: the clock's tick, and the follower's work when it asks for it.
        func step() async -> Bool {
            var asked = false
            _ = follow.tick { asked = true }
            if asked { await work() }
            return asked
        }

        /// A sync in the owner's line of requests, the follower told before it and after it.
        func sync() async throws -> SyncReport {
            while busy { try? await Task.sleep(nanoseconds: 5_000_000) }
            busy = true
            defer { busy = false }
            follow.syncStarted()
            defer { follow.synced() }
            return try await follow.wallet.sync()
        }

        func received(_ raw: String) { follow.received(raw) }

        /// The socket closes and another opens, whose subscriptions the server acknowledges at `height`, the second naming
        /// every topic the connection holds.
        func reconnect(at height: Int) {
            _ = follow.closed()
            follow.connecting()
            _ = follow.opened()
            follow.received(#"{"type":"subscribed","topics":["shielded.generations"],"height":"\#(height)"}"#)
            follow.received(#"{"type":"subscribed","topics":["shielded.generations","unshielded.changes"],"height":"\#(height)"}"#)
        }

        func socket(_ i: Int) -> FollowTests.StandInSocket? { i < sockets.count ? sockets[i] : nil }
        func sent(_ i: Int) -> [String] { sockets[i].sent }
        var view: SocketView { follow.socketView }
        var unshieldedInStep: Bool { follow.unshieldedInStep }
        var unshieldedDueAt: Double? { follow.unshieldedDueAt }
        /// The outcomes of the messages of each of the last `count` frames.
        func outcomes(last count: Int) -> [[SocketOutcome]] { follow.socketView.log.suffix(count).map { $0.messages.map(\.outcome) } }
        func stop() { follow.stop() }
    }

    func testAWalletHasTheAddressOfItsUnshieldedKeyAndNoneFromAZswapSeedOrWithTheOptionOff() async throws {
        let stand = try setup()
        let half = try XCTUnwrap(stand.wallet.unshielded)
        // As text: Bech32m under the network's prefix, in lower case; what the wallet shows as its address, gives the
        // server in a request and in the topic's filter, and keeps its rows under.
        XCTAssertEqual(half.address, "mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h")
        XCTAssertEqual(try stand.wallet.view().addresses.unshielded, half.address)
        XCTAssertEqual(half.address, half.address.lowercased())
        XCTAssertEqual(half.state.address, half.address)
        // Before any read: an address, no row, and whether the server serves the module not known.
        let view = try stand.view()
        XCTAssertEqual(view.address, half.address)
        XCTAssertNil(view.served)
        XCTAssertNil(view.problem)
        XCTAssertNil(view.height)
        XCTAssertEqual(view.outputs.count, 0)
        XCTAssertEqual(sums(view), [])
        XCTAssertEqual(view.topic, .none)
        XCTAssertFalse(view.inStep)
        XCTAssertNil(view.lastRead)
        XCTAssertEqual(stand.mock.requests, [], "opening asks nothing")
        // The same words on Mainnet: the same key, written with Mainnet's prefix.
        var mainnet = stand.options
        mainnet.network = "mainnet"
        let main = try Wallet.withKeys(server: "http://stand-in", keys: stand.wallet.keys, options: mainnet, storage: MemoryStorage(), transport: stand.mock)
        XCTAssertEqual(main.unshielded?.address, "mn_addr19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpqunjqeq")
        // Another phrase, another address.
        let about = try Wallet.withKeys(server: "http://stand-in", keys: try keysFromSecret(aboutPhrase), options: stand.options, storage: MemoryStorage(),
                                        transport: stand.mock)
        XCTAssertEqual(about.unshielded?.address, "mn_addr_preprod1dwv2rta0a2skyhrvukaw2q9r2sq6yc4jhj63rf7afxpkrrv6g35q49ekgd")

        // A wallet opened from a Zswap seed (64 hex digits) has no unshielded key: nothing is read, though it was opened
        // to.
        let seeded = try setup(secret: Bytes.hex(drawnBytes(5, 32)), held: false)
        XCTAssertTrue(seeded.options.unshielded)
        XCTAssertNil(seeded.wallet.unshielded)
        XCTAssertNil(try seeded.wallet.view().addresses.unshielded)
        XCTAssertNil(try seeded.wallet.view().unshielded)
        XCTAssertEqual(try seeded.wallet.view().json["unshielded"], .null)
        let nothing = await seeded.wallet.readUnshielded()
        XCTAssertNil(nothing)
        let seededReport = try await seeded.wallet.sync()
        XCTAssertNil(seededReport.error)
        XCTAssertNil(seededReport.unshielded)
        XCTAssertNil(seededReport.json["unshielded"])
        XCTAssertEqual(seeded.mock.requests, [])
        XCTAssertEqual(seeded.wallet.follow().opened(), [shieldedSubscription])

        // Reading unshielded tokens is off unless the wallet is opened to it: no part, no request, one subscription.
        XCTAssertFalse(WalletOptions().unshielded)
        let off = try setup(unshielded: false)
        XCTAssertNil(off.wallet.unshielded)
        XCTAssertEqual(try off.wallet.view().addresses.unshielded, followAddress, "the address is the key's, read or not")
        XCTAssertNil(try off.wallet.view().unshielded)
        XCTAssertEqual(try off.wallet.view().json["unshielded"], .null)
        off.mock.create(3, 0, "100")
        let report = try await off.wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertNil(report.unshielded)
        await off.wallet.update(readFiles: true)
        XCTAssertNil(off.wallet.lastUpdate?.unshielded)
        XCTAssertEqual(off.mock.requests, [], "no request to the unshielded routes")
        XCTAssertFalse(off.mock.others.contains { $0.contains("unshielded") })
        XCTAssertFalse((report.requests + (off.wallet.lastUpdate?.requests ?? [])).contains { $0.path.contains("unshielded") })
        XCTAssertFalse(report.phases.contains { $0.phase == "unshielded" })
        let follow = off.wallet.follow()
        follow.connecting()
        XCTAssertEqual(follow.opened(), [#"{"type":"subscribe","topics":["shielded.generations"]}"#])
        follow.received(#"{"type":"subscribed","topics":["shielded.generations"],"height":"7"}"#)
        // A frame of a topic the wallet did not subscribe to is of no topic of this wallet.
        follow.received(off.mock.block(created: [("5", night)], before: [shieldedMessage(8)]))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.applied, .notATopicOfThisWallet])
        XCTAssertEqual(follow.socketView.unshieldedTopic, .none)
        XCTAssertNil(follow.socketView.unshieldedHeight)
        XCTAssertNil(follow.unshieldedDueAt)
        let asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(off.mock.requests, [])
    }

    func testAWalletReadsItsRowsAtASyncAfterItsHalvesAndShowsABalanceForEachTokenType() async throws {
        let stand = try setup()
        let (mock, wallet) = (stand.mock, stand.wallet)
        mock.create(3, 0, "1000000")
        let b = mock.create(5, 1, "400000")
        mock.create(6, 0, "77", otherToken)
        mock.spend(b, 6, 2)
        let report = try await wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertEqual(report.unshielded, UnshieldedSummary(served: true, read: UnshieldedRead(kind: "outputs", pages: 3, rows: 3, changed: 3, height: 7)))
        XCTAssertNotNil(report.shielded, "the shielded half's private read passed")
        XCTAssertEqual(wallet.served.shielded, true)
        // The requests are counted with the sync's others, after the two halves', and name neither the address nor a
        // cursor.
        let own = report.requests.filter { $0.path.hasPrefix("unshielded/") }
        XCTAssertEqual(own.map(\.path), ["unshielded/outputs?address=…", "unshielded/outputs?address=…&cursor=…", "unshielded/changes?address=…&since=7"])
        XCTAssertEqual(own.map(\.phase), ["unshielded", "unshielded", "unshielded"])
        XCTAssertEqual(own.map(\.status), [200, 200, 200])
        XCTAssertEqual(Array(report.requests.suffix(3)), own, "after the shielded half's requests")
        XCTAssertEqual(report.phases.last?.phase, "unshielded")
        XCTAssertEqual(report.phases.last?.requests, 3)
        XCTAssertEqual(report.phases.last?.note, "every output, then the changes since: 3 rows in 3 pages, at height 7")
        for request in report.requests {
            XCTAssertFalse(request.path.contains("mn_addr") || request.path.contains("7.2"), request.path)
        }
        XCTAssertEqual(mock.wire, [
            "GET /unshielded/outputs?address=mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h&limit=1000",
            "GET /unshielded/outputs?address=mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h&cursor=7.2&limit=1000",
            "GET /unshielded/changes?address=mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h&since=7&limit=1000",
        ])
        // The view: a balance for each token type, each output with whether it is spent.
        let view = try stand.view()
        XCTAssertEqual(view.served, true)
        XCTAssertNil(view.problem)
        XCTAssertEqual(view.height, 7)
        XCTAssertEqual(sums(view), ["\(night)=1000000/1000000", "\(otherToken)=77/77"])
        XCTAssertEqual(view.outputs.map(\.value), ["1000000", "400000", "77"])
        XCTAssertEqual(view.outputs.map(\.spent), [false, true, false])
        XCTAssertEqual(view.outputs.map(\.type), [night, night, otherToken])
        XCTAssertEqual(view.outputs[1].spentHeight, 6)
        XCTAssertEqual(view.outputs[1].spentTransaction, 2)
        XCTAssertEqual(view.lastRead?.read, report.unshielded?.read)
        XCTAssertEqual(try wallet.view().held.first { $0.what == "unshielded: output rows" }?.bytes, 3 * 120)
        // As JSON, as the web wallet's view writes it, the address as its text.
        let json = try XCTUnwrap(try wallet.view().json["unshielded"])
        XCTAssertEqual(json.keys, ["address", "served", "problem", "height", "outputs", "balances", "topic", "inStep", "lastRead"])
        XCTAssertEqual(json["address"], .string("mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"))
        XCTAssertEqual(json["served"], .bool(true))
        XCTAssertEqual(json["problem"], .null)
        XCTAssertEqual(json["height"]?.int, 7)
        XCTAssertEqual(json["balances"], try JSON.value(
            #"[{"type":"\#(night)","value":"1000000","spendable":"1000000"},{"type":"\#(otherToken)","value":"77","spendable":"77"}]"#))
        XCTAssertEqual(json["outputs"]?.array?.count, 3)
        XCTAssertEqual(json["outputs"]?[0]?.keys, ["intentHash", "outputNo", "type", "value", "height", "txIndex", "blockTime", "spent"])
        XCTAssertEqual(json["outputs"]?[1], try JSON.value(
            #"{"intentHash":"\#(b.intentHash)","outputNo":\#(b.outputNo),"type":"\#(night)","value":"400000","height":5,"txIndex":1,"#
                + #""blockTime":"2026-12-01T00:00:30.000Z","spent":true,"spentHeight":6,"spentTransaction":2}"#))
        XCTAssertEqual(json["topic"], .string("none"))
        XCTAssertEqual(json["inStep"], .bool(false))
        XCTAssertEqual(json["lastRead"]?.keys, ["kind", "pages", "rows", "changed", "height", "at"])
        XCTAssertEqual(json["lastRead"]?["kind"], .string("outputs"))
        XCTAssertEqual(json["lastRead"]?["height"]?.int, 7)
        XCTAssertEqual(try wallet.view().json["served"], try JSON.value(#"{"shielded":true,"dust":null}"#))
        XCTAssertEqual(report.json["unshielded"], try JSON.value(#"{"served":true,"read":{"kind":"outputs","pages":3,"rows":3,"changed":3,"height":7}}"#))
        XCTAssertEqual(report.json.keys?.filter { ["shielded", "dust", "unshielded", "log"].contains($0) }, ["shielded", "unshielded", "log"])

        // The next sync reads the changes alone.
        mock.block(created: [("9", night)])
        let next = try await wallet.sync()
        XCTAssertNil(next.error)
        XCTAssertEqual(next.unshielded, UnshieldedSummary(served: true, read: UnshieldedRead(kind: "changes", pages: 1, rows: 1, changed: 1, height: 8)))
        XCTAssertEqual(next.requests.filter { $0.path.hasPrefix("unshielded/") }.map(\.path), ["unshielded/changes?address=…&since=7"])
        XCTAssertEqual(sums(try stand.view()).first, "\(night)=1000009/1000009")
        XCTAssertEqual(wallet.heightSeen, 8, "the height the routes answered at")
        // An update reads them too while no topic keeps them current; its report carries the read.
        mock.block(spent: [mock.rows[0]])
        await wallet.update(readFiles: true)
        let update = try XCTUnwrap(wallet.lastUpdate)
        XCTAssertNil(update.error)
        XCTAssertEqual(update.kind, "update")
        XCTAssertEqual(update.unshielded, UnshieldedSummary(served: true, read: UnshieldedRead(kind: "changes", pages: 1, rows: 1, changed: 1, height: 9)))
        // In the order the types first appear among the unspent rows: the first NIGHT output is spent now.
        XCTAssertEqual(sums(try stand.view()), ["\(otherToken)=77/77", "\(night)=9/9"])
        // The reports saved with the wallet carry the read: the next session shows it.
        let reopened = try stand.reopened()
        XCTAssertEqual(reopened.lastIncrementalSync?.unshielded, next.unshielded)
    }

    /// The web wallet's `test/follow.test.ts`: a wallet with both halves subscribes to the two `generations` topics in one
    /// message, then to the unshielded topic with its address in a message of its own. The acknowledgement of the second
    /// names all three topics and is not the socket connected again.
    func testAFollowerSubscribesToTheGenerationsTopicsThenToTheUnshieldedTopicWithItsAddress() async throws {
        var options = WalletOptions()
        options.unshielded = true
        let mock = StandInUnshielded(address: followAddress, height: 100)
        mock.create(50, 0, "9")
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, options: options, storage: MemoryStorage(), transport: mock)
        XCTAssertNotNil(wallet.dust)
        XCTAssertNotNil(wallet.unshielded)
        wallet.filesAt = (100, 100)
        let (follow, clock) = follower(wallet)
        follow.connecting()
        XCTAssertEqual(follow.opened(), [
            #"{"type":"subscribe","topics":["shielded.generations","dust.generations"]}"#,
            #"{"type":"subscribe","topics":{"unshielded.changes":{"address":["mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"]}}}"#,
        ])
        XCTAssertEqual(follow.socketView.state, .connecting)
        XCTAssertEqual(follow.socketView.topics, ["shielded.generations", "dust.generations"])
        follow.received(#"{"type":"subscribed","topics":["shielded.generations","dust.generations"],"height":"100"}"#)
        XCTAssertEqual(follow.socketView.state, .connected)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .none)
        var asked = await step(follow)
        XCTAssertFalse(asked, "in step, the unshielded topic not answered yet: nothing is asked")
        // The second acknowledgement: every topic the connection holds. Not a reconnect: the files stay in step.
        follow.received(#"{"type":"subscribed","topics":["shielded.generations","dust.generations","unshielded.changes"],"height":"100"}"#)
        XCTAssertEqual(wallet.filesAt.shielded, 100)
        XCTAssertEqual(wallet.filesAt.dust, 100)
        XCTAssertTrue(follow.inStep)
        XCTAssertEqual(follow.status.gaps, 0)
        XCTAssertEqual(follow.socketView.steps, 0)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .subscribed)
        XCTAssertEqual(follow.socketView.topics, ["shielded.generations", "dust.generations", "unshielded.changes"])
        XCTAssertFalse(follow.unshieldedInStep, "not before the routes were read")
        XCTAssertEqual(mock.requests, [])
        // The routes are read once: every output, then the changes since; nothing of the two sync modules is asked.
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests, ["outputs 200", "changes since=100 200"])
        XCTAssertEqual(mock.others, [])
        XCTAssertTrue(follow.unshieldedInStep)
        XCTAssertEqual(follow.socketView.unshieldedHeight, 100)
        XCTAssertEqual(wallet.filesAt.shielded, 100)
        XCTAssertEqual(follow.status.gaps, 0)
        XCTAssertEqual(follow.socketView.steps + follow.socketView.tailReads, 0, "no update")
        // The same acknowledgement again is not a subscription taken again.
        follow.received(#"{"type":"subscribed","topics":["shielded.generations","dust.generations","unshielded.changes"],"height":"100"}"#)
        clock.now += 100
        asked = await step(follow)
        XCTAssertFalse(asked)
        // A frame of the three topics: each message applies, with no request.
        let frame = mock.block(created: [("5", night)], before: [
            #"{"topic":"shielded.generations","value":{"height":101,"entries":{"commitments":"","nullifiers":""}}}"#,
            #"{"topic":"dust.generations","value":{"height":101,"entries":{"first-coins":"","first-coins-changes":"","spends":""}}}"#,
        ])
        follow.received(frame)
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.topic), ["shielded.generations", "dust.generations", "unshielded.changes"])
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.applied, .applied, .applied])
        XCTAssertEqual(wallet.filesAt.shielded, 101)
        XCTAssertEqual(wallet.unshielded?.state.height, 101)
        XCTAssertEqual(sums(try XCTUnwrap(try wallet.view().unshielded)), ["\(night)=14/14"])
        asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(mock.requests.count, 2)
        XCTAssertEqual(mock.others, [])
    }

    func testFollowingReadsTheRoutesOnceThenTheFramesKeepTheRowsCurrentAndAReconnectReadsTheChanges() async throws {
        let stand = try setup()
        let (mock, wallet, half, module) = (stand.mock, stand.wallet, stand.half, stand.module)
        let a = mock.create(3, 0, "100")
        mock.create(5, 1, "40")
        mock.create(6, 0, "7")
        let (follow, clock) = follower(wallet)
        // Two subscriptions: the files' topic as before, and the unshielded topic with the address as its filter.
        let sent = open(follow, unshielded: .subscribed, at: 7)
        XCTAssertEqual(sent, [
            #"{"type":"subscribe","topics":["shielded.generations"]}"#,
            #"{"type":"subscribe","topics":{"unshielded.changes":{"address":["mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"]}}}"#,
        ])
        XCTAssertEqual(wallet.filesAt.shielded, 7, "the second acknowledgement is not the socket connected again")
        XCTAssertEqual(follow.status.gaps, 0)
        XCTAssertEqual(try stand.view().topic, .subscribed)
        XCTAssertFalse(try stand.view().inStep)
        var asked = await step(follow)
        XCTAssertTrue(asked)
        // Every page of outputs once, then the changes since its height.
        XCTAssertEqual(mock.requests, ["outputs 200", "outputs cursor 200", "changes since=7 200"])
        XCTAssertEqual(module.count, 0, "the files are in step: nothing of the shielded module is asked")
        var view = try stand.view()
        XCTAssertEqual(view.served, true)
        XCTAssertEqual(view.topic, .subscribed)
        XCTAssertTrue(view.inStep)
        XCTAssertEqual(view.height, 7)
        XCTAssertEqual(sums(view), ["\(night)=147/147"])
        XCTAssertEqual(follow.socketView.unshieldedTopic, .subscribed)
        XCTAssertEqual(follow.socketView.unshieldedHeight, 7)
        XCTAssertEqual(follow.socketView.topics, ["shielded.generations", "unshielded.changes"])
        XCTAssertEqual(try wallet.view().json["socket"]?["unshieldedTopic"], .string("subscribed"))
        XCTAssertEqual(try wallet.view().json["socket"]?["unshieldedHeight"]?.int, 7)
        XCTAssertEqual(try wallet.view().json["unshielded"]?["topic"], .string("subscribed"))
        XCTAssertEqual(try wallet.view().json["unshielded"]?["inStep"], .bool(true))
        clock.now += 100
        asked = await step(follow)
        XCTAssertFalse(asked, "in step: nothing is read")

        // A frame that spends and creates, with the files' message of its height: applied with no request.
        module.height = 8
        let settled = mock.requests.count
        follow.received(mock.block(created: [("60", night)], spent: [a], before: [shieldedMessage(8)]))
        XCTAssertEqual(half.state.height, 8)
        XCTAssertEqual(half.state.hash, mock.hash(8))
        XCTAssertEqual(wallet.filesAt.shielded, 8)
        XCTAssertEqual(sums(try stand.view()), ["\(night)=107/107"])
        let line = try XCTUnwrap(follow.socketView.log.last)
        XCTAssertEqual(line.type, "height")
        XCTAssertEqual(line.messages.map(\.topic), ["shielded.generations", "unshielded.changes"])
        XCTAssertEqual(line.messages.map(\.outcome), [.applied, .applied])
        XCTAssertEqual(line.messages.last?.height, 8)
        XCTAssertEqual(line.messages.last?.entries.map { "\($0.name)=\($0.bytes)" }, ["created=1", "spent=1"])
        // The rows a frame changed are stored at once.
        XCTAssertEqual(try stand.reopened().unshielded?.state.outputs.map(\.row.spentHeight), [8, nil, nil, nil])
        XCTAssertEqual(try stand.reopened().unshielded?.state.height, 8)
        // A message of another address in the frame is not this wallet's; a height with no message moves the height.
        let foreign = #"{"topic":"unshielded.changes","value":{"address":"\#(aboutAddress)","spent":[],"created":[\#(StandInUnshielded.entry(a))]}}"#
        follow.received(mock.block(before: [foreign]))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.notATopicOfThisWallet])
        XCTAssertEqual(half.state.height, 9)
        XCTAssertEqual(half.state.outputs.count, 4)
        asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(mock.requests.count, settled)
        XCTAssertTrue(follow.unshieldedInStep)
        // In step, an update reads nothing of the unshielded routes.
        follow.holdFrames()
        await wallet.update(readFiles: true)
        follow.releaseFrames()
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertNil(wallet.lastUpdate?.unshielded)
        XCTAssertEqual(mock.requests.count, settled)

        // The socket closes; the chain moves meanwhile. While it is down the updates read the changes with the files.
        XCTAssertTrue(follow.closed())
        view = try stand.view()
        XCTAssertEqual(view.topic, .none)
        XCTAssertFalse(view.inStep)
        mock.block(created: [("1000", night)])
        asked = await step(follow)
        XCTAssertFalse(asked, "not before the interval of the tail reads")
        clock.now += 10
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(follow.socketView.tailReads, 1)
        XCTAssertEqual(Array(mock.requests[settled...]), ["changes since=9 200"])
        XCTAssertEqual(wallet.lastUpdate?.unshielded?.read, UnshieldedRead(kind: "changes", pages: 1, rows: 1, changed: 1, height: 10))
        XCTAssertEqual(sums(try stand.view()), ["\(night)=1107/1107"])
        XCTAssertFalse(follow.unshieldedInStep, "the socket is down")

        // On the new socket the wallet subscribes again and reads the changes since the height it is synced to: never
        // every output again.
        mock.block(created: [("1", night)])
        module.height = 11
        let beforeOpen = mock.requests.count
        let again = open(follow, unshielded: .subscribed, at: 11)
        XCTAssertEqual(again.last, #"{"type":"subscribe","topics":{"unshielded.changes":{"address":["mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"]}}}"#)
        XCTAssertNil(wallet.filesAt.shielded, "connected again: the files are out of step until an update")
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(Array(mock.requests[beforeOpen...]), ["changes since=10 200"], "once: by the update that puts the files in step")
        XCTAssertEqual(mock.requests.filter { $0.hasPrefix("outputs") }.count, 2)
        XCTAssertEqual(follow.socketView.steps, 1)
        XCTAssertTrue(follow.inStep)
        XCTAssertTrue(follow.unshieldedInStep)
        XCTAssertEqual(half.state.height, 11)
        XCTAssertEqual(sums(try stand.view()), ["\(night)=1108/1108"])
        // In step again: the next frame applies with no request.
        let quiet = mock.requests.count
        let asOf = module.count
        follow.received(mock.block(created: [("2", night)]))
        XCTAssertEqual(half.state.height, 12)
        XCTAssertEqual(outcomes(follow), [.applied])
        clock.now += 100
        asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(mock.requests.count, quiet)
        XCTAssertEqual(module.count, asOf)
        XCTAssertEqual(sums(try stand.view()), ["\(night)=1110/1110"])
    }

    func testAFrameThatDoesNotApplyIsReadByTheRouteAndFramesWaitForAReadAskedFor() async throws {
        let stand = try setup()
        let (mock, half) = (stand.mock, stand.half)
        let a = mock.create(3, 0, "100")
        mock.create(5, 1, "40")
        let c = mock.create(6, 0, "7")
        let (follow, _) = follower(stand.wallet)
        open(follow, unshielded: .subscribed, at: 7)
        // The read that follows the acknowledgement is asked for: the frames that arrive wait for it. The routes then
        // answer as of block 8; block 9 is committed after them.
        let eight = mock.block(created: [("60", night)], spent: [a])
        let nine = mock.block(created: [("2", night)])
        mock.height = 8
        follow.received(eight)
        follow.received(nine)
        XCTAssertEqual(outcomes(follow, last: 2), [.waitingForTheWallet, .waitingForTheWallet])
        XCTAssertNil(half.state.height)
        XCTAssertEqual(mock.requests, [])
        var asked = await step(follow)
        XCTAssertTrue(asked)
        mock.height = 9
        XCTAssertEqual(mock.requests, ["outputs 200", "outputs cursor 200", "changes since=8 200"])
        // Applied after the read by the rule: the height it read is already held, the next one applies.
        XCTAssertEqual(outcomes(follow, last: 2), [.alreadyHeld, .applied])
        XCTAssertEqual(half.state.height, 9)
        XCTAssertEqual(sums(half), ["\(night)=109"])
        XCTAssertTrue(follow.unshieldedInStep)
        XCTAssertEqual(follow.status.gaps, 0)
        asked = await step(follow)
        XCTAssertFalse(asked)

        // A frame that is not the next height: nothing of it is applied, the route is read; a frame that arrives before
        // that read waits for it.
        mock.block(created: [("5", night)])
        follow.received(mock.block(spent: [c]))
        XCTAssertEqual(outcomes(follow), [.gap])
        XCTAssertEqual(half.state.height, 9)
        XCTAssertFalse(follow.unshieldedInStep)
        XCTAssertFalse(try stand.view().inStep)
        XCTAssertEqual(follow.status.gaps, 1)
        follow.received(mock.block(created: [("3", night)]))
        XCTAssertEqual(outcomes(follow), [.waitingForTheWallet])
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(Array(mock.requests.suffix(2)), ["changes since=9 200", "changes since=9 cursor 200"])
        XCTAssertEqual(mock.requests.count, 5)
        XCTAssertEqual(outcomes(follow), [.alreadyHeld])
        XCTAssertEqual(half.state.height, 12)
        XCTAssertEqual(sums(half), ["\(night)=110"])
        XCTAssertTrue(follow.unshieldedInStep)

        // An incomplete message (its rows are not in it): the route is read from the synced height.
        follow.received(mock.block(created: [("1", night), ("2", night)], incomplete: true))
        XCTAssertEqual(outcomes(follow), [.incomplete])
        XCTAssertEqual(follow.socketView.log.last?.messages.last?.outcome.rawValue, "incomplete, read by the route")
        XCTAssertEqual(half.state.height, 12)
        XCTAssertFalse(follow.unshieldedInStep)
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests.last, "changes since=12 200")
        XCTAssertEqual(half.state.height, 13)
        XCTAssertEqual(sums(half), ["\(night)=113"])

        // A spend of an output the wallet has no row of: its rows are behind, the route is read.
        let unknown = ChainRow(intentHash: String(repeating: "ee", count: 32), outputNo: 0, tokenType: night, value: "9", height: 2, txIndex: 0,
                               spentHeight: nil, spentTxIndex: nil)
        follow.received(mock.block(spent: [unknown]))
        XCTAssertEqual(outcomes(follow), [.gap])
        XCTAssertEqual(half.state.height, 13)
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests.last, "changes since=13 200")
        XCTAssertEqual(half.state.height, 14)
        XCTAssertEqual(follow.status.gaps, 3)
        XCTAssertEqual(try stand.wallet.view().json["socket"]?["gaps"]?.int, 3)

        // An older frame is already held: no gap, no read.
        let reads = mock.requests.count
        follow.received(mock.frame(13, created: [StandInUnshielded.entry(unknown)]))
        XCTAssertEqual(outcomes(follow), [.alreadyHeld])
        asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(mock.requests.count, reads)
        XCTAssertEqual(follow.status.gaps, 3)
        XCTAssertTrue(follow.unshieldedInStep)
        XCTAssertEqual(stand.module.count, 0, "the files stayed in step: nothing of the shielded module was asked")

        // Frames that arrive during the wallet's other work wait for its end.
        follow.holdFrames()
        follow.received(mock.block(created: [("4", night)]))
        XCTAssertEqual(outcomes(follow), [.waitingForTheWallet])
        XCTAssertEqual(half.state.height, 14)
        follow.releaseFrames()
        XCTAssertEqual(outcomes(follow), [.applied])
        XCTAssertEqual(half.state.height, 15)
        XCTAssertEqual(mock.requests.count, reads)
    }

    func testAMalformedFrameAppliesNothingPutsTheFilesOutOfStepAndSchedulesAReadOfTheChanges() async throws {
        let stand = try setup()
        let (mock, wallet, half, module) = (stand.mock, stand.wallet, stand.half, stand.module)
        mock.create(3, 0, "100")
        let (follow, _) = await following(stand)
        let before = half.state
        let reads = mock.requests.count
        XCTAssertEqual(mock.requests, ["outputs 200", "changes since=7 200"])
        // Block 8, its message of the unshielded topic not of the topic's shape, beside a message of the files' topic
        // that would apply.
        let made = mock.block(created: [("5", night)])
        XCTAssertNotNil(frameOf(made, wallet))
        let malformed = mock.frame(8, spent: [#"{"intentHash":"0x12"}"#], created: [StandInUnshielded.entry(mock.rows[1])], before: [shieldedMessage(8)])
        XCTAssertFalse(follow.received(malformed))
        XCTAssertEqual(follow.socketView.log.last?.type, "unreadable")
        XCTAssertEqual(follow.socketView.log.last?.messages.count, 0)
        XCTAssertEqual(follow.status.gaps, 1)
        XCTAssertEqual(follow.status.frames, 0, "an unreadable frame is not a height received")
        // Nothing of it applies: the rows and the files are as they were, the files at no known height.
        XCTAssertEqual(half.state, before)
        XCTAssertEqual(wallet.shielded.state.filesHeight, 7)
        XCTAssertNil(wallet.filesAt.shielded)
        XCTAssertFalse(follow.inStep)
        XCTAssertFalse(follow.unshieldedInStep)
        XCTAssertEqual(mock.requests.count, reads)
        XCTAssertEqual(module.count, 0)
        // The follower's work: an update at the server's height, which reads the changes too, once.
        let asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(Array(mock.requests[reads...]), ["changes since=7 200"])
        XCTAssertTrue(module.lines().contains(TopicTests.probe), module.lines().joined(separator: "\n"))
        XCTAssertEqual(follow.socketView.steps, 1)
        XCTAssertEqual(wallet.filesAt.shielded, 7)
        XCTAssertTrue(follow.inStep)
        XCTAssertTrue(follow.unshieldedInStep)
        XCTAssertEqual(half.state.height, 8)
        XCTAssertEqual(sums(half), ["\(night)=105"])
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertEqual(wallet.lastUpdate?.unshielded?.read?.kind, "changes")
        let again = await step(follow)
        XCTAssertFalse(again)
    }

    /// A message of `unshielded.changes` for `address` that creates `created` and spends `spent`, as a frame carries it.
    private func changesMessage(_ address: String, spent: [ChainRow] = [], created: [ChainRow] = []) -> String {
        #"{"topic":"unshielded.changes","value":{"address":"\#(address)","spent":[\#(spent.map { StandInUnshielded.entry($0) }.joined(separator: ","))],"#
            + #""created":[\#(created.map { StandInUnshielded.entry($0) }.joined(separator: ","))]}}"#
    }

    /// A frame of the next height whose message does not fit the rows held applies nothing, shows the message as a gap,
    /// and the changes are read: a message that creates an output the wallet holds, one that creates an output twice, a
    /// spend of an output already spent, two messages for the wallet's address. A frame whose one message is for another
    /// address is a height with no change of the wallet's: it applies with no request.
    func testAFrameWhoseMessageDoesNotFitTheRowsHeldAppliesNothingAndTheChangesAreRead() async throws {
        let stand = try setup()
        let (mock, half) = (stand.mock, stand.half)
        let a = mock.create(3, 0, "100")
        let b = mock.create(5, 1, "40")
        mock.spend(b, 6, 2)
        let (follow, _) = await following(stand)
        // Each frame at the next height the chain committed (8 to 11), with a message the server would not send.
        let cases: [(what: String, frame: (Int) -> String, shown: [SocketOutcome])] = [
            ("an output the wallet holds created again", { h in
                mock.block()
                return mock.frame(h, created: [StandInUnshielded.entry(a)])
            }, [.gap]),
            ("an output created twice", { h in
                let made = mock.rows.count
                mock.block(created: [("8", night)])
                return mock.frame(h, created: [StandInUnshielded.entry(mock.rows[made]), StandInUnshielded.entry(mock.rows[made])])
            }, [.gap]),
            ("a spend of an output already spent", { h in
                mock.block()
                return mock.frame(h, spent: [StandInUnshielded.entry(b)])
            }, [.gap]),
            ("two messages for the wallet's address", { h in
                let made = mock.rows.count
                mock.block(created: [("5", night), ("6", night)])
                return #"{"type":"height","height":"\#(h)","hash":"0x\#(mock.hash(h))","messages":["#
                    + self.changesMessage(followAddress, created: [mock.rows[made]]) + ","
                    + self.changesMessage(followAddress, created: [mock.rows[made + 1]]) + "]}"
            }, [.gap, .gap]),
        ]
        for (n, c) in cases.enumerated() {
            let h = 8 + n
            let before = half.state
            follow.received(c.frame(h))
            XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), c.shown, c.what)
            XCTAssertEqual(half.state, before, c.what)
            XCTAssertEqual(follow.status.gaps, n + 1, c.what)
            let asked = await step(follow)
            XCTAssertTrue(asked, c.what)
            XCTAssertEqual(mock.requests.last, "changes since=\(h - 1) 200", c.what)
            XCTAssertEqual(half.state.height, h, c.what)
            XCTAssertTrue(follow.unshieldedInStep, c.what)
        }
        // The reads brought what the frames could not: 8, then 5 and 6.
        XCTAssertEqual(sums(half), ["\(night)=119"])
        // For contrast: a frame whose one message is for another address applies as a height with no change.
        let reads = mock.requests.count
        follow.received(mock.block(before: [changesMessage(aboutAddress, created: [a])]))
        XCTAssertEqual(outcomes(follow), [.notATopicOfThisWallet])
        XCTAssertEqual(half.state.height, 12)
        let asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(mock.requests.count, reads)
        XCTAssertEqual(follow.status.gaps, 4)
    }

    /// With the unshielded topic subscribed a `height` frame is placed by its own height and block hash and lists its
    /// messages. One with no hash, with `"messages":null`, with no `messages` or with no height applies nothing to the
    /// rows, counts as a gap, and the changes are read at once. The server's frame of a height with no change of the
    /// address applies with no request.
    func testAHeightFrameWithNoHashNoListOfMessagesOrNoHeightIsAGapAndTheChangesAreRead() async throws {
        let stand = try setup()
        let (mock, half) = (stand.mock, stand.half)
        mock.create(3, 0, "100")
        let (follow, clock) = await following(stand)
        let cases: [(what: String, frame: (Int) -> String)] = [
            ("no hash", { h in #"{"type":"height","height":"\#(h)","messages":[]}"# }),
            ("messages null", { h in #"{"type":"height","height":"\#(h)","hash":"0x\#(mock.hash(h))","messages":null}"# }),
            ("no messages", { h in #"{"type":"height","height":"\#(h)","hash":"0x\#(mock.hash(h))"}"# }),
            ("no height", { h in #"{"type":"height","hash":"0x\#(mock.hash(h))","messages":[]}"# }),
        ]
        for (n, c) in cases.enumerated() {
            // The chain commits the next height (8 to 11), with nothing of the address.
            mock.block()
            let h = mock.height
            let before = half.state
            follow.received(c.frame(h))
            XCTAssertEqual(follow.status.frames, n + 1, c.what)
            XCTAssertEqual(half.state, before, c.what)
            XCTAssertEqual(follow.status.gaps, n + 1, c.what)
            XCTAssertEqual(follow.unshieldedDueAt, clock.now, "\(c.what): read at once")
            let asked = await step(follow)
            XCTAssertTrue(asked, c.what)
            XCTAssertEqual(mock.requests.last, "changes since=\(h - 1) 200", c.what)
            XCTAssertEqual(half.state.height, h, c.what)
            XCTAssertTrue(follow.unshieldedInStep, c.what)
        }
        // The frame the server sends of a height with no change of the address.
        mock.block()
        let reads = mock.requests.count
        follow.received(#"{"type":"height","height":"12","hash":"0x\#(mock.hash(12))","messages":[]}"#)
        XCTAssertEqual(half.state.height, 12)
        XCTAssertEqual(half.state.hash, mock.hash(12))
        let asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(mock.requests.count, reads)
        XCTAssertEqual(follow.status.gaps, 4)
    }

    /// Frames that arrive while a read of the routes is under way wait for its end, on the owner's actor that runs the
    /// follower's work: the read asked for at the acknowledgement, then a sync's. Taken after it by the rule, a frame of
    /// the height the read was answered at is held already and the next heights apply in order; the rows end at the last
    /// frame's height, the output a frame brought stored at once and the quiet height with the files.
    func testFramesThatArriveWhileAReadIsUnderWayWaitForItsEndAndApplyAfterIt() async throws {
        let stand = try setup()
        let (mock, half) = (stand.mock, stand.half)
        mock.create(3, 0, "100")
        let seventh = mock.create(7, 1, "7")
        let (follow, _) = follower(stand.wallet)
        open(follow, unshielded: .subscribed, at: 7)
        let owner = Owner(follow)
        // The read asked for at the acknowledgement: every output, then the changes since 7, whose answer is held.
        mock.holdingChanges = true
        let working = Task { await owner.step() }
        try await until("the answer of the changes held") { mock.held == 1 }
        XCTAssertEqual(mock.requests, ["outputs 200", "changes since=7 200"])
        // Meanwhile the frame of height 7 arrives, then those of the chain's next blocks: 8 pays the address 40, 9 has
        // nothing of it.
        await owner.received(mock.frame(7, created: [StandInUnshielded.entry(seventh)]))
        await owner.received(mock.block(created: [("40", night)]))
        await owner.received(mock.block())
        var shown = await owner.outcomes(last: 3)
        XCTAssertEqual(shown, [[.waitingForTheWallet], [.waitingForTheWallet], []])
        XCTAssertNil(half.state.height, "nothing applied while the read waits")
        mock.holdingChanges = false
        _ = await working.value
        shown = await owner.outcomes(last: 3)
        XCTAssertEqual(shown, [[.alreadyHeld], [.applied], []])
        XCTAssertEqual(half.state.height, 9)
        XCTAssertEqual(sums(half), ["\(night)=147"])
        var inStep = await owner.unshieldedInStep
        XCTAssertTrue(inStep)
        XCTAssertEqual(mock.requests.count, 2, "no read after it")
        XCTAssertEqual(try stand.reopened().unshielded?.state.outputs.map(\.row.value), ["100", "7", "40"], "the output stored at once")
        try stand.wallet.saveFiles()
        XCTAssertEqual(try stand.reopened().unshielded?.state, half.state)

        // A sync's read, in step: the frames that arrive wait for the sync's end, and are taken when the follower is told.
        mock.holdingChanges = true
        let syncing = Task { try await owner.sync() }
        try await until("the sync's changes held") { mock.held == 1 }
        await owner.received(mock.block(created: [("2", night)]))
        await owner.received(mock.block())
        shown = await owner.outcomes(last: 2)
        XCTAssertEqual(shown, [[.waitingForTheWallet], []])
        mock.holdingChanges = false
        let report = try await syncing.value
        XCTAssertEqual(report.unshielded?.read, UnshieldedRead(kind: "changes", pages: 1, rows: 0, changed: 0, height: 9))
        shown = await owner.outcomes(last: 2)
        XCTAssertEqual(shown, [[.applied], []])
        XCTAssertEqual(half.state.height, 11)
        XCTAssertEqual(sums(half), ["\(night)=149"])
        inStep = await owner.unshieldedInStep
        XCTAssertTrue(inStep)
    }

    /// A read that began before the socket closed and opened again does not put the rows in step: the new connection's
    /// acknowledgement asked for a read of its own, which stays due. The next turn makes it, and the rows are in step.
    func testAReadThatBeganBeforeAReconnectLeavesTheNextReadDue() async throws {
        let stand = try setup()
        let mock = stand.mock
        mock.create(3, 0, "100")
        let (follow, clock) = follower(stand.wallet)
        open(follow, unshielded: .subscribed, at: 7)
        let owner = Owner(follow)
        mock.holdingChanges = true
        let working = Task { await owner.step() }
        try await until("the answer of the changes held") { mock.held == 1 }
        // Meanwhile the socket closes and another opens; its second acknowledgement names the unshielded topic.
        await owner.reconnect(at: 7)
        mock.holdingChanges = false
        _ = await working.value
        XCTAssertEqual(stand.half.state.height, 7, "the read passed")
        var inStep = await owner.unshieldedInStep
        XCTAssertFalse(inStep, "the read began before the reconnect")
        let due = await owner.unshieldedDueAt
        XCTAssertEqual(due, clock.now, "the next read is due at once")
        let asked = await owner.step()
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests, ["outputs 200", "changes since=7 200", "changes since=7 200"])
        inStep = await owner.unshieldedInStep
        XCTAssertTrue(inStep)
    }

    func testAMarkOnAnOutputSurvivesTheReadsAndKeepsItOutOfWhatCanBeSpent() async throws {
        let stand = try setup()
        let (mock, wallet, half) = (stand.mock, stand.wallet, stand.half)
        let a = mock.create(3, 0, "100")
        let b = mock.create(5, 1, "40")
        let c = mock.create(6, 0, "7")
        await wallet.readUnshielded()
        XCTAssertEqual(half.state.outputs.map(\.sentIn), [nil, nil, nil])
        XCTAssertEqual(sums(try stand.view()), ["\(night)=147/147"])
        // Three transfers sent, each spending one output.
        half.state.outputs[0].sentIn = "aa"
        half.state.outputs[1].sentIn = "bb"
        half.state.outputs[2].sentIn = "cc"
        // Pending outputs stay in the balance and are left out of what a transfer can spend.
        XCTAssertEqual(sums(half), ["\(night)=147"])
        XCTAssertEqual(half.spendable(type: night), [])
        XCTAssertEqual(sums(try stand.view()), ["\(night)=147/0"])
        XCTAssertEqual(try stand.view().outputs.map(\.sentIn), ["aa", "bb", "cc"])
        XCTAssertEqual(try wallet.view().json["unshielded"]?["outputs"]?[0]?["sentIn"], .string("aa"))
        // The same row applied again keeps its mark, and changes nothing.
        XCTAssertEqual(half.apply(half.state.outputs.map(\.row)), 0)
        XCTAssertEqual(half.state.outputs.map(\.sentIn), ["aa", "bb", "cc"])
        // Block 8 spends the first transfer's output; the wallet reads the changes: the marks stay, and the spent output
        // leaves the balance.
        mock.block(spent: [a])
        let summary = await wallet.readUnshielded()
        XCTAssertEqual(summary?.read?.kind, "changes")
        XCTAssertEqual(half.state.outputs.map(\.row.spentHeight), [8, nil, nil])
        XCTAssertEqual(half.state.outputs.map(\.sentIn), ["aa", "bb", "cc"])
        XCTAssertEqual(sums(try stand.view()), ["\(night)=47/0"])
        // A mark taken off: the output can be spent again; a spent output never can, marked or not.
        half.state.outputs[1].sentIn = nil
        XCTAssertEqual(half.spendable(type: night).map(\.row.key), [b.key])
        XCTAssertEqual(sums(try stand.view()), ["\(night)=47/40"])
        half.state.outputs[0].sentIn = nil
        XCTAssertEqual(half.spendable(type: night).map(\.row.key), [b.key])
        XCTAssertEqual(half.spendable(type: otherToken), [])
        half.state.outputs[0].sentIn = "aa"
        // A mark survives a read of every output again, after the height was dropped.
        half.state.height = nil
        let whole = await wallet.readUnshielded()
        XCTAssertEqual(whole?.read?.kind, "outputs")
        XCTAssertEqual(half.state.outputs.map(\.row.key), [a.key, b.key, c.key])
        XCTAssertEqual(half.state.outputs.map(\.sentIn), ["aa", nil, "cc"])
        XCTAssertEqual(half.state.height, 8)
        // The marks are stored with the rows.
        XCTAssertEqual(try stand.reopened().unshielded?.state.outputs.map(\.sentIn), ["aa", nil, "cc"])
        // A frame that spends a marked output keeps the mark too.
        let (follow, _) = await following(stand)
        follow.received(mock.block(created: [("3", night)], spent: [c]))
        XCTAssertEqual(outcomes(follow), [.applied])
        XCTAssertEqual(half.state.outputs.map(\.sentIn), ["aa", nil, "cc", nil])
        XCTAssertEqual(half.state.outputs.map(\.row.spentHeight), [8, nil, 9, nil])
        XCTAssertEqual(sums(try stand.view()), ["\(night)=43/43"])
        XCTAssertEqual(try stand.reopened().unshielded?.state.outputs.map(\.sentIn), ["aa", nil, "cc", nil])
    }

    func testAServerWithoutTheModuleIsNotAnErrorAndTheShieldedHalfSyncsAndFollowsAsBefore() async throws {
        let stand = try setup()
        let (mock, wallet, half, module) = (stand.mock, stand.wallet, stand.half, stand.module)
        mock.served = false
        let report = try await wallet.sync()
        // The sync passed: the missing module is the unshielded part's own state, not the sync's error.
        XCTAssertNil(report.error)
        XCTAssertEqual(report.unshielded, UnshieldedSummary(served: false))
        XCTAssertEqual(report.json["unshielded"], try JSON.value(#"{"served":false}"#))
        var view = try stand.view()
        XCTAssertEqual(view.served, false)
        XCTAssertNil(view.problem)
        XCTAssertNil(view.height)
        XCTAssertEqual(view.outputs.count, 0)
        XCTAssertEqual(sums(view), [])
        XCTAssertEqual(try wallet.view().shieldedHeight, 7)
        XCTAssertEqual(wallet.served.shielded, true)
        XCTAssertNotNil(report.shielded)
        XCTAssertEqual(mock.requests, ["outputs 404"])
        // An update does not ask the routes again.
        await wallet.update(readFiles: true)
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertNil(wallet.lastUpdate?.unshielded)
        XCTAssertEqual(mock.requests, ["outputs 404"])
        // The socket: the files' topic is held, and the unshielded topic is not asked for: a server whose routes answered
        // that it does not serve the module is not sent the address. The routes are not asked again by updates or on a
        // timer.
        let (follow, clock) = follower(wallet)
        let sent = open(follow, unshielded: .none, at: 7)
        XCTAssertEqual(sent, [shieldedSubscription])
        XCTAssertFalse(sent.contains { $0.contains(mock.address) })
        XCTAssertEqual(follow.socketView.state, .connected)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .none)
        XCTAssertEqual(follow.socketView.log.last?.type, "subscribed")
        XCTAssertTrue(follow.inStep)
        XCTAssertEqual(follow.status.gaps, 0)
        await step(follow)
        XCTAssertTrue(mock.requests.allSatisfy { $0 == "outputs 404" }, mock.requests.joined(separator: ", "))
        // At most one request more, at the refusal; none after it.
        let asked = mock.requests.count
        XCTAssertLessThanOrEqual(asked, 2)
        XCTAssertNil(follow.unshieldedDueAt)
        for _ in 0..<5 {
            clock.now += 60
            let again = await step(follow)
            XCTAssertFalse(again)
        }
        follow.holdFrames()
        await wallet.update(readFiles: true)
        follow.releaseFrames()
        clock.now += 60
        await step(follow)
        XCTAssertEqual(mock.requests.count, asked, "no polling of the routes of a module the server does not serve")
        view = try stand.view()
        XCTAssertEqual(view.served, false)
        XCTAssertEqual(view.topic, .none)
        XCTAssertFalse(view.inStep)
        XCTAssertNil(view.problem)
        // A frame of the files' topic is still followed, with no request.
        module.height = 8
        let before = module.count
        follow.received(#"{"type":"height","height":"8","messages":[\#(shieldedMessage(8))]}"#)
        XCTAssertEqual(follow.status.frames, 1)
        XCTAssertEqual(outcomes(follow), [.applied])
        XCTAssertEqual(wallet.filesAt.shielded, 8)
        XCTAssertEqual(follow.status.gaps, 0)
        let more = await step(follow)
        XCTAssertFalse(more)
        XCTAssertEqual(module.count, before)
        XCTAssertEqual(mock.requests.count, asked)
        // The next sync asks once more: a server that gains the module is found then.
        mock.served = true
        mock.create(3, 0, "5")
        follow.syncStarted()
        let next = try await wallet.sync()
        follow.synced()
        XCTAssertNil(next.error)
        XCTAssertEqual(next.unshielded?.served, true)
        XCTAssertEqual(next.unshielded?.read?.kind, "outputs")
        XCTAssertEqual(sums(try stand.view()), ["\(night)=5/5"])
        XCTAssertEqual(half.served, true)
    }

    /// The same through the follower's loop and a stand-in socket: after a sync found the module not served, the socket
    /// sends the files' subscription alone; a later sync that finds it served sends the unshielded subscription, with the
    /// address, on the open socket then, and once it is acknowledged the rows are read and in step.
    func testTheUnshieldedSubscriptionGoesOutOnTheOpenSocketOnceASyncFindsTheModuleServed() async throws {
        let stand = try setup()
        let (mock, wallet) = (stand.mock, stand.wallet)
        mock.served = false
        let first = try await wallet.sync()
        XCTAssertEqual(first.unshielded, UnshieldedSummary(served: false))
        let owner = Owner(wallet.follow())
        let loop = Task { await owner.run(tailReadSeconds: 0.1) }
        try await until("a socket") { await owner.socket(0) != nil }
        let opened = await owner.socket(0)
        let socket = try XCTUnwrap(opened)
        socket.feed.yield(.opened)
        socket.feed.yield(.message(#"{"type":"subscribed","topics":["shielded.generations"],"height":"7"}"#))
        try await until("connected") { await owner.view.state == .connected }
        var sent = await owner.sent(0)
        XCTAssertEqual(sent, [#"{"type":"subscribe","topics":["shielded.generations"]}"#])
        // The server gains the module; the owner's next sync finds it.
        mock.served = true
        mock.create(3, 0, "5")
        let next = try await owner.sync()
        XCTAssertEqual(next.unshielded?.served, true)
        sent = await owner.sent(0)
        XCTAssertEqual(sent, [
            #"{"type":"subscribe","topics":["shielded.generations"]}"#,
            #"{"type":"subscribe","topics":{"unshielded.changes":{"address":["mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"]}}}"#,
        ])
        socket.feed.yield(.message(#"{"type":"subscribed","topics":["shielded.generations","unshielded.changes"],"height":"7"}"#))
        try await until("the rows in step") { await owner.unshieldedInStep }
        XCTAssertEqual(mock.requests, ["outputs 404", "outputs 200", "changes since=7 200", "changes since=7 200"])
        await owner.stop()
        await loop.value
    }

    /// A `404` from a module that answers the read of the server's height is that half's error, and the module stays
    /// served: only a module whose file route answers `404` too is left out with no error.
    func testANotFoundFromAServedModuleIsItsHalfsErrorAndTheModuleStaysServed() async throws {
        let stand = try setup()
        stand.shielded.missing = "/manifest"
        let report = try await stand.wallet.sync()
        let error = try XCTUnwrap(report.error, "the shielded half failed")
        XCTAssertTrue(error.contains("404"), error)
        XCTAssertNotEqual(stand.wallet.served.shielded, false)
        XCTAssertNotEqual(try stand.wallet.view().served.shielded, false)
        // The unshielded rows were read all the same.
        XCTAssertEqual(report.unshielded?.served, true)
        XCTAssertNil(report.unshielded?.error)
        // The route answers again: the next sync passes.
        stand.shielded.missing = nil
        let again = try await stand.wallet.sync()
        XCTAssertNil(again.error, again.error ?? "")
        XCTAssertEqual(stand.wallet.served.shielded, true)
    }

    /// A sync asks again for a module an earlier sync found served: a server that dropped `mod-dust` answers `404` to the
    /// Dust half's requests and to the read of its height, and the sync notes the module not served, with no error; the
    /// shielded half and the unshielded read pass. An update leaves the module served: the `404` is its error.
    func testASyncNotesAModuleTheServerDroppedAsNotServedWithNoError() async throws {
        let stand = try setup(dust: true)
        let (mock, wallet) = (stand.mock, stand.wallet)
        XCTAssertNotNil(wallet.dust)
        mock.create(3, 0, "100")
        // Both modules served, as an earlier sync leaves it (held in memory only); every path under `/dust/` answers
        // `404` now, as a server without `mod-dust` does.
        wallet.served = (true, true)
        await wallet.update(readFiles: true)
        let failed = try XCTUnwrap(wallet.lastUpdate?.error)
        XCTAssertTrue(failed.hasPrefix("Dust: ") && failed.contains("404"), failed)
        XCTAssertEqual(wallet.served.dust, true)
        let report = try await wallet.sync()
        XCTAssertNil(report.error, report.error ?? "")
        XCTAssertEqual(wallet.served.dust, false)
        XCTAssertEqual(wallet.served.shielded, true)
        XCTAssertNotNil(report.shielded)
        XCTAssertNil(report.dust)
        XCTAssertEqual(report.unshielded?.served, true)
        XCTAssertNil(report.unshielded?.error)
        XCTAssertTrue(report.log.contains("dust: the server does not serve mod-dust (404)"), report.log.joined(separator: "\n"))
        XCTAssertEqual(mock.others.filter { $0.hasPrefix("/dust/") }.last, "/dust/file/spends", "the read of its height, after the pass's 404")
        // The next update asks nothing of the module.
        let asked = mock.others.count
        await wallet.update(readFiles: true)
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertFalse(mock.others[asked...].contains { $0.hasPrefix("/dust/") })
    }

    func testAServerThatServesTheUnshieldedModuleOnlyIsSyncedAndFollowedForItAlone() async throws {
        // Every path but the unshielded routes answers `404`, as a server without `mod-shielded` and `mod-dust` does.
        let mock = StandInUnshielded(address: followAddress, height: 7)
        var options = WalletOptions()
        options.unshielded = true
        options.sync.heightAheadSeconds = 0.02
        let storage = MemoryStorage()
        let wallet = try Wallet.open(server: "http://stand-in", secret: followPhrase, options: options, storage: storage, transport: mock,
                                     scanner: CoreScanner(threads: 2))
        XCTAssertNotNil(wallet.dust)
        let half = try XCTUnwrap(wallet.unshielded)
        mock.create(3, 0, "5")
        let report = try await wallet.sync()
        // Not an error: the two modules are not served, and the unshielded rows were read.
        XCTAssertNil(report.error)
        XCTAssertEqual(wallet.served.shielded, false)
        XCTAssertEqual(wallet.served.dust, false)
        XCTAssertNil(report.shielded)
        XCTAssertNil(report.dust)
        XCTAssertEqual(report.unshielded, UnshieldedSummary(served: true, read: UnshieldedRead(kind: "outputs", pages: 2, rows: 1, changed: 1, height: 7)))
        XCTAssertEqual(mock.others, ["/shielded/file/commitments", "/dust/file/spends"])
        XCTAssertEqual(report.phases.first { $0.phase == "height" }?.note, "the server serves neither mod-shielded nor mod-dust: no file is read")
        var view = try wallet.view()
        XCTAssertEqual(view.served.shielded, false)
        XCTAssertEqual(view.served.dust, false)
        XCTAssertEqual(view.json["served"], try JSON.value(#"{"shielded":false,"dust":false}"#))
        XCTAssertEqual(sums(try XCTUnwrap(view.unshielded)), ["\(night)=5/5"])
        XCTAssertFalse(view.feeReady, "no Dust pays a fee")
        XCTAssertNil(view.shieldedHeight)
        // An update asks neither module again, and reads the changes.
        await wallet.update(readFiles: true)
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertEqual(wallet.lastUpdate?.unshielded?.read, UnshieldedRead(kind: "changes", pages: 1, rows: 0, changed: 0, height: 7))
        XCTAssertEqual(mock.others.count, 2)
        // The socket: no subscription to the files' topics, the unshielded topic only; the open socket is the connection.
        let (follow, clock) = follower(wallet)
        follow.connecting()
        XCTAssertEqual(follow.opened(), [
            #"{"type":"subscribe","topics":{"unshielded.changes":{"address":["mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"]}}}"#,
        ])
        XCTAssertEqual(follow.socketView.state, .connected)
        XCTAssertTrue(follow.status.connected)
        XCTAssertTrue(follow.inStep, "a module not served holds no file out of step")
        XCTAssertTrue(follow.status.inStep)
        XCTAssertNil(follow.dueAt)
        var asked = await step(follow)
        XCTAssertFalse(asked)
        follow.received(#"{"type":"subscribed","topics":["unshielded.changes"],"height":"7"}"#)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .subscribed)
        XCTAssertEqual(follow.socketView.topics, ["unshielded.changes"])
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests.last, "changes since=7 200")
        XCTAssertTrue(follow.unshieldedInStep)
        XCTAssertTrue(follow.inStep)
        XCTAssertEqual(follow.status.gaps, 0)
        // A frame of the next height that pays the address is applied with no request.
        let before = mock.requests.count
        follow.received(mock.block(created: [("2", night)]))
        XCTAssertEqual(outcomes(follow), [.applied])
        XCTAssertEqual(half.state.height, 8)
        follow.received(mock.block())
        XCTAssertEqual(half.state.height, 9)
        clock.now += 100
        asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(mock.requests.count, before)
        view = try wallet.view()
        XCTAssertEqual(sums(try XCTUnwrap(view.unshielded)), ["\(night)=7/7"])
        XCTAssertEqual(view.unshielded?.inStep, true)
        XCTAssertEqual(view.following?.connected, true)
        XCTAssertEqual(view.following?.inStep, true)
        XCTAssertEqual(mock.others.count, 2, "neither module was asked again")
        // The rows the frames brought are what the next session loads.
        try wallet.saveFiles()
        let again = try Wallet.open(server: "http://stand-in", secret: followPhrase, options: options, storage: storage, transport: mock)
        XCTAssertEqual(again.unshielded?.state, half.state)
        XCTAssertEqual(again.unshielded?.state.height, 9)
    }

    func testRoutesServedAndTheTopicRefusedTheChangesAreReadAtOnceThenAboutEveryTailReadInterval() async throws {
        let stand = try setup()
        let (mock, half) = (stand.mock, stand.half)
        mock.create(3, 0, "100")
        let (follow, clock) = follower(stand.wallet, tailReadSeconds: 5)
        open(follow, unshielded: .refused, at: 7)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .refused)
        XCTAssertEqual(follow.unshieldedDueAt, clock.now, "read at once")
        var asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests, ["outputs 200", "changes since=7 200"])
        var view = try stand.view()
        XCTAssertEqual(view.served, true)
        XCTAssertEqual(view.topic, .refused)
        XCTAssertFalse(view.inStep, "no frame keeps the rows current")
        XCTAssertEqual(view.height, 7)
        XCTAssertEqual(follow.unshieldedDueAt, clock.now + 5)
        // No frame is delivered: the block is found by the next read of the route, an interval later.
        mock.block(created: [("11", night)])
        clock.now += 4.9
        asked = await step(follow)
        XCTAssertFalse(asked, "not before the interval")
        XCTAssertEqual(half.state.height, 7)
        clock.now += 0.2
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests.last, "changes since=7 200")
        XCTAssertEqual(mock.requests.count, 3)
        XCTAssertEqual(half.state.height, 8)
        XCTAssertEqual(sums(try stand.view()), ["\(night)=111/111"])
        XCTAssertEqual(follow.unshieldedDueAt, clock.now + 5)
        // And so on, an interval after each read; never every output again.
        for round in 0..<3 {
            asked = await step(follow)
            XCTAssertFalse(asked)
            clock.now += 5
            asked = await step(follow)
            XCTAssertTrue(asked)
            XCTAssertEqual(mock.requests.count, 4 + round)
            XCTAssertEqual(mock.requests.last, "changes since=8 200")
        }
        XCTAssertEqual(mock.requests.filter { $0.hasPrefix("outputs") }.count, 1)
        XCTAssertEqual(stand.module.count, 0, "the files are in step: nothing of the shielded module is asked")
        view = try stand.view()
        XCTAssertEqual(view.topic, .refused)
        XCTAssertFalse(view.inStep)
        // A frame of the socket brings nothing of a topic the server refused: the height is the routes'.
        follow.received(mock.block(created: [("1", night)]))
        XCTAssertEqual(half.state.height, 8)
        // Stopped: no read is due.
        stand.wallet.stopFollowing()
        XCTAssertNil(follow.unshieldedDueAt)
        clock.now += 100
        asked = await step(follow)
        XCTAssertFalse(asked)
    }

    /// The same through the follower's own loop and a stand-in socket: both subscriptions go out when the socket opens,
    /// and with the topic refused the owner is asked for a read of the changes about every interval.
    func testTheLoopSendsBothSubscriptionsAndAsksForTheChangesWhileTheTopicIsRefused() async throws {
        let stand = try setup()
        let mock = stand.mock
        mock.create(3, 0, "100")
        let follow = stand.wallet.follow()
        let owner = TopicTests.TopicOwner(stand.wallet, follow)
        let loop = Task { await owner.run(tailReadSeconds: 0.1) }
        try await until("a socket") { await owner.socket(0) != nil }
        let opened = await owner.socket(0)
        let socket = try XCTUnwrap(opened)
        socket.feed.yield(.opened)
        try await until("both subscriptions sent") { await owner.sent(0).count == 2 }
        let sent = await owner.sent(0)
        XCTAssertEqual(sent, [
            #"{"type":"subscribe","topics":["shielded.generations"]}"#,
            #"{"type":"subscribe","topics":{"unshielded.changes":{"address":["mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"]}}}"#,
        ])
        socket.feed.yield(.message(#"{"type":"subscribed","topics":["shielded.generations"],"height":"7"}"#))
        socket.feed.yield(.message(#"{"type":"error","error":{"code":"not-found","message":"no topic is named unshielded.changes"}}"#))
        try await until("the topic refused") { await owner.view.unshieldedTopic == .refused }
        try await until("the first read") { await owner.view.unshieldedHeight == 7 }
        XCTAssertEqual(Array(mock.requests.prefix(2)), ["outputs 200", "changes since=7 200"])
        // No frame is delivered: the block is found by a later read of the route.
        mock.block(created: [("11", night)])
        try await until("the block read by the route") { await owner.view.unshieldedHeight == 8 }
        let reads = mock.requests.count
        try await until("two more reads") { mock.requests.count >= reads + 2 }
        // An interval after each read: never more than a read every tenth of a second.
        let started = mock.requests.count
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertLessThanOrEqual(mock.requests.count - started, 4)
        await owner.stop()
        await loop.value
        XCTAssertEqual(mock.requests.filter { $0.hasPrefix("outputs") }.count, 1)
        XCTAssertTrue(mock.requests.dropFirst().allSatisfy { $0.hasPrefix("changes since=") && $0.hasSuffix(" 200") }, mock.requests.joined(separator: ", "))
        XCTAssertEqual(stand.module.count, 0)
        let state = await owner.view.state
        XCTAssertEqual(state, .stopped)
    }

    func testARefusalThatNamesTheTopicIsTheTopicsAlsoBeforeTheFilesAcknowledgement() async throws {
        let stand = try setup()
        stand.mock.create(3, 0, "100")
        let (follow, _) = follower(stand.wallet)
        follow.connecting()
        XCTAssertEqual(follow.opened().count, 2)
        // A refusal that names another topic, before any acknowledgement, is not the unshielded topic's.
        follow.received(#"{"type":"error","error":{"code":"not-found","message":"no topic is named dust.generations"}}"#)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .none)
        XCTAssertNil(follow.unshieldedDueAt)
        follow.received(#"{"type":"error","error":{"code":"internal","message":""}}"#)
        follow.received(#"{"type":"error"}"#)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .none)
        var asked = await step(follow)
        XCTAssertFalse(asked)
        XCTAssertEqual(stand.mock.requests, [])
        // The server's refusal of the topic, in its words, ahead of the files' acknowledgement.
        follow.received(#"{"type":"error","error":{"code":"not-found","message":"no topic is named unshielded.changes"}}"#)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .refused)
        XCTAssertEqual(follow.socketView.state, .connecting, "the files' topics are not acknowledged yet")
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(stand.mock.requests, ["outputs 200", "changes since=7 200"])
        XCTAssertEqual(try stand.view().served, true)
        // The files' acknowledgement that follows is the first: connected, in step.
        follow.received(#"{"type":"subscribed","topics":["shielded.generations"],"height":"7"}"#)
        XCTAssertEqual(follow.socketView.state, .connected)
        XCTAssertEqual(stand.wallet.filesAt.shielded, 7)
        XCTAssertEqual(follow.socketView.unshieldedTopic, .refused)

        // After the files' acknowledgement, a refusal is the unshielded topic's whatever it names: it is the answer to
        // the one subscription not answered yet.
        let other = try setup()
        let (second, _) = follower(other.wallet)
        open(second, unshielded: .none, at: 7)
        XCTAssertEqual(second.socketView.unshieldedTopic, .none)
        second.received(#"{"type":"error","error":{"code":"invalid-request","message":"topic filters are not supported"}}"#)
        XCTAssertEqual(second.socketView.unshieldedTopic, .refused)
        // A wallet that sent no such subscription takes no refusal as its.
        let off = try setup(unshielded: false)
        let third = off.wallet.follow()
        third.connecting()
        _ = third.opened()
        third.received(#"{"type":"subscribed","topics":["shielded.generations"],"height":"7"}"#)
        third.received(#"{"type":"error","error":{"code":"not-found","message":"no topic is named unshielded.changes"}}"#)
        XCTAssertEqual(third.socketView.unshieldedTopic, .none)
        XCTAssertNil(third.unshieldedDueAt)
    }

    func testAFailureOfTheUnshieldedReadStaysOutOfTheSyncsErrorAndLeavesTheEarlierRows() async throws {
        let stand = try setup()
        let (mock, wallet, half) = (stand.mock, stand.wallet, stand.half)
        mock.create(3, 0, "100")
        mock.failAt = 1
        var report = try await wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertNotNil(report.shielded, "the shielded half passed")
        XCTAssertNotNil(report.unshielded)
        XCTAssertNil(report.unshielded?.served, "not known: the read failed before it was")
        XCTAssertNil(report.unshielded?.read)
        XCTAssertTrue(report.unshielded?.error?.contains("a failure of the test") == true, report.unshielded?.error ?? "no error")
        XCTAssertEqual(report.json["unshielded"]?.keys, ["served", "error"])
        XCTAssertEqual(report.json["unshielded"]?["served"], .null)
        var view = try stand.view()
        XCTAssertNil(view.served)
        XCTAssertTrue(view.problem?.contains("a failure of the test") == true, view.problem ?? "no problem")
        XCTAssertEqual(view.outputs.count, 0)
        XCTAssertNil(view.height)
        mock.failAt = nil
        report = try await wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertEqual(report.unshielded?.served, true)
        XCTAssertNil(report.unshielded?.error)
        XCTAssertNil(try stand.view().problem)
        XCTAssertEqual(sums(try stand.view()), ["\(night)=100/100"])
        let before = half.state

        // A `500` at a later sync: the earlier rows stay, in memory and in the record; the module is known to be served.
        mock.block(created: [("5", night)])
        mock.failing = true
        report = try await wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertEqual(report.unshielded?.served, true)
        XCTAssertNil(report.unshielded?.read)
        XCTAssertTrue(report.unshielded?.error?.contains("500 internal: unshielded/changes: a failure of the test") == true, report.unshielded?.error ?? "")
        XCTAssertEqual(half.state, before)
        XCTAssertEqual(try stand.reopened().unshielded?.state, before)
        view = try stand.view()
        XCTAssertEqual(view.served, true)
        XCTAssertEqual(view.problem, report.unshielded?.error)
        XCTAssertEqual(view.height, 7)
        XCTAssertEqual(sums(view), ["\(night)=100/100"])
        XCTAssertEqual(try wallet.view().json["unshielded"]?["problem"], .string(try XCTUnwrap(report.unshielded?.error)))
        // An answer the wallet cannot read: the same.
        mock.failing = false
        mock.body = "{}"
        report = try await wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertTrue(report.unshielded?.error?.contains("the answer is not { height, hash, outputs, nextCursor }") == true, report.unshielded?.error ?? "")
        XCTAssertEqual(half.state, before)
        XCTAssertNotNil(try stand.view().problem)
        // An update's failure is in its report's own part too.
        await wallet.update(readFiles: true)
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertNotNil(wallet.lastUpdate?.unshielded?.error)
        XCTAssertEqual(half.state, before)

        // A failure of the shielded half is the sync's error and does not stop the unshielded read.
        mock.body = nil
        stand.shielded.failing = true
        report = try await wallet.sync()
        XCTAssertTrue(report.error?.contains("a failure of the shielded stand-in") == true, report.error ?? "no error")
        XCTAssertEqual(report.unshielded, UnshieldedSummary(served: true, read: UnshieldedRead(kind: "changes", pages: 1, rows: 1, changed: 1, height: 8)))
        XCTAssertNil(try stand.view().problem)
        XCTAssertEqual(sums(try stand.view()), ["\(night)=105/105"])
        XCTAssertEqual(try stand.reopened().unshielded?.state, half.state)
        XCTAssertEqual(half.state.height, 8)
    }

    func testAFollowersReadThatFailsIsTriedAgainAnIntervalLater() async throws {
        let stand = try setup()
        let (mock, half) = (stand.mock, stand.half)
        mock.create(3, 0, "100")
        let (follow, clock) = follower(stand.wallet, tailReadSeconds: 5)
        open(follow, unshielded: .subscribed, at: 7)
        mock.failing = true
        var asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests, ["outputs 500"])
        XCTAssertNotNil(try stand.view().problem)
        XCTAssertFalse(follow.unshieldedInStep)
        XCTAssertEqual(follow.unshieldedDueAt, clock.now + 5)
        asked = await step(follow)
        XCTAssertFalse(asked)
        mock.failing = false
        clock.now += 5
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertEqual(mock.requests, ["outputs 500", "outputs 200", "changes since=7 200"])
        XCTAssertNil(try stand.view().problem)
        XCTAssertTrue(follow.unshieldedInStep)
        XCTAssertNil(follow.unshieldedDueAt)
        XCTAssertEqual(half.state.height, 7)
    }

    /// A sync's read that fails while the frames keep the rows in step is tried again an interval later too: the reason
    /// it shows goes once a read passes, with no sync asked for.
    func testASyncsReadThatFailsWhileInStepIsTriedAgainAnIntervalLater() async throws {
        let stand = try setup()
        let (mock, wallet) = (stand.mock, stand.wallet)
        mock.create(3, 0, "100")
        let (follow, clock) = await following(stand)
        XCTAssertTrue(follow.unshieldedInStep)
        let before = mock.requests.count
        mock.failing = true
        follow.syncStarted()
        let report = try await wallet.sync()
        follow.synced()
        XCTAssertNil(report.error)
        XCTAssertNotNil(report.unshielded?.error)
        XCTAssertNotNil(try stand.view().problem)
        XCTAssertFalse(follow.unshieldedInStep)
        XCTAssertEqual(follow.unshieldedDueAt, clock.now + follow.tailReadSeconds)
        var asked = await step(follow)
        XCTAssertFalse(asked, "not before its interval")
        mock.failing = false
        clock.now += follow.tailReadSeconds
        asked = await step(follow)
        XCTAssertTrue(asked)
        XCTAssertNil(try stand.view().problem)
        XCTAssertTrue(follow.unshieldedInStep)
        XCTAssertEqual(mock.requests.count, before + 2, "the sync's read that failed, and the one after it")
    }

    // MARK: - what is stored

    /// The store the wallet at `70365fb` left (`RouteNamesTests`): its record was written before the wallet read
    /// unshielded tokens, and has no such member.
    private func savedBefore() throws -> MemoryStorage {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/state-before-route-names.json")
        let json = try JSON.value(String(decoding: try Data(contentsOf: url), as: UTF8.self))
        let storage = MemoryStorage()
        for (key, value) in try XCTUnwrap(json["values"]?.members) { try storage.write(key, Data(try hexBytes(value))) }
        return storage
    }

    func testTheRowsSavedByOneWalletAreLoadedByTheNext() async throws {
        let stand = try setup()
        let (mock, wallet, half) = (stand.mock, stand.wallet, stand.half)
        mock.create(3, 0, "100")
        let b = mock.create(5, 1, "40")
        mock.spend(b, 6, 0)
        let report = try await wallet.sync()
        XCTAssertNil(report.error)
        // Stored as a member of the wallet's record, beside the shielded half's.
        let record = try WalletStateFile(storage: stand.storage, key: "\(wallet.storagePrefix)/wallet.plist").record
        XCTAssertEqual(record.unshielded, half.state)
        XCTAssertEqual(record.unshielded?.format, 1)
        XCTAssertEqual(record.unshielded?.address, "mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h")
        XCTAssertNotNil(record.shielded)
        XCTAssertFalse(try stand.storage.keys(prefix: "").contains { $0.contains("unshielded") }, "no key of its own")
        // The next session's wallet holds them with no request; whether the module is served is asked again.
        let asked = mock.requests.count
        let next = try stand.reopened()
        XCTAssertEqual(next.unshielded?.state, half.state)
        XCTAssertEqual(mock.requests.count, asked)
        let view = try XCTUnwrap(try next.view().unshielded)
        XCTAssertEqual(view.height, 7)
        XCTAssertNil(view.served)
        XCTAssertNil(view.lastRead)
        XCTAssertEqual(sums(view), ["\(night)=100/100"])
        XCTAssertEqual(view.outputs.map(\.spent), [false, true])
        // Its first read is of the changes since the height stored.
        mock.block(created: [("5", night)])
        let summary = await next.readUnshielded()
        XCTAssertEqual(summary, UnshieldedSummary(served: true, read: UnshieldedRead(kind: "changes", pages: 1, rows: 1, changed: 1, height: 8)))
        XCTAssertEqual(mock.requests.last, "changes since=7 200")

        // The height the frames moved the rows to: rows a frame changed are stored at once, a height with no change of
        // the address within 30 seconds, at a save of the files, and at a stop.
        let (follow, clock) = follower(next)
        open(follow, unshielded: .subscribed, at: 8)
        await step(follow)
        XCTAssertTrue(follow.unshieldedInStep)
        follow.received(mock.block(created: [("9", night)]))
        XCTAssertEqual(try stand.reopened().unshielded?.state.height, 9)
        XCTAssertEqual(try stand.reopened().unshielded?.state, next.unshielded?.state)
        follow.received(mock.block())
        XCTAssertEqual(next.unshielded?.state.height, 10)
        XCTAssertEqual(try stand.reopened().unshielded?.state.height, 9, "not yet")
        clock.now += 29
        _ = follow.tick {}
        XCTAssertEqual(try stand.reopened().unshielded?.state.height, 9, "not before 30 seconds")
        clock.now += 2
        _ = follow.tick {}
        XCTAssertEqual(try stand.reopened().unshielded?.state.height, 10)
        XCTAssertEqual(try stand.reopened().unshielded?.state.hash, mock.hash(10))
        follow.received(mock.block())
        XCTAssertEqual(try stand.reopened().unshielded?.state.height, 10)
        try next.saveFiles()
        XCTAssertEqual(try stand.reopened().unshielded?.state.height, 11)
        follow.received(mock.block())
        next.stopFollowing()
        XCTAssertEqual(try stand.reopened().unshielded?.state.height, 12)
        XCTAssertEqual(try stand.reopened().unshielded?.state, next.unshielded?.state)

        // A stored state of another address counts as none: the same wallet opened on another network.
        let preview = try stand.reopened(network: "preview")
        XCTAssertEqual(preview.unshielded?.address, "mn_addr_preview19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq8xczf2")
        XCTAssertEqual(preview.unshielded?.state.outputs, [])
        XCTAssertNil(preview.unshielded?.state.height)
        XCTAssertEqual(preview.unshielded?.state.address, preview.unshielded?.address)
        // And one of another format.
        let file = try WalletStateFile(storage: stand.storage, key: "\(wallet.storagePrefix)/wallet.plist")
        let kept = try XCTUnwrap(file.record.unshielded)
        try file.update { $0.unshielded?.format = 2 }
        let other = try stand.reopened()
        XCTAssertEqual(other.unshielded?.state.outputs, [])
        XCTAssertNil(other.unshielded?.state.height)
        XCTAssertEqual(other.unshielded?.state.format, 1)
        try file.update { $0.unshielded = kept }
        XCTAssertEqual(try stand.reopened().unshielded?.state, kept)

        // Forgetting the synced data drops the rows, in memory and in the store.
        let last = try stand.reopened()
        try last.forget()
        XCTAssertEqual(last.unshielded?.state.outputs, [])
        XCTAssertNil(last.unshielded?.state.height)
        XCTAssertNil(try stand.storage.read("\(wallet.storagePrefix)/wallet.plist"))
        XCTAssertEqual(try stand.reopened().unshielded?.state.outputs, [])
        XCTAssertNil(try stand.reopened().unshielded?.state.height)
        XCTAssertNil(try XCTUnwrap(try last.view().unshielded).height)
        // The next read is of every output again.
        let whole = await last.readUnshielded()
        XCTAssertEqual(whole?.read?.kind, "outputs")
        XCTAssertEqual(last.unshielded?.state.height, 12)
    }

    func testARecordWrittenBeforeTheUnshieldedPartOpensAndSyncs() async throws {
        let storage = try savedBefore()
        let keysBefore = try storage.keys(prefix: "")
        let stand = try setup(storage: storage, held: false)
        let (mock, wallet) = (stand.mock, stand.wallet)
        XCTAssertTrue(keysBefore.allSatisfy { $0.hasPrefix("\(wallet.storagePrefix)/") }, "the keys are the ones this wallet reads: \(keysBefore)")
        let file = try WalletStateFile(storage: storage, key: "\(wallet.storagePrefix)/wallet.plist")
        XCTAssertNil(file.record.unshielded, "written without the member")
        XCTAssertNotNil(file.record.shielded)
        // Opened: the shielded half as it was saved, the unshielded part with nothing read yet.
        XCTAssertEqual(wallet.shielded.state.filesHeight, 5)
        XCTAssertEqual(wallet.shielded.state.coins.map(\.spentEntries), [[7]])
        let half = try XCTUnwrap(wallet.unshielded)
        XCTAssertNil(half.state.height)
        XCTAssertEqual(half.state.outputs, [])
        XCTAssertEqual(mock.requests, [])
        XCTAssertNil(try stand.view().height)
        // A sync goes on from the files saved and reads the rows.
        mock.create(3, 0, "100")
        let report = try await wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertEqual(report.kind, "incremental")
        XCTAssertEqual(report.unshielded, UnshieldedSummary(served: true, read: UnshieldedRead(kind: "outputs", pages: 2, rows: 1, changed: 1, height: 7)))
        XCTAssertEqual(wallet.shielded.state.filesHeight, 7)
        XCTAssertEqual(wallet.shielded.commitments, stand.module.file("commitments", at: 7))
        XCTAssertEqual(wallet.shielded.state.coins.map(\.spentEntries), [[7]])
        // The record now holds both; the next session loads both.
        let record = try WalletStateFile(storage: storage, key: "\(wallet.storagePrefix)/wallet.plist").record
        XCTAssertEqual(record.unshielded, half.state)
        XCTAssertEqual(record.shielded?.filesHeight, 7)
        let next = try stand.reopened()
        XCTAssertEqual(next.unshielded?.state, half.state)
        XCTAssertEqual(next.shielded.state.filesHeight, 7)
        // A wallet not opened to read them leaves the record's member as it is.
        let off = try setup(storage: storage, unshielded: false, held: false)
        XCTAssertNil(off.wallet.unshielded)
        let again = try await off.wallet.sync()
        XCTAssertNil(again.error)
        XCTAssertEqual(try WalletStateFile(storage: storage, key: "\(wallet.storagePrefix)/wallet.plist").record.unshielded, half.state)
    }

    func testASaveThatFailsDuringAReadLeavesTheRowsTheHeightAndTheMarksAndIsTheReadsFailure() async throws {
        let storage = FailingStorage()
        let stand = try setup(storage: storage)
        let (mock, wallet, half) = (stand.mock, stand.wallet, stand.half)
        let a = mock.create(3, 0, "100")
        mock.create(5, 1, "40")
        // A first read whose rows cannot be saved keeps nothing.
        storage.failingSuffix = "/wallet.plist"
        var summary = await wallet.readUnshielded()
        XCTAssertEqual(mock.requests, ["outputs 200", "changes since=7 200"], "every page came")
        XCTAssertNil(summary?.read)
        XCTAssertTrue(summary?.error?.contains("the store is full") == true, summary?.error ?? "no error")
        XCTAssertNil(half.state.height)
        XCTAssertEqual(half.state.outputs, [])
        XCTAssertNil(half.lastRead)
        XCTAssertTrue(try stand.view().problem?.contains("the store is full") == true)
        XCTAssertNil(try storage.read("\(wallet.storagePrefix)/wallet.plist"))
        XCTAssertNil(try stand.reopened().unshielded?.state.height)
        // Saved, with a mark.
        storage.failingSuffix = nil
        summary = await wallet.readUnshielded()
        XCTAssertEqual(summary?.read?.kind, "outputs")
        XCTAssertNil(try stand.view().problem)
        half.state.outputs[1].sentIn = "bb"
        try half.save()
        let before = half.state
        let lastRead = half.lastRead?.read
        XCTAssertEqual(before.height, 7)
        // The chain moves; the read of the changes comes whole and its save fails: the rows, the height and the marks are
        // as before the read, in memory and in the store, and the failure is the read's.
        mock.block(created: [("5", night)], spent: [a])
        storage.failingSuffix = "/wallet.plist"
        summary = await wallet.readUnshielded()
        XCTAssertEqual(mock.requests.last, "changes since=7 200")
        XCTAssertEqual(summary?.served, true)
        XCTAssertNil(summary?.read)
        XCTAssertTrue(summary?.error?.contains("the store is full") == true, summary?.error ?? "no error")
        XCTAssertEqual(half.state, before)
        XCTAssertEqual(half.state.outputs.map(\.sentIn), [nil, "bb"])
        XCTAssertEqual(half.lastRead?.read, lastRead)
        XCTAssertEqual(try stand.view().problem, summary?.error)
        XCTAssertEqual(sums(try stand.view()), ["\(night)=140/100"])
        storage.failingSuffix = nil
        XCTAssertEqual(try stand.reopened().unshielded?.state, before)
        // A save of the files does not write what the failed read brought.
        try wallet.saveFiles()
        XCTAssertEqual(try stand.reopened().unshielded?.state, before)
        // The next read takes the changes and saves them.
        summary = await wallet.readUnshielded()
        XCTAssertEqual(summary, UnshieldedSummary(served: true, read: UnshieldedRead(kind: "changes", pages: 1, rows: 2, changed: 2, height: 8)))
        XCTAssertEqual(half.state.outputs.map(\.sentIn), [nil, "bb", nil])
        XCTAssertEqual(try stand.reopened().unshielded?.state, half.state)
        XCTAssertNil(try stand.view().problem)
    }
}
