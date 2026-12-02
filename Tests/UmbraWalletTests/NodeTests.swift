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
        let (body, _) = try await URLSession.shared.data(from: URL(string: "\(server)/mod-shielded/manifest")!)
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
