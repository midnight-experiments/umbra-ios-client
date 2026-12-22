// The node's client (`Sources/UmbraWallet/Send/Node.swift`, `Metadata.swift`) against the web wallet's `src/send/node.ts`:
//
// - `NodeTests`, with no network: the Preprod node's metadata recorded on 2026-12-01 (`Fixtures/preprod-metadata.bin`,
//   `state_getMetadata` of `wss://preprod-rpc.zkdojo.com`, spec version 2001100) read as the web wallet's bindings read
//   it; the unsigned extrinsic of a made-up wallet's proved transaction (`Fixtures/transfer-proved.bin`, public) equal
//   to the web wallet's; the verdicts, the SCALE compact integers and the refusals in its words
//   (`Fixtures/node-web-wallet.json`, written by `scripts/node-web-wallet.mts fixture`); and the connection over a
//   socket stood in for in the test: answers in any order, a refusal, notifications before their subscription's
//   answer, a socket that closes, one that never opens, a submission followed through each of its endings.
// - `NodeLiveTests`, when `UMBRA_STAND_IN_NODE` names a stand-in node (`scripts/compare-node.sh` starts one): the
//   same calls as the web wallet's `scripts/node-web-wallet.mts live` made, over the system's WebSocket, each result
//   equal to the web wallet's; with `UMBRA_PREPROD_NODE` and `UMBRA_ROOT_SERVER`, reads of the public node only (its
//   genesis, its Zswap root at the local server's height against the manifest's root, the extrinsic from its metadata).
// Nothing is submitted to a real node: submissions go to the stand-in socket or the stand-in node only.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

private func fixtureURL(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
}

private func fixtureBytes(_ name: String) throws -> [UInt8] { [UInt8](try Data(contentsOf: fixtureURL(name))) }

private func message(_ error: Error) -> String {
    switch error {
    case let e as WalletError: return e.message
    case let e as NodeRefusal: return e.description
    default: return "\(error)"
    }
}

/// A decimal integer's little-endian bytes (none for 0).
private func littleEndian(decimal: String) -> [UInt8] {
    var digits = decimal.utf8.map { Int($0) - 48 }
    var out: [UInt8] = []
    while !(digits.isEmpty || digits.allSatisfy { $0 == 0 }) {
        var rest = 0
        var next: [Int] = []
        for d in digits {
            let v = rest * 10 + d
            if !next.isEmpty || v / 256 > 0 { next.append(v / 256) }
            rest = v % 256
        }
        out.append(UInt8(rest))
        digits = next
    }
    return out
}

/// A WebSocket stood in for: `respond` answers what the client sends; `opens` decides whether it opens at all.
private final class StandInSocket: TopicSocket, @unchecked Sendable {
    let events: AsyncStream<TopicSocketEvent>
    private let continuation: AsyncStream<TopicSocketEvent>.Continuation
    private let lock = NSLock()
    private(set) var sent: [JSONValue] = []
    var respond: (StandInSocket, JSONValue) -> Void = { _, _ in }

    init(opens: Bool = true, closesAtOnce: Bool = false) {
        var made: AsyncStream<TopicSocketEvent>.Continuation?
        events = AsyncStream(bufferingPolicy: .unbounded) { made = $0 }
        continuation = made!
        if opens { continuation.yield(.opened) }
        if closesAtOnce { close() }
    }

    func send(_ text: String) {
        let value = try! JSON.value(text)
        lock.withLock { sent.append(value) }
        respond(self, value)
    }

    func deliver(_ value: JSONValue) { continuation.yield(.message(value.compactText)) }

    func answer(_ request: JSONValue, _ result: JSONValue) {
        deliver(.object([("jsonrpc", .string("2.0")), ("id", request["id"]!), ("result", result)]))
    }

    func notify(_ subscription: String, _ result: JSONValue) {
        deliver(.object([("jsonrpc", .string("2.0")), ("method", .string("author_extrinsicUpdate")),
                         ("params", .object([("subscription", .string(subscription)), ("result", result)]))]))
    }

    func close() {
        continuation.yield(.closed)
        continuation.finish()
    }
}

final class NodeTests: XCTestCase {
    private static let fixture: JSONValue = {
        try! JSON.value(String(decoding: try! Data(contentsOf: fixtureURL("node-web-wallet.json")), as: UTF8.self))
    }()

