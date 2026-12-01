// The wallet's requests (`Net/ModuleClient.swift`, `Net/Meter.swift`) and its storage (`Storage/`), against a stand-in
// transport and a temporary folder: the ranges and headers of a file read, `412` as "moved on", a refusal read, the
// retry on a connection the server closed, the meter's phases, and the stores. Needs no server.
import Foundation
import UmbraClient
@testable import UmbraWallet
import XCTest

/// A transport that answers from a closure and records what it was sent.
final class StandInTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var sent: [HTTPRequest] = []
    let answer: (HTTPRequest, Int) throws -> HTTPResponse

    init(_ answer: @escaping (HTTPRequest, Int) throws -> HTTPResponse) { self.answer = answer }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let n = lock.withLock { () -> Int in
            sent.append(request)
            return sent.count
        }
        return try answer(request, n)
    }
}

final class ModuleClientTests: XCTestCase {
    func testAFileReadInRangesWithIfMatchAndTheMeter() async throws {
        let file = (0..<(3 * fileReadBytes + 100)).map { UInt8(truncatingIfNeeded: $0 &* 7) }
        let transport = StandInTransport { request, _ in
            let range = request.headers["Range"]!.dropFirst("bytes=".count).split(separator: "-").map { Int($0)! }
            return HTTPResponse(status: 206, headers: [:], body: Data(file[range[0]...range[1]]))
        }
        let meter = Meter()
        let client = ModuleClient(base: "http://stand-in/", module: .shielded, transport: transport, meter: meter)
        // Ranges of at most 8 MiB that end on a multiple of 36, each with the manifest's etag.
        let read = try await meter.phase("files") { _ in
            try await client.fileRange("commitments", start: 36, end: file.count / 36 * 36, etag: "ab", align: 36)
        }
        XCTAssertEqual(read, Array(file[36..<(file.count / 36 * 36)]))
        XCTAssertEqual(transport.sent.map(\.url.absoluteString), Array(repeating: "http://stand-in/mod-shielded/file/commitments", count: 4))
        XCTAssertTrue(transport.sent.allSatisfy { $0.headers["If-Match"] == "\"ab\"" })
        let step = fileReadBytes / 36 * 36
        XCTAssertEqual(transport.sent.first?.headers["Range"], "bytes=36-\(36 + step - 1)")
        XCTAssertEqual(meter.phases.map(\.phase), ["files"])
        XCTAssertEqual(meter.phases[0].requests, 4)
        XCTAssertEqual(meter.phases[0].bytesDown, read.count)
        XCTAssertEqual(meter.requests.map(\.status), [206, 206, 206, 206])
        // Nothing to read: no request.
        let nothing = try await client.fileRange("commitments", start: 72, end: 72, etag: "ab")
        XCTAssertEqual(nothing, [])
        XCTAssertEqual(transport.sent.count, 4)
    }

