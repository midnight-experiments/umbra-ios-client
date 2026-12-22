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
            return HTTPResponse(status: 206, headers: ["content-range": "bytes \(range[0])-\(range[1])/\(file.count)"], body: Data(file[range[0]...range[1]]))
        }
        let meter = Meter()
        let client = ModuleClient(base: "http://stand-in/", module: .shielded, transport: transport, meter: meter)
        // Ranges of at most 8 MiB that end on a multiple of 36, each with the manifest's etag.
        let read = try await meter.phase("files") { _ in
            try await client.fileRange("commitments", start: 36, end: file.count / 36 * 36, etag: "ab", align: 36)
        }
        XCTAssertEqual(read, Array(file[36..<(file.count / 36 * 36)]))
        XCTAssertEqual(transport.sent.map(\.url.absoluteString), Array(repeating: "http://stand-in/shielded/file/commitments", count: 4))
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

    // MARK: - The tail read

    /// A stand-in file route: a file that the test may grow or change between two answers, answered as the server
    /// answers a tail (`206` with at most `limit` bytes and `Content-Range`, `416` with `bytes */<size>`, the `ETag` of
    /// the file as it is), or with `200` and the whole file when `ignoreRange`.
    final class TailServer: @unchecked Sendable {
        var file: [UInt8]
        var limit: Int
        var ignoreRange = false
        /// The `ETag` of the file's bytes: their SHA-256 unless a test gives the file's etag.
        var etagOf: ([UInt8]) -> String = TailServer.tag
        /// Called after each answer, with the number of answers so far: a block may land.
        var after: ((TailServer, Int) -> Void)?
        private(set) var answers = 0

        init(file: [UInt8], limit: Int) {
            self.file = file
            self.limit = limit
        }

        static func tag(_ bytes: [UInt8]) -> String { Bytes.sha256Hex(bytes) }

        func answer(_ request: HTTPRequest) -> HTTPResponse {
            defer {
                answers += 1
                after?(self, answers)
            }
            let tag = etagOf(file)
            var headers = ["etag": "\"\(tag)\""]
            if let match = request.headers["If-Match"], match != "\"\(tag)\"" { return HTTPResponse(status: 412, headers: headers, body: Data()) }
            if ignoreRange { return HTTPResponse(status: 200, headers: headers, body: Data(file)) }
            let spec = request.headers["Range"]!.dropFirst("bytes=".count)
            let ends = spec.split(separator: "-", omittingEmptySubsequences: false)
            let first = Int(ends[0])!
            if first >= file.count {
                headers["content-range"] = "bytes */\(file.count)"
                return HTTPResponse(status: 416, headers: headers, body: Data())
            }
            var last = ends[1].isEmpty ? file.count - 1 : Swift.min(Int(ends[1])!, file.count - 1)
            last = Swift.min(last, first + limit - 1)
            headers["content-range"] = "bytes \(first)-\(last)/\(file.count)"
            return HTTPResponse(status: 206, headers: headers, body: Data(file[first...last]))
        }
    }

    private func bytes(_ n: Int, seed: Int = 1) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: ($0 &+ seed) &* 31) } }

    func testATailGrowingBetweenTwoAnswers() async throws {
        let server = TailServer(file: bytes(36 * 60), limit: 1000)
        // A block lands after the first answer: 72 bytes more.
        server.after = { s, n in if n == 1 { s.file += self.bytes(72, seed: 9) } }
        let transport = StandInTransport { request, _ in server.answer(request) }
        let meter = Meter()
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: meter)
        let tail = try await client.fileTail("commitments", from: 36, align: 36)
        XCTAssertEqual(tail.bytes, Array(server.file[36...]))
        XCTAssertEqual(tail.size, server.file.count)
        XCTAssertEqual(tail.etag, TailServer.tag(server.file))
        XCTAssertEqual(transport.sent.map { $0.headers["Range"]! }, ["bytes=36-", "bytes=1036-", "bytes=2036-"])
        XCTAssertTrue(transport.sent.allSatisfy { $0.headers["If-Match"] == nil }, "no precondition on an append-only file")
        XCTAssertEqual(meter.requests.map(\.status), [206, 206, 206])
        XCTAssertEqual(meter.requests.map(\.bytesDown).reduce(0, +), tail.bytes.count)
    }

    func testATailInOneAnswerAndNothingNew() async throws {
        let server = TailServer(file: bytes(36 * 5), limit: 1 << 20)
        let transport = StandInTransport { request, _ in server.answer(request) }
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter())
        let all = try await client.fileTail("commitments", from: 0, align: 36)
        XCTAssertEqual(all, FileTail(bytes: server.file, size: 180, etag: TailServer.tag(server.file), firstEtag: TailServer.tag(server.file)))
        // A 416 whose size is the byte asked from: nothing new, with the file's etag.
        let none = try await client.fileTail("commitments", from: 180, align: 36)
        XCTAssertEqual(none, FileTail(bytes: [], size: 180, etag: TailServer.tag(server.file), firstEtag: TailServer.tag(server.file)))
        XCTAssertEqual(transport.sent.map { $0.headers["Range"]! }, ["bytes=0-", "bytes=180-"])
    }

    func testA416OfASmallerSizeIsAnErrorOfItsOwn() async throws {
        let server = TailServer(file: bytes(36 * 5), limit: 1 << 20)
        let transport = StandInTransport { request, _ in server.answer(request) }
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter())
        do {
            _ = try await client.fileTail("commitments", from: 216, align: 36)
            XCTFail("a file shorter than held")
        } catch let error as FileShorterThanHeld {
            XCTAssertEqual(error.held, 216)
            XCTAssertEqual(error.size, 180)
            XCTAssertEqual(describeError(error), "FileShorterThanHeld: file/commitments is 180 bytes on the server, fewer than the 216 the wallet holds")
        }
    }

    func testA200ForARangeIsTheWholeFile() async throws {
        let server = TailServer(file: bytes(36 * 40), limit: 100)
        server.ignoreRange = true
        let transport = StandInTransport { request, _ in server.answer(request) }
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter())
        let tail = try await client.fileTail("commitments", from: 360, align: 36)
        XCTAssertEqual(tail.bytes, Array(server.file[360...]))
        XCTAssertEqual(tail.size, server.file.count)
        XCTAssertEqual(transport.sent.count, 1)
        // The whole file, shorter than the bytes held.
        do {
            _ = try await client.fileTail("commitments", from: 36 * 41, align: 36)
            XCTFail("a whole file shorter than held")
        } catch let error as FileShorterThanHeld {
            XCTAssertEqual(error.size, 36 * 40)
        }
    }

    func testAShortAnswerAndAnAnswerThatIsNotWholeEntries() async throws {
        // A 206 whose body is shorter than its Content-Range.
        let short = StandInTransport { _, _ in
            HTTPResponse(status: 206, headers: ["content-range": "bytes 0-99/100", "etag": "\"ab\""], body: Data(count: 60))
        }
        do {
            _ = try await ModuleClient(base: "http://stand-in", module: .shielded, transport: short, meter: Meter()).fileTail("nullifiers", from: 0)
            XCTFail("a short answer")
        } catch let error as RouteAnswerError {
            XCTAssertTrue(error.description.contains("got 60 bytes for the range 0 to 99"), error.description)
        }
        // A 206 of other bytes than asked.
        let elsewhere = StandInTransport { _, _ in
            HTTPResponse(status: 206, headers: ["content-range": "bytes 0-9/100", "etag": "\"ab\""], body: Data(count: 10))
        }
        do {
            _ = try await ModuleClient(base: "http://stand-in", module: .shielded, transport: elsewhere, meter: Meter()).fileTail("nullifiers", from: 7)
            XCTFail("another range")
        } catch let error as RouteAnswerError {
            XCTAssertTrue(error.description.contains("got bytes 0 to 9"), error.description)
        }
        // 50 bytes of a file of 36-byte entries: nothing is returned.
        let server = TailServer(file: bytes(36 + 50), limit: 1 << 20)
        let transport = StandInTransport { request, _ in server.answer(request) }
        do {
            _ = try await ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter()).fileTail("commitments", from: 36, align: 36)
            XCTFail("not whole entries")
        } catch let error as RouteAnswerError {
            XCTAssertTrue(error.description.contains("is not whole entries of 36 bytes"), error.description)
        }
    }

    func testThePinnedFormNamesTheFirstAnswersEtagAndReportsA412() async throws {
        let server = TailServer(file: bytes(2500), limit: 1000)
        let transport = StandInTransport { request, _ in server.answer(request) }
        let client = ModuleClient(base: "http://stand-in", module: .dust, transport: transport, meter: Meter())
        let tail = try await client.fileTail("spends", from: 100, pinned: true)
        XCTAssertEqual(tail.bytes, Array(server.file[100...]))
        XCTAssertEqual(tail.etag, tail.firstEtag)
        let tag = "\"\(TailServer.tag(server.file))\""
        XCTAssertEqual(transport.sent.map { $0.headers["If-Match"] }, [nil, tag, tag])
        // The last chunk rewritten between two answers: the next range's If-Match fails.
        server.after = { s, n in if n == 4 { s.file[2400] ^= 0xff } }
        do {
            _ = try await client.fileTail("spends", from: 100, pinned: true)
            XCTFail("a 412")
        } catch let error as MovedOn {
            XCTAssertEqual(error.file, "file/spends")
        }
        XCTAssertEqual(transport.sent.count, 5)
    }

    /// The code of a `RouteAnswerError.server`, or the error described.
    private func code(_ error: Error) -> String {
        if case let .server(_, code, _)? = error as? RouteAnswerError { return code }
        return "\(error)"
    }

    /// A fixed range is taken only as asked: a `206` of another range of the same length, or with no `Content-Range`, and
    /// a `200` (the whole file) for a range that does not start at byte 0, are refused; a `200` for a range from byte 0
    /// that is the whole file is taken (spec 00105, C1).
    func testAFixedRangeAnsweredWithAnotherRangeIsRefused() async throws {
        let file = bytes(200)
        let answers: [(String, HTTPResponse)] = [
            ("another range", HTTPResponse(status: 206, headers: ["content-range": "bytes 0-35/200"], body: Data(file[0..<36]))),
            ("no Content-Range", HTTPResponse(status: 206, headers: [:], body: Data(file[36..<72]))),
            ("the whole file", HTTPResponse(status: 200, headers: [:], body: Data(file[0..<36]))),
        ]
        for (what, answer) in answers {
            let client = ModuleClient(base: "http://stand-in", module: .dust, transport: StandInTransport { _, _ in answer }, meter: Meter())
            do {
                _ = try await client.fileRange("generation-paths", start: 36, end: 72, etag: "ab")
                XCTFail("\(what) was taken")
            } catch {
                XCTAssertEqual(code(error), "wrong-range", what)
            }
        }
        let whole = ModuleClient(base: "http://stand-in", module: .dust,
                                 transport: StandInTransport { _, _ in HTTPResponse(status: 200, headers: [:], body: Data(file[0..<36])) }, meter: Meter())
        let read = try await whole.fileRange("generation-paths", start: 0, end: 36, etag: "ab")
        XCTAssertEqual(read, Array(file[0..<36]))
    }

    /// A pinned tail that needs more than one range joins its answers only under one strong `ETag`: a first `206` with
    /// none, or a weak one, is refused, as is a later `206` whose `ETag` is missing or another; a tail in one answer
    /// needs none (spec 00105, C1). Answer 0 stands for every answer.
    func testAPinnedTailJoinsItsAnswersOnlyUnderTheFirstStrongEtag() async throws {
        func tail(of size: Int, answer: Int, etag: String?) async throws -> FileTail {
            let server = TailServer(file: bytes(size), limit: 1000)
            let transport = StandInTransport { request, n in
                let a = server.answer(request)
                guard answer == 0 || n == answer else { return a }
                var headers = a.headers
                headers["etag"] = etag
                return HTTPResponse(status: a.status, headers: headers, body: a.body)
            }
            return try await ModuleClient(base: "http://stand-in", module: .dust, transport: transport, meter: Meter()).fileTail("spends", from: 100, pinned: true)
        }
        for (answer, etag) in [(1, nil), (1, "W/\"ab\""), (0, "\"ab\", \"cd\""), (2, nil), (2, "\"other\""), (3, "\"other\"")] as [(Int, String?)] {
            do {
                _ = try await tail(of: 2500, answer: answer, etag: etag)
                XCTFail("answer \(answer) with the ETag \(etag ?? "missing") was taken")
            } catch {
                XCTAssertEqual(code(error), "wrong-range", "answer \(answer), ETag \(etag ?? "missing")")
            }
        }
        let one = try await tail(of: 900, answer: 1, etag: nil)
        XCTAssertEqual(one.bytes, Array(bytes(900)[100...]), "one answer: nothing to join")
    }

    func testContentRangeAndEntityTag() {
        XCTAssertEqual(ContentRange("bytes 0-9/10"), ContentRange("bytes 0-9/10"))
        let r = ContentRange("bytes 2700000-2739887/2739888")
        XCTAssertEqual(r?.first, 2_700_000)
        XCTAssertEqual(r?.last, 2_739_887)
        XCTAssertEqual(r?.size, 2_739_888)
        let none = ContentRange("bytes */2739888")
        XCTAssertNil(none?.first)
        XCTAssertEqual(none?.size, 2_739_888)
        XCTAssertEqual(ContentRange("bytes 0-9/*")?.size, Optional<Int>.none)
        XCTAssertNotNil(ContentRange("bytes 0-9/*"))
        for bad in [nil, "", "bytes 9-0/10", "bytes 0-10/10", "items 0-9/10", "bytes */*", "bytes 0-/10", "bytes -1-9/10", "bytes 0-9"] {
            XCTAssertNil(ContentRange(bad), bad ?? "nil")
        }
        XCTAssertEqual(entityTag("\"ab12\""), "ab12")
        XCTAssertNil(entityTag("W/\"ab12\""))
        XCTAssertNil(entityTag("ab12"))
        XCTAssertNil(entityTag("\"ab\", \"cd\""), "two tags are not one strong tag")
        XCTAssertNil(entityTag(nil))
        XCTAssertEqual(ModuleRoutes.range(from: 36), "bytes=36-")
    }

    /// A transport that answers `200` after a pause, so requests of two tasks interleave.
    final class SlowTransport: HTTPTransport, @unchecked Sendable {
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            try await Task.sleep(nanoseconds: 15_000_000)
            return HTTPResponse(status: 200, headers: [:], body: Data([1, 2, 3]))
        }
    }

    func testTwoPhasesAtOnceCountTheirOwnRequests() async throws {
        let meter = Meter()
        let transport = SlowTransport()
        let genesis = String(repeating: "ab", count: 32)
        func reads(_ module: SyncModule, _ phase: String) async throws {
            let client = ModuleClient(base: "http://stand-in", module: module, transport: transport, meter: meter)
            try await meter.phase(phase) { _ in
                // Two requests at once inside the phase, then one more.
                async let a = client.masks(height: 1, name: "paths", table: 0, block: 0, genesis: genesis)
                async let b = client.masks(height: 1, name: "paths", table: 0, block: 1, genesis: genesis)
                _ = try await (a, b)
                _ = try await client.masks(height: 1, name: "paths", table: 0, block: 2, genesis: genesis)
            }
        }
        async let shielded: Void = reads(.shielded, "shielded · files")
        async let dust: Void = reads(.dust, "dust · files")
        _ = try await (shielded, dust)
        XCTAssertEqual(meter.phases.map(\.requests), [3, 3])
        XCTAssertEqual(meter.phases.map(\.bytesDown), [9, 9])
        for request in meter.requests {
            XCTAssertEqual(request.path.hasPrefix("shielded/"), request.phase == "shielded · files", "\(request.phase): \(request.path)")
        }
        // A request outside every phase is counted to none.
        _ = try await ModuleClient(base: "http://stand-in", module: .dust, transport: transport, meter: meter).masks(height: 1, name: "paths", table: 0, block: 0,
                                                                                                                genesis: genesis)
        XCTAssertEqual(meter.requests.last?.phase, "(none)")
        XCTAssertEqual(meter.totals().requests, 6)
    }

    func testMovedOnARefusalAndTheRetry() async throws {
        let transport = StandInTransport { request, n in
            if request.url.path.hasSuffix("/file/nullifiers") { return HTTPResponse(status: 412, headers: [:], body: Data()) }
            if request.url.path.contains("/query/") {
                let body = #"{"code":"height-gone","message":"gone","latest":12,"manifest":"shielded/12/manifest"}"#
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
            XCTAssertEqual(error, .refusal(status: 410, code: "height-gone", message: "gone", latest: 12, manifest: "shielded/12/manifest", retryAfterSeconds: nil))
        }
        XCTAssertEqual(meter.requests.last?.path, "shielded/3/query/commitments?genesis=…&counts=1")
        XCTAssertEqual(meter.requests.last?.bytesUp, 1)
        // Two lost connections, then the third attempt is answered (500, an error in the core's envelope).
        do {
            _ = try await client.latestManifest()
            XCTFail("a server error")
        } catch let error as RouteAnswerError {
            XCTAssertEqual(error, .server(status: 500, code: "internal", message: "mod-shielded's manifest: no"))
        }
        XCTAssertEqual(transport.sent.suffix(3).map(\.url.path), Array(repeating: "/shielded/manifest", count: 3))
        XCTAssertEqual(meter.requests.filter { $0.path == "shielded/manifest" }.count, 1)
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

    /// A refusal of a sync module's route, as the server writes it.
    private func refusal(_ status: Int, _ code: String, latest: Int, height: Int) -> HTTPResponse {
        let body = #"{"code":"\#(code)","message":"refused","latest":\#(latest),"manifest":"/shielded/\#(latest)/manifest"}"#
        return HTTPResponse(status: status, headers: ["content-type": "application/json", "retry-after": "2", "x-umbra-height": String(height)], body: Data(body.utf8))
    }

    /// A file read as of a height: `GET /<area>/<height>/file/<name>`; `409 height-ahead` is asked again after 1, 2, 4,
    /// 8, then 10 times the first wait, each refusal counted, until served; a `410` is thrown as the refusal.
    func testAFileAsOfAHeightAskedAgainWhileAheadAndRefusedWhenGone() async throws {
        let server = TailServer(file: bytes(36 * 10), limit: 1 << 20)
        var started: [Double] = []
        let transport = StandInTransport { request, n in
            started.append(monotonicMilliseconds())
            if request.url.path == "/shielded/9/file/commitments" { return self.refusal(410, "height-gone", latest: 12, height: 12) }
            XCTAssertEqual(request.url.path, "/shielded/7/file/commitments")
            return n <= 6 ? self.refusal(409, "height-ahead", latest: 6, height: 7) : server.answer(request)
        }
        let meter = Meter()
        let lines = LogLines()
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: meter, heightAheadWait: 0.01,
                                  onWait: { lines.add($0) })
        let tail = try await client.fileTail("commitments", from: 72, align: 36, height: 7)
        XCTAssertEqual(tail.bytes, Array(server.file[72...]))
        XCTAssertEqual(transport.sent.count, 7)
        XCTAssertTrue(transport.sent.allSatisfy { $0.headers["Range"] == "bytes=72-" && $0.headers["If-Match"] == nil })
        XCTAssertEqual(meter.requests.map(\.status), [409, 409, 409, 409, 409, 409, 206], "each refusal counted")
        XCTAssertEqual(meter.requests.first?.path, "shielded/7/file/commitments")
        let waits = lines.all
        XCTAssertEqual(waits.count, 6)
        XCTAssertTrue(waits[0].contains("file/commitments of height 7: 409 height-ahead, the module at 6"), waits[0])
        // The waits: 1, 2, 4, 8, 10, 10 times the first (10 ms), at least.
        let gaps = zip(started.dropFirst(), started).map { $0 - $1 }
        for (gap, least) in zip(gaps, [10.0, 20, 40, 80, 100, 100]) { XCTAssertGreaterThanOrEqual(gap, least * 0.9, "\(gaps)") }
        do {
            _ = try await client.fileTail("commitments", from: 0, height: 9)
            XCTFail("a height gone")
        } catch let error as RouteAnswerError {
            XCTAssertEqual(error.refusalCode, .heightGone)
            let gone = try XCTUnwrap(targetGone(error, target: 9))
            XCTAssertEqual(gone.latest, 12)
        }
        // Which refusals mean the target height is gone: not a height ahead nor a new chain; a file rewritten since, and a
        // 412 of a read as of a height, are.
        XCTAssertNil(targetGone(RouteAnswerError.refusal(status: 409, code: "height-ahead", message: "", latest: 5, manifest: nil, retryAfterSeconds: nil), target: 6))
        XCTAssertNotNil(targetGone(RouteAnswerError.refusal(status: 410, code: "file-changed", message: "", latest: 8, manifest: nil, retryAfterSeconds: nil), target: 6))
        XCTAssertNil(targetGone(RouteAnswerError.refusal(status: 410, code: "chain-changed", message: "", latest: 8, manifest: nil, retryAfterSeconds: nil), target: 6))
        XCTAssertNotNil(targetGone(MovedOn(file: "file/spends of height 6"), target: 6))
    }

    /// The manifest of a height, asked again while ahead; a closed range as of a height with its If-Match.
    func testTheManifestAndAClosedRangeAsOfAHeight() async throws {
        let manifest = try vectorData("manifest/shielded-mainnet.json")
        let height = try XCTUnwrap(try JSON.value(String(decoding: manifest, as: UTF8.self))["height"]?.int)
        let server = TailServer(file: bytes(32 * 4), limit: 1 << 20)
        let transport = StandInTransport { request, n in
            if request.url.path.hasSuffix("/manifest") {
                return n == 1 ? self.refusal(409, "height-ahead", latest: height - 1, height: height) : HTTPResponse(status: 200, headers: ["x-umbra-height": String(height)], body: manifest)
            }
            return server.answer(request)
        }
        let meter = Meter()
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: meter, heightAheadWait: 0.01)
        let m = try await client.manifestAt(height)
        XCTAssertEqual(m.height, height)
        XCTAssertEqual(transport.sent.map(\.url.path), ["/shielded/\(height)/manifest", "/shielded/\(height)/manifest"])
        server.etagOf = { _ in "ab" }
        let read = try await client.fileRange("paths", start: 32, end: 96, etag: "ab", align: 32, height: height)
        XCTAssertEqual(read, Array(server.file[32..<96]))
        XCTAssertEqual(transport.sent.last?.url.path, "/shielded/\(height)/file/paths")
        XCTAssertEqual(transport.sent.last?.headers["If-Match"], "\"ab\"")
    }

    /// The server's height: the latest route's `416` to a range no file reaches, its `X-Umbra-Height`; none is an error.
    func testTheServersHeight() async throws {
        var named: String? = "3668201"
        let transport = StandInTransport { request, _ in
            XCTAssertEqual(request.url.path, "/shielded/file/commitments")
            XCTAssertEqual(request.headers["Range"], "bytes=1125899906842624-")
            return HTTPResponse(status: 416, headers: ["content-range": "bytes */2700036"].merging(named.map { ["x-umbra-height": $0] } ?? [:]) { a, _ in a },
                                body: Data(#"{"error":{"code":"range-not-satisfiable","message":"no byte"}}"#.utf8))
        }
        let meter = Meter()
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: meter)
        let height = try await client.serverHeight("commitments")
        XCTAssertEqual(height, 3_668_201)
        XCTAssertEqual(meter.requests.map(\.status), [416])
        XCTAssertEqual(meter.requests.first?.bytesDown, 0)
        named = nil
        do {
            _ = try await client.serverHeight("commitments")
            XCTFail("no height")
        } catch let error as RouteAnswerError {
            XCTAssertEqual(error, .server(status: 416, code: "no-height", message: "shielded/file/commitments: the answer names no X-Umbra-Height"))
        }
    }

    func testTheGenesisInARouteIsWrittenAsAnEllipsis() {
        XCTAssertEqual(redactGenesis("shielded/3/masks/paths/0/1?genesis=df831b09"), "shielded/3/masks/paths/0/1?genesis=…")
        XCTAssertEqual(redactGenesis("shielded/3/query/paths?genesis=00ff&counts=2"), "shielded/3/query/paths?genesis=…&counts=2")
        XCTAssertEqual(redactGenesis("shielded/manifest"), "shielded/manifest")
    }
}