    /// The recorded metadata reads as the web wallet's bindings read it: version 14, its registry's and pallets' counts,
    /// the extrinsic version, and the Midnight pallet's and its `send_mn_transaction` call's indexes.
    func testReadsTheNodesMetadataAsTheWebWallet() throws {
        let bytes = try fixtureBytes("preprod-metadata.bin")
        let f = Self.fixture["metadata"]!
        XCTAssertEqual(Bytes.sha256Hex(bytes), f["sha256"]!.string!)
        let metadata = try decodeMetadata(bytes)
        XCTAssertEqual(metadata.version, f["version"]!.int!)
        XCTAssertEqual(metadata.lookup.count, f["lookup"]!.int!)
        XCTAssertEqual(metadata.pallets.count, f["pallets"]!.int!)
        XCTAssertEqual(metadata.extrinsicVersions.map(Int.init), f["extrinsicVersions"]!.array!.map { $0.int! })
        let call = try midnightTransactionCall(metadata)
        XCTAssertEqual(Int(call.pallet), Self.fixture["midnight"]!["pallet"]!.int!)
        XCTAssertEqual(Int(call.call), Self.fixture["midnight"]!["call"]!.int!)
        // The same metadata wrapped as the runtime API's forms reads the same.
        let option = [1] + scaleCompact(bytes.count) + bytes
        XCTAssertEqual(try midnightTransactionCall(try decodeMetadata(option)).pallet, call.pallet)
        XCTAssertEqual(try decodeMetadata(scaleCompact(bytes.count) + bytes).pallets.count, metadata.pallets.count)
        // Refused: another version, a cut metadata, a runtime without the call.
        var v16 = bytes
        v16[4] = 16
        XCTAssertThrowsError(try decodeMetadata(v16))
        XCTAssertThrowsError(try decodeMetadata(Array(bytes.prefix(5000))))
        let without = RuntimeMetadata(version: 14, lookup: metadata.lookup, pallets: metadata.pallets.filter { $0.name != "Midnight" }, extrinsicVersions: [4])
        XCTAssertThrowsError(try midnightTransactionCall(without)) { XCTAssertEqual(message($0), "the node's runtime has no Midnight pallet with calls") }
        let version5 = RuntimeMetadata(version: 14, lookup: metadata.lookup, pallets: metadata.pallets, extrinsicVersions: [5])
        XCTAssertThrowsError(try midnightTransactionCall(version5)) { XCTAssertEqual(message($0), "the node takes extrinsics of version 5, not 4") }
    }

    /// The unsigned extrinsic of the made-up wallet's proved transaction equals the web wallet's, byte for byte (its
    /// length, first bytes and SHA-256), built directly and through a node that answers the metadata.
    func testBuildsTheExtrinsicAsTheWebWallet() async throws {
        let transaction = try fixtureBytes("transfer-proved.bin")
        XCTAssertEqual(Bytes.sha256Hex(transaction), Self.fixture["transaction"]!["sha256"]!.string!)
        let expected = Self.fixture["extrinsic"]!
        let direct = unsignedExtrinsic(transaction, pallet: 5, call: 0)
        XCTAssertEqual(direct.count, expected["bytes"]!.int!)
        XCTAssertEqual(Bytes.hex(direct.prefix(8)), expected["head"]!.string!)
        XCTAssertEqual(Bytes.sha256Hex(direct), expected["sha256"]!.string!)
        let metadata = "0x" + Bytes.hex(try fixtureBytes("preprod-metadata.bin"))
        let socket = StandInSocket()
        socket.respond = { s, request in s.answer(request, .string(metadata)) }
        let node = try await NodeConnection.open("ws://stand-in", socket: { _ in socket })
        let built = try await extrinsicFor(node, transaction: transaction)
        XCTAssertEqual(built, direct)
        node.close()
    }

    /// A validation's answer in the web wallet's words, for every kind of answer it names, unknown numbers and short
    /// answers among them.
    func testVerdictsInTheWebWalletsWords() throws {
        for v in Self.fixture["verdicts"]!.array! {
            let answer = try Bytes.fromHex(String(v["answer"]!.string!.dropFirst(2)))
            XCTAssertEqual(verdictOf(answer: answer), v["verdict"]!.string, v["answer"]!.string!)
        }
    }

    /// SCALE compact integers written as the web wallet's `scaleCompact` writes them and read back as its
    /// `decodeCompact` reads them; a byte too many is refused.
    func testCompactIntegersAsTheWebWallet() throws {
        for c in Self.fixture["compacts"]!.array! {
            let value = littleEndian(decimal: c["value"]!.string!)
            XCTAssertEqual(Bytes.hex(scaleCompact(littleEndian: value)), c["compact"]!.string!, c["value"]!.string!)
            var decoded = try decodeCompact(try Bytes.fromHex(c["compact"]!.string!))
            while decoded.last == 0 { decoded.removeLast() }
            XCTAssertEqual(decoded, value, c["value"]!.string!)
        }
        XCTAssertThrowsError(try decodeCompact([0, 0]))
        XCTAssertThrowsError(try decodeCompact([]))
    }

    /// A node's refusal in the web wallet's words: the method, the message (or "refused"), the data.
    func testRefusalsInTheWebWalletsWords() throws {
        for r in Self.fixture["refusals"]!.array! {
            let e = r["error"]!
            let refusal = NodeRefusal(method: r["method"]!.string!, code: e["code"]?.int, message: e["message"]?.string, data: e["data"])
            XCTAssertEqual(refusal.description, r["text"]!.string!)
        }
    }