    func testMovedOnARefusalAndTheRetry() async throws {
        let transport = StandInTransport { request, n in
            if request.url.path.hasSuffix("/file/nullifiers") { return HTTPResponse(status: 412, headers: [:], body: Data()) }
            if request.url.path.contains("/query/") {
                let body = #"{"code":"height-gone","message":"gone","latest":12,"manifest":"mod-shielded/12/manifest"}"#
                return HTTPResponse(status: 410, headers: [:], body: Data(body.utf8))
            }
            // The first two requests for the manifest meet a connection the server closed.
            if n <= 4 && request.url.path.hasSuffix("/manifest") { throw URLError(.networkConnectionLost) }
            return HTTPResponse(status: 500, headers: [:], body: Data(#"{"error":{"code":"internal","message":"no"}}"#.utf8))
        }
        let meter = Meter()
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: meter)
        do {
            _ = try await client.fileRange("nullifiers", start: 0, end: 7, etag: "ab", align: 7)
            XCTFail("a 412 is moved on")
        } catch let error as MovedOn {
            XCTAssertEqual(error.file, "file/nullifiers")
        }
        do {
            _ = try await client.query(height: 3, name: "commitments", genesis: String(repeating: "ab", count: 32), body: Data([1]), counts: "1")
            XCTFail("a refusal")
        } catch let error as RouteAnswerError {
            XCTAssertEqual(error, .refusal(status: 410, code: "height-gone", message: "gone", latest: 12, manifest: "mod-shielded/12/manifest", retryAfterSeconds: nil))
        }
        XCTAssertEqual(meter.requests.last?.path, "mod-shielded/3/query/commitments?genesis=…&counts=1")
        XCTAssertEqual(meter.requests.last?.bytesUp, 1)
        // Two lost connections, then the third attempt is answered (500, an error in the core's envelope).
        do {
            _ = try await client.latestManifest()
            XCTFail("a server error")
        } catch let error as RouteAnswerError {
            XCTAssertEqual(error, .server(status: 500, code: "internal", message: "mod-shielded's manifest: no"))
        }
        XCTAssertEqual(transport.sent.suffix(3).map(\.url.path), Array(repeating: "/mod-shielded/manifest", count: 3))
        XCTAssertEqual(meter.requests.filter { $0.path == "mod-shielded/manifest" }.count, 1)
    }

    func testTheStores() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("umbra-wallet-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for storage in [MemoryStorage(), try FileStorage(root: root)] as [Storage] {
            try storage.write("wallet/a/b/shielded/commitments", Data([1, 2, 3]))
            try storage.write("wallet/a/b/shielded/masks/paths/0/1", Data([4]))
            try storage.write("wallet/a/c/wallet.plist", Data([5]))
            XCTAssertEqual(try storage.read("wallet/a/b/shielded/commitments"), Data([1, 2, 3]))
            XCTAssertNil(try storage.read("wallet/a/b/nothing"))
            XCTAssertEqual(try storage.keys(prefix: "wallet/a/b/"), ["wallet/a/b/shielded/commitments", "wallet/a/b/shielded/masks/paths/0/1"])
            try storage.delete("wallet/a/b/shielded/commitments")
            XCTAssertEqual(try storage.keys(prefix: "wallet/a/"), ["wallet/a/b/shielded/masks/paths/0/1", "wallet/a/c/wallet.plist"])
            XCTAssertThrowsError(try storage.write("wallet/../x", Data()) as Void, "\(type(of: storage))") { _ in }
        }
        // The file store's folder is excluded from device backups.
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        // A wallet's property list, written and read again.
        let storage = MemoryStorage()
        let file = try WalletStateFile(storage: storage, key: "wallet/x/y/wallet.plist")
        let coin = WalletCoin(position: 7, commitment: "aa", nonce: "bb", type: "cc", value: "340282366920938463463374607431768211455", nullifier: "dd",
                              foundAt: 9, spentEntries: [3], spend: .placed(height: 4, transactionIndex: 1, entry: 3), cleanReads: [], pathHeight: 9,
                              sentIn: nil)
        try file.update {
            $0.shielded = ShieldedStored(genesis: "g", manifest: nil, start: [0, 0], scanned: 8, candidates: [], coins: [coin],
                                         groups: [0: GroupRecord(record: Data([1]), full: true, height: 9)])
        }
        let again = try WalletStateFile(storage: storage, key: "wallet/x/y/wallet.plist")
        XCTAssertEqual(again.record.shielded?.coins, [coin])
        XCTAssertEqual(again.record.shielded?.groups[0]?.full, true)
    }

    func testTheGenesisInARouteIsWrittenAsAnEllipsis() {
        XCTAssertEqual(redactGenesis("mod-shielded/3/masks/paths/0/1?genesis=df831b09"), "mod-shielded/3/masks/paths/0/1?genesis=…")
        XCTAssertEqual(redactGenesis("mod-shielded/3/query/paths?genesis=00ff&counts=2"), "mod-shielded/3/query/paths?genesis=…&counts=2")
        XCTAssertEqual(redactGenesis("mod-shielded/manifest"), "mod-shielded/manifest")
    }
}