    /// The connection: answers in any order, a refusal, the root at a height and past the best, the genesis; a socket
    /// that closes fails what waits and what follows.
    func testTheConnectionsCallsAndItsEnd() async throws {
        let socket = StandInSocket()
        var held: [JSONValue] = []
        socket.respond = { s, request in
            switch request["method"]!.string! {
            case "chain_getBlockHash":
                let height = request["params"]![0]?.int
                s.answer(request, height == 0 ? .string("0xabcd") : height == 7 ? .string("0x" + String(repeating: "11", count: 32)) : .null)
            case "midnight_zswapStateRoot":
                s.answer(request, .array(scaleCompact(littleEndian: [9, 8, 7, 6, 5]).map { .number(JSONNumber(Int($0))) }))
            case "system_chain":
                held.append(request) // answered after the next call
            case "state_call":
                s.answer(request, .string("0x00"))
                for h in held { s.answer(h, .string("Stand-in")) }
            case "author_pendingExtrinsics":
                s.deliver(.object([("jsonrpc", .string("2.0")), ("id", request["id"]!),
                                   ("error", .object([("code", .number(JSONNumber(-32601))), ("message", .string("Method not found"))]))]))
            default:
                s.close()
            }
        }
        let node = try await NodeConnection.open("ws://stand-in", socket: { _ in socket })
        let genesis = try await genesisHash(node)
        XCTAssertEqual(genesis, "abcd")
        let root = try await zswapRootAt(node, height: 7)
        XCTAssertEqual(root, [9, 8, 7, 6, 5] + [UInt8](repeating: 0, count: 27))
        let none = try await zswapRootAt(node, height: 8)
        XCTAssertNil(none)
        async let chain = node.call("system_chain")
        try await Task.sleep(nanoseconds: 50_000_000)
        let validated = try await node.call("state_call")
        XCTAssertEqual(validated, .string("0x00"))
        let chainName = try await chain
        XCTAssertEqual(chainName, .string("Stand-in"))
        do {
            _ = try await node.call("author_pendingExtrinsics")
            XCTFail("a refusal was taken")
        } catch {
            XCTAssertEqual(message(error), "author_pendingExtrinsics: Method not found")
        }
        do {
            _ = try await node.call("chain_getHeader")
            XCTFail("a closed socket answered")
        } catch {
            XCTAssertEqual(message(error), "the connection to the node at ws://stand-in closed")
        }
        do {
            _ = try await node.call("system_chain")
            XCTFail("a closed connection answered")
        } catch {
            XCTAssertEqual(message(error), "the connection to the node at ws://stand-in closed")
        }
    }

    /// A socket that never opens is given up after the time given; one that closes before opening is unreachable.
    func testANodeThatDoesNotAnswer() async throws {
        do {
            _ = try await NodeConnection.open("ws://silent", timeoutSeconds: 0.2, socket: { _ in StandInSocket(opens: false) })
            XCTFail("a silent node opened")
        } catch {
            XCTAssertEqual(message(error), "the node at ws://silent did not answer in 0.2 s")
        }
        do {
            _ = try await NodeConnection.open("ws://gone", socket: { _ in StandInSocket(opens: false, closesAtOnce: true) })
            XCTFail("a closed socket opened")
        } catch {
            XCTAssertEqual(message(error), "the node at ws://gone is unreachable")
        }
        do {
            _ = try await NodeConnection.open("http://not-a-socket")
            XCTFail("an HTTP address opened")
        } catch {}
    }

    /// A submission followed through each ending the web wallet's `submitTransaction` handles: finalized (with
    /// notifications arriving before the subscription's answer), in a block with no finality in time, retracted and
    /// included again, refused at once, and each status that drops it.
    func testSubmissionsFollowedToTheirEnd() async throws {
        let metadata = "0x" + Bytes.hex(try fixtureBytes("preprod-metadata.bin"))
        let transaction = try fixtureBytes("transfer-proved.bin")
        let block = { (n: Int) in "0x" + String(repeating: String(format: "%02x", n), count: 32) }
        func run(_ steps: [JSONValue], early: Int = 0, refuse: Bool = false, finality: Double = 5) async throws -> (Submission?, String?, [String]) {
            let socket = StandInSocket()
            socket.respond = { s, request in
                switch request["method"]!.string! {
                case "state_getMetadata": s.answer(request, .string(metadata))
                case "chain_getHeader":
                    let hash = request["params"]![0]!.string!
                    s.answer(request, .object([("number", .string("0x" + String(Int(hash.dropFirst(2).prefix(2), radix: 16)!, radix: 16)))]))
                case "author_submitAndWatchExtrinsic":
                    XCTAssertEqual(request["params"]![0]!.string!, "0x" + Bytes.hex(unsignedExtrinsic(transaction, pallet: 5, call: 0)))
                    if refuse {
                        s.deliver(.object([("jsonrpc", .string("2.0")), ("id", request["id"]!),
                                           ("error", .object([("code", .number(JSONNumber(1010))), ("message", .string("Invalid Transaction")),
                                                              ("data", .string("Transaction has a bad signature"))]))]))
                        return
                    }
                    for step in steps.prefix(early) { s.notify("sub", step) }
                    s.answer(request, .string("sub"))
                    DispatchQueue.global().async {
                        for step in steps.dropFirst(early) {
                            Thread.sleep(forTimeInterval: 0.03)
                            s.notify("sub", step)
                        }
                    }
                default: s.answer(request, .null)
                }
            }
            let node = try await NodeConnection.open("ws://stand-in", socket: { _ in socket })
            defer { node.close() }
            let statuses = LogLines()
            do {
                let sent = try await submitTransaction(node, transaction: transaction, onStatus: { statuses.add($0) }, finalitySeconds: finality)
                try await Task.sleep(nanoseconds: 20_000_000)
                return (sent, nil, statuses.all)
            } catch {
                return (nil, message(error), statuses.all)
            }
        }
        let (finalized, e1, s1) = try await run([.string("ready"), .object([("inBlock", .string(block(3)))]), .object([("finalized", .string(block(3)))])], early: 2)
        XCTAssertNil(e1)
        XCTAssertEqual(finalized?.inBlock, BlockRef(hash: block(3), height: 3))
        XCTAssertEqual(finalized?.finalized, BlockRef(hash: block(3), height: 3))
        XCTAssertEqual(s1, ["ready", "inBlock", "in block 3", "finalized"])
        let (late, _, _) = try await run([.string("ready"), .object([("inBlock", .string(block(4)))])], finality: 0.3)
        XCTAssertEqual(late?.inBlock?.height, 4)
        XCTAssertNil(late?.finalized)
        let (again, _, s3) = try await run([.object([("inBlock", .string(block(5)))]), .object([("retracted", .string(block(5)))]),
                                            .object([("inBlock", .string(block(6)))]), .object([("finalized", .string(block(6)))])])
        XCTAssertEqual(again?.inBlock?.height, 6)
        XCTAssertEqual(again?.finalized?.height, 6)
        XCTAssertEqual(s3, ["inBlock", "in block 5", "retracted", "inBlock", "in block 6", "finalized"])
        let (_, refused, _) = try await run([], refuse: true)
        XCTAssertEqual(refused, "author_submitAndWatchExtrinsic: Invalid Transaction (Transaction has a bad signature)")
        for status in ["invalid", "dropped"] {
            let (_, error, _) = try await run([.string("ready"), .string(status)])
            XCTAssertEqual(error, "the node reports the transaction as \(status)")
        }
        let (_, usurped, _) = try await run([.string("ready"), .object([("usurped", .string(block(7)))])])
        XCTAssertEqual(usurped, "the node reports the transaction as usurped")
    }

    // MARK: - the end of a submission (spec 00105, D1 to D4)

    private static func block(_ n: Int) -> String { "0x" + String(repeating: String(format: "%02x", n), count: 32) }

    /// A stand-in node for a submission: its metadata; a block's header answered with the height its hash names, or as
    /// `header` says (it gets the block's height and the request, and answers through the socket, or later, or never);
    /// `steps` notified after the subscription's answer, 30 ms apart.
    private static func submissionSocket(_ steps: [JSONValue], header: ((Int, JSONValue, StandInSocket) -> Void)? = nil) throws -> StandInSocket {
        let metadata = "0x" + Bytes.hex(try fixtureBytes("preprod-metadata.bin"))
        let socket = StandInSocket()
        socket.respond = { s, request in
            switch request["method"]!.string! {
            case "state_getMetadata": s.answer(request, .string(metadata))
            case "chain_getHeader":
                let height = Int(request["params"]![0]!.string!.dropFirst(2).prefix(2), radix: 16)!
                if let header { header(height, request, s) } else { s.answer(request, headerOf(height)) }
            case "author_submitAndWatchExtrinsic":
                s.answer(request, .string("sub"))
                DispatchQueue.global().async {
                    for step in steps {
                        Thread.sleep(forTimeInterval: 0.03)
                        s.notify("sub", step)
                    }
                }
            default: s.answer(request, .null)
            }
        }
        return socket
    }

    private static func headerOf(_ height: Int) -> JSONValue {
        .object([("number", .string("0x" + String(height, radix: 16)))])
    }

    private static func headerError(_ request: JSONValue, _ message: String) -> JSONValue {
        .object([("jsonrpc", .string("2.0")), ("id", request["id"]!),
                 ("error", .object([("code", .number(JSONNumber(-32000))), ("message", .string(message))]))])
    }

    /// Follows a submission over `socket` with `finality` seconds for a block and for finality, given `limit` seconds
    /// to end: its end (a submission or an error), and the statuses it reported.
    private static func follow(_ socket: StandInSocket, finality: Double, limit: Double = 5,
                               onStatus: @escaping @Sendable (String) -> Void = { _ in }) async throws -> (Result<Submission, Error>, [String]) {
        let transaction = try fixtureBytes("transfer-proved.bin")
        let node = try await NodeConnection.open("ws://stand-in", socket: { _ in socket })
        defer { node.close() }
        let statuses = LogLines()
        let end = await within(limit) {
            try await submitTransaction(node, transaction: transaction, onStatus: { statuses.add($0); onStatus($0) }, finalitySeconds: finality)
        }
        return (end, statuses.all)
    }

    /// D1: the node's first status ends the wait for an answer and starts the time a block has to come; with no block
    /// by then the submission ends, its outcome not known. A node that answers the subscription and sends no status
    /// still ends at `withNode`'s time.
    func testASubmissionWithNoBlockEndsAtItsDeadline() async throws {
        let (ready, readyStatuses) = try await Self.follow(try Self.submissionSocket([.string("ready")]), finality: 0.3)
        XCTAssertThrowsError(try ready.get()) { error in
            XCTAssertTrue(error is SubmissionUnknown, "\(error)")
            XCTAssertEqual(message(error), "the node took the transaction and no block held it within 0.3 s")
            XCTAssertFalse(submissionRefused(error))
        }
        XCTAssertEqual(readyStatuses, ["ready"])
        // "In block" whose header the node never answers: no block known by the deadline.
        let unanswered = try Self.submissionSocket([.string("ready"), .object([("inBlock", .string(Self.block(4)))])], header: { _, _, _ in })
        let (silentHeader, _) = try await Self.follow(unanswered, finality: 0.3)
        XCTAssertThrowsError(try silentHeader.get()) { XCTAssertTrue($0 is SubmissionUnknown, "\($0)") }
        // The subscription answered and no status: `withNode`'s time ends it, as before; the deadline has not started.
        let quiet = try Self.submissionSocket([])
        let transaction = try fixtureBytes("transfer-proved.bin")
        let silent = await within(5) {
            try await withNode("ws://stand-in", answerWithin: 1, socket: { _ in quiet }) { n, answered in
                try await submitTransaction(n, transaction: transaction, onStatus: { _ in answered() }, finalitySeconds: 0.3)
            }
        }
        XCTAssertThrowsError(try silent.get()) { XCTAssertEqual(message($0), "the node at ws://stand-in did not answer in 1 s") }
        // A first status within `withNode`'s time: the submission's own deadline ends it.
        let taken = try Self.submissionSocket([.string("ready")])
        let deadline = await within(5) {
            try await withNode("ws://stand-in", answerWithin: 1, socket: { _ in taken }) { n, answered in
                try await submitTransaction(n, transaction: transaction, onStatus: { _ in answered() }, finalitySeconds: 0.3)
            }
        }
        XCTAssertThrowsError(try deadline.get()) { XCTAssertTrue($0 is SubmissionUnknown, "\($0)") }
        // The connection closing after the first status, no block yet: the deadline ends it, its outcome not known.
        let closing = try Self.submissionSocket([.string("ready")])
        let (closed, _) = try await Self.follow(closing, finality: 0.5, limit: 5, onStatus: { status in
            if status == "ready" { DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { closing.close() } }
        })
        XCTAssertThrowsError(try closed.get()) { error in
            XCTAssertTrue(error is SubmissionUnknown, "\(error)")
            XCTAssertEqual(message(error), "the node took the transaction and no block held it within 0.5 s")
        }
        // Closing before the first status: no status can come, and it ends at once.
        let bare = try Self.submissionSocket([])
        let ended = await within(5) {
            let node = try await NodeConnection.open("ws://stand-in", socket: { _ in bare })
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { bare.close() }
            return try await submitTransaction(node, transaction: transaction, finalitySeconds: 30)
        }
        XCTAssertThrowsError(try ended.get()) { error in
            XCTAssertFalse(error is SubmissionUnknown)
            XCTAssertEqual(message(error), "the connection to the node at ws://stand-in closed before the node's first status")
        }
    }

    /// D2: a header's answer counts only while its block holds the transaction: the header of 5 answered after "in block
    /// 6" was reported leaves block 6; a retraction stops the time finality has, so a retracted block whose header
    /// answers late is no outcome, and the time finality has starts again at the next block.
    func testALateHeaderDoesNotBringBackARetractedBlock() async throws {
        let held = HeldRequests()
        let steps: [JSONValue] = [.object([("inBlock", .string(Self.block(5)))]), .object([("retracted", .string(Self.block(5)))]),
                                  .object([("inBlock", .string(Self.block(6)))])]
        let socket = try Self.submissionSocket(steps, header: { height, request, s in
            if height == 5 { held.add(request) } else { s.answer(request, Self.headerOf(height)) }
        })
        let (end, statuses) = try await Self.follow(socket, finality: 0.5, onStatus: { status in
            // Block 6 reported: the header of 5 is answered now.
            if status == "in block 6" { for r in held.take() { socket.answer(r, Self.headerOf(5)) } }
        })
        let submission = try end.get()
        XCTAssertEqual(submission.inBlock, BlockRef(hash: Self.block(6), height: 6))
        XCTAssertNil(submission.finalized)
        XCTAssertEqual(statuses, ["inBlock", "retracted", "inBlock", "in block 6"])
        // Retracted with no block after it, the header of the retracted block answered after the retraction: no block.
        let alone = HeldRequests()
        let retracted = try Self.submissionSocket([.object([("inBlock", .string(Self.block(5)))]), .object([("retracted", .string(Self.block(5)))])],
                                                  header: { _, request, _ in alone.add(request) })
        let (none, noneStatuses) = try await Self.follow(retracted, finality: 0.5, onStatus: { status in
            if status == "retracted" { for r in alone.take() { retracted.answer(r, Self.headerOf(5)) } }
        })
        XCTAssertThrowsError(try none.get()) { XCTAssertTrue($0 is SubmissionUnknown, "\($0)") }
        XCTAssertEqual(noneStatuses, ["inBlock", "retracted"])
        // Block 5's header answered (its time for finality started), retracted, block 6 some 0.3 s later: the submission
        // ends the full time after block 6, not when block 5's time would have run out.
        let again = try Self.submissionSocket([.object([("inBlock", .string(Self.block(5)))]), .object([("retracted", .string(Self.block(5)))])]
                                              + Array(repeating: .string("ready"), count: 10) + [.object([("inBlock", .string(Self.block(6)))])])
        let sixth = LogLines()
        let (restarted, _) = try await Self.follow(again, finality: 0.8, onStatus: { status in
            if status == "in block 6" { sixth.add(String(monotonicMilliseconds())) }
        })
        let ended = monotonicMilliseconds()
        XCTAssertEqual(try restarted.get().inBlock, BlockRef(hash: Self.block(6), height: 6))
        let after = (ended - (Double(sixth.all.first ?? "") ?? ended)) / 1000
        XCTAssertGreaterThanOrEqual(after, 0.7, "ended \(after) s after block 6, not the 0.8 s finality has")
    }

    /// D2: a retraction lets its block go before the status's handler is told: a finality timer that wakes while the
    /// handler runs finds no block holding the transaction. Block 5's header answered (its finality time starts), then
    /// its retraction, whose handler takes longer than that time: no "in block 5, not finalized" outcome; the time a block
    /// had ends the submission, its outcome not known.
    func testARetractionIsToldOnceItsBlockIsLetGo() async throws {
        let socket = try Self.submissionSocket([.object([("inBlock", .string(Self.block(5)))])])
        let (end, statuses) = try await Self.follow(socket, finality: 0.3, onStatus: { status in
            // Retracted once block 5 holds the transaction.
            if status == "in block 5" { socket.notify("sub", .object([("retracted", .string(Self.block(5)))])) }
            if status == "retracted" { Thread.sleep(forTimeInterval: 0.6) }
        })
        XCTAssertThrowsError(try end.get()) { error in
            XCTAssertTrue(error is SubmissionUnknown, "\(error)")
            XCTAssertEqual(message(error), "the node took the transaction and no block held it within 0.3 s")
        }
        XCTAssertEqual(statuses, ["inBlock", "in block 5", "retracted"])
    }

    /// D3: notifications that came before the subscription's answer are handed out first, and a later one waits for
    /// them: two early, a third sent while the first is being handed out, delivered 1, 2, 3.
    func testNotificationsAreDeliveredInOrder() async throws {
        let socket = StandInSocket()
        socket.respond = { s, request in
            s.notify("sub", .number(JSONNumber(1)))
            s.notify("sub", .number(JSONNumber(2)))
            s.answer(request, .string("sub"))
        }
        let node = try await NodeConnection.open("ws://stand-in", socket: { _ in socket })
        defer { node.close() }
        let delivered = LogLines()
        try await node.subscribe("author_submitAndWatchExtrinsic", []) { result in
            delivered.add(result.compactText)
            if result.int == 1 {
                // The third arrives while the first is being handed out.
                socket.notify("sub", .number(JSONNumber(3)))
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        for _ in 0..<100 where delivered.all.count < 3 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(delivered.all, ["1", "2", "3"])
    }

    /// D3, D6: a notification that came before its subscription's answer was taken, then the connection's end: the
    /// notification is still handed out (a node's first status, then its end, can come before the subscribing call goes
    /// on; without it, a transaction the node took reads as one it never answered, and its coins stay unmarked).
    func testANotificationBeforeTheEndIsDelivered() async throws {
        let socket = StandInSocket()
        var opened: NodeConnection?
        socket.respond = { s, request in
            s.answer(request, .string("sub"))
            s.notify("sub", .string("ready"))
            s.close()
            // The reader takes all three, the end included, before the subscribing call goes on.
            guard let node = opened else { return }
            let ended = DispatchSemaphore(value: 0)
            Task.detached {
                _ = await node.ended()
                ended.signal()
            }
            XCTAssertEqual(ended.wait(timeout: .now() + 5), .success, "the connection ended")
        }
        let node = try await NodeConnection.open("ws://stand-in", socket: { _ in socket })
        opened = node
        let delivered = LogLines()
        try await node.subscribe("author_submitAndWatchExtrinsic", []) { delivered.add($0.compactText) }
        XCTAssertEqual(delivered.all, ["\"ready\""])
        let why = await node.ended()
        XCTAssertEqual(message(why), "the connection to the node at ws://stand-in closed")
    }

    /// The connection's end lets its subscriptions' handlers go, and what they hold (a transfer's record, through the
    /// transfer model's status handler, which Logout forgets).
    func testAnEndedConnectionLetsItsHandlersGo() async throws {
        final class Held {}
        weak var gone: Held?
        let socket = StandInSocket()
        socket.respond = { s, request in s.answer(request, .string("sub")) }
        let node = try await NodeConnection.open("ws://stand-in", socket: { _ in socket })
        do {
            let held = Held()
            gone = held
            try await node.subscribe("author_submitAndWatchExtrinsic", []) { _ in _ = held }
        }
        XCTAssertNotNil(gone, "held while the connection runs")
        node.close()
        _ = await node.ended()
        XCTAssertNil(gone, "let go at the end")
    }

    /// D4: a failed lookup of the block after "in block" or "finalized" is no refusal: the outcome is not known, with
    /// the node's words; one whose words read like a refusal is taken by its type first.
    func testAFailedBlockLookupIsNoRefusal() async throws {
        for (step, words) in [("inBlock", "Too many requests"), ("finalized", "the node reports the transaction as invalid")] {
            let socket = try Self.submissionSocket([.string("ready"), .object([(step, .string(Self.block(3)))])], header: { _, request, s in
                s.deliver(Self.headerError(request, words))
            })
            let (end, _) = try await Self.follow(socket, finality: 5)
            XCTAssertThrowsError(try end.get(), step) { error in
                XCTAssertTrue(error is SubmissionUnknown, "\(step): \(error)")
                XCTAssertEqual(message(error), "the node did not give the block \(Self.block(3)) that holds the transaction: chain_getHeader: \(words)")
                XCTAssertFalse(submissionRefused(error), step)
            }
        }
        // The refusals stay refusals.
        XCTAssertTrue(submissionRefused(NodeRefusal(method: "author_submitAndWatchExtrinsic", code: 1010, message: "Invalid Transaction", data: nil)))
        XCTAssertTrue(submissionRefused(WalletError("the node reports the transaction as dropped")))
        XCTAssertFalse(submissionRefused(WalletError("the connection to the node at ws://stand-in closed")))
    }
}

/// Requests a stand-in holds back, answered when a test says.
private final class HeldRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [JSONValue] = []
    func add(_ request: JSONValue) { lock.withLock { requests.append(request) } }
    func take() -> [JSONValue] { lock.withLock { defer { requests = [] }; return requests } }
}

/// True the first time it is asked.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// Runs `body`, and gives its end, or an error when it does not end within `seconds` (it is left waiting): a test of
/// something that could wait for ever ends either way.
func within<T: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () async throws -> T) async -> Result<T, Error> {
    await withCheckedContinuation { (c: CheckedContinuation<Result<T, Error>, Never>) in
        let once = Once()
        Task {
            let end: Result<T, Error>
            do { end = .success(try await body()) } catch { end = .failure(error) }
            if once.take() { c.resume(returning: end) }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            if once.take() { c.resume(returning: .failure(WalletError("did not end within \(seconds) s"))) }
        }
    }
}

/// The node's client over the system's WebSocket, against the stand-in node and, for reads, the public node; each
/// result equal to the web wallet's (`scripts/compare-node.sh`).
final class NodeLiveTests: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    func testTheStandInNodeAnswersAsItAnsweredTheWebWallet() async throws {
        guard let standIn = environment["UMBRA_STAND_IN_NODE"], let webPath = environment["UMBRA_NODE_WEB_WALLET"],
              let transactionPath = environment["UMBRA_NODE_TRANSACTION"], let unreachable = environment["UMBRA_NODE_UNREACHABLE"] else {
            throw XCTSkip("UMBRA_STAND_IN_NODE, UMBRA_NODE_UNREACHABLE, UMBRA_NODE_TRANSACTION and UMBRA_NODE_WEB_WALLET: scripts/compare-node.sh sets them")
        }
        let web = try JSON.value(String(decoding: try Data(contentsOf: URL(fileURLWithPath: webPath)), as: UTF8.self))["results"]!
        let transaction = [UInt8](try Data(contentsOf: URL(fileURLWithPath: transactionPath)))
        func extrinsicJSON(_ bytes: [UInt8]) -> JSONValue {
            .object([("bytes", .number(JSONNumber(bytes.count))), ("head", .string(Bytes.hex(bytes.prefix(8)))), ("sha256", .string(Bytes.sha256Hex(bytes)))])
        }
        func refJSON(_ r: BlockRef?) -> JSONValue {
            r.map { .object([("hash", .string($0.hash)), ("height", .number(JSONNumber($0.height)))]) } ?? .null
        }
        var compared = 0
        for path in ["accept", "refuse", "custom", "unknown", "usurped", "retracted", "no-final", "early"] {
            let w = web[path]!
            let node = try await NodeConnection.open("\(standIn)/\(path)", timeoutSeconds: 5)
            defer { node.close() }
            let genesis = try await genesisHash(node)
            XCTAssertEqual(genesis, w["genesis"]!.string!, path)
            let root = try await zswapRootAt(node, height: 1000)
            XCTAssertEqual(root.map { Bytes.hex($0) }, w["root"]!.string, path)
            let past = try await zswapRootAt(node, height: 2000)
            XCTAssertNil(past, path)
            XCTAssertTrue(w["rootPastTheBest"]!.isNull, path)
            let extrinsic = try await extrinsicFor(node, transaction: transaction)
            XCTAssertEqual(extrinsicJSON(extrinsic), w["extrinsic"]!, path)
            let verdict = try await nodeVerdict(node, transaction: transaction)
            XCTAssertEqual(verdict, w["verdict"]!.string, path)
            let statuses = LogLines()
            var submission: JSONValue
            do {
                let sent = try await submitTransaction(node, transaction: transaction, onStatus: { statuses.add($0) }, finalitySeconds: 1.5)
                submission = .object([("inBlock", refJSON(sent.inBlock)), ("finalized", refJSON(sent.finalized)), ("error", .null)])
            } catch {
                submission = .object([("inBlock", .null), ("finalized", .null), ("error", .string(message(error)))])
            }
            XCTAssertEqual(submission, w["submission"]!, path)
            XCTAssertEqual(statuses.all, w["statuses"]!.array!.map { $0.string! }, path)
            compared += 1
            print("NODE-LIVE \(path): verdict \(w["verdict"]!.string ?? "accepted"), submission \(submission.compactText), statuses \(statuses.all)")
        }
        XCTAssertEqual(compared, 8)
        do {
            let node = try await NodeConnection.open("\(standIn)/close", timeoutSeconds: 5)
            defer { node.close() }
            _ = try await genesisHash(node)
            XCTFail("a closed connection answered")
        } catch {
            XCTAssertEqual(message(error), web["close"]!["error"]!.string!)
        }
        do {
            _ = try await NodeConnection.open(unreachable, timeoutSeconds: 5)
            XCTFail("a port where nothing listens answered")
        } catch {
            XCTAssertEqual(message(error), web["unreachable"]!["error"]!.string!)
        }
        print("NODE-LIVE close: \(web["close"]!["error"]!.string!); unreachable: \(web["unreachable"]!["error"]!.string!)")

        // The public node: reads only (the genesis, a root, the metadata); nothing is validated or submitted there.
        guard let preprod = environment["UMBRA_PREPROD_NODE"], let server = environment["UMBRA_ROOT_SERVER"], let p = web["preprod"] else { return }
        let (body, _) = try await URLSession.shared.data(from: URL(string: "\(server)/shielded/manifest")!)
        let manifest = try JSON.value(String(decoding: body, as: UTF8.self))
        let height = manifest["height"]!.int!
        let node = try await NodeConnection.open(preprod)
        defer { node.close() }
        let genesis = try await genesisHash(node)
        XCTAssertEqual(genesis, preprodGenesis)
        XCTAssertEqual(genesis, p["genesis"]!.string!)
        XCTAssertEqual(genesis, manifest["genesis"]!.string!)
        let root = try await zswapRootAt(node, height: height)
        XCTAssertEqual(root.map { Bytes.hex($0) }, manifest["paths"]!["root"]!.string!, "the node's root at \(height) against the server's manifest")
        if p["height"]!.int! == height { XCTAssertEqual(root.map { Bytes.hex($0) }, p["root"]!.string) }
        XCTAssertEqual(p["root"]!.string, p["manifestRoot"]!.string, "the web wallet's reading of the node against its manifest")
        let extrinsic = try await extrinsicFor(node, transaction: transaction)
        XCTAssertEqual(extrinsicJSON(extrinsic), p["extrinsic"]!)
        print("NODE-PREPROD genesis \(genesis.prefix(16))…, root at \(height) equal to the server's manifest; the web wallet's at \(p["height"]!.int!); extrinsic equal")
    }
}
