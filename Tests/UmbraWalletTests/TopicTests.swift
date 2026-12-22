// The incremental path (`Wallet.update`, specification FR-012, FR-013 and FR-018) and the following that runs it
// (`Follow`), against a stand-in `mod-shielded` whose files grow with the fixture chain's heights (the commitments file
// of `commitments-file/fixture-chain.json`, two made-up nullifier entries a height), which serves every file and the
// manifest as of each height published, names its height in `X-Umbra-Height`, and serves no masks and no calls: a
// private read shows as the manifest of the height and a masks request, answered `404`. Two wallets with no Dust half:
// one whose scan finds nothing there (the BIP-39 test phrase), and the scan vector's wallet A (opened from its Zswap
// seed), whose scan finds entries 0, 1, 2, 6, 8, 9, 11, 12 and 13. An update reads every file as of one height (a topic
// message's, else the server's, asked first) and no manifest when it finds nothing; what is found is read privately
// after the wallet's delay, the same for a topic message and for range reads. The following's test is ported from the
// web wallet's `test/follow.test.ts`. Needs no server.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// A stand-in `mod-shielded` at a height the test moves: as of each height of its window, its manifest (Mainnet's example
/// manifest given the stand-in's genesis, height, counts and etags, `commitments` and `nullifiers` only) and its files'
/// tails as the core answers them (`206` with `Content-Range` and that height's `ETag`, `416` with `bytes */<size>`; a
/// closed range too); a height above the one published `409 height-ahead`, one below the window `410 height-gone`; the
/// latest file route answers a range past the file `416` with the server's height. Every answer names the committed
/// height in `X-Umbra-Height`. Every request is a line: `<path> <range> <status>`.
final class StandInShielded: @unchecked Sendable {
    static let genesis = String(repeating: "a1", count: 32)
    private let lock = NSLock()
    private var heightNow: Int
    private var publishedNow: Int?
    private var oldestNow = 0
    private var linesNow: [String] = []
    /// The commitments file at each height of the fixture chain (0 to 7).
    let chain: [[UInt8]]
    /// Two entries a height, made up.
    let nullifierFile: [UInt8]
    let example: Manifest
    private(set) lazy var transport = StandInTransport { [unowned self] request, _ in self.answer(request) }

    init(height: Int) throws {
        heightNow = height
        let vector = try vectorJSON("commitments-file/fixture-chain.json")
        chain = try (vector["heights"]?.array ?? []).map { try hexBytes($0["file"]) }
        nullifierFile = (0..<(7 * 2 * 40)).map { UInt8(truncatingIfNeeded: ($0 &* 13) &+ 5) }
        example = try parseManifest(.shielded, String(decoding: try vectorData("manifest/shielded-mainnet.json"), as: UTF8.self))
    }

    /// The committed height: the one `X-Umbra-Height` names.
    var height: Int {
        get { lock.withLock { heightNow } }
        set { lock.withLock { heightNow = newValue } }
    }

    /// The height the module published, when below the committed one (nil: the same).
    var published: Int? {
        get { lock.withLock { publishedNow } }
        set { lock.withLock { publishedNow = newValue } }
    }

    /// The lowest height of the window.
    var oldest: Int {
        get { lock.withLock { oldestNow } }
        set { lock.withLock { oldestNow = newValue } }
    }

    /// The requests received, from the `from`-th on.
    func lines(from: Int = 0) -> [String] { lock.withLock { Array(linesNow[from...]) } }
    var count: Int { lock.withLock { linesNow.count } }

    func file(_ name: String, at h: Int) -> [UInt8] {
        switch name {
        case "commitments": return chain[Swift.min(h, chain.count - 1)]
        case "nullifiers": return Array(nullifierFile.prefix(7 * 2 * h))
        default: return []
        }
    }

    func etag(_ name: String, at h: Int) -> String {
        try! fileEtag(genesis: Self.genesis, era: 0, module: SyncModule.shielded.rawValue, name: name, bytes: file(name, at: h))
    }

    func manifest(at h: Int) -> Manifest {
        var names: [String: NameEntry] = [:]
        for name in ["commitments", "nullifiers"] {
            var entry = example.names[name]!
            entry.entries = file(name, at: h).count / (name == "commitments" ? commitmentEntryBytes : nullifierEntryBytes)
            entry.etag = etag(name, at: h)
            names[name] = entry
        }
        return Manifest(module: .shielded, format: example.format, genesis: Self.genesis, height: h, blockHash: example.blockHash,
                        blockTime: example.blockTime, oldestHeight: h, globalTtl: example.globalTtl, eraFirstHeight: nil,
                        parameters: nil, profile: example.profile, names: names)
    }

    private func answer(_ request: HTTPRequest) -> HTTPResponse {
        let (committed, published, oldest) = lock.withLock { (heightNow, publishedNow ?? heightNow, oldestNow) }
        let path = request.url.path.hasPrefix("/") ? String(request.url.path.dropFirst()) : request.url.path
        let range = request.headers["Range"]
        func log(_ status: Int) -> Int {
            lock.withLock { linesNow.append("\(path)\(range.map { " \($0)" } ?? "") \(status)") }
            return status
        }
        let named = ["x-umbra-height": String(committed)]
        func refusal(_ status: Int, _ code: String) -> HTTPResponse {
            let body = #"{"code":"\#(code)","message":"refused by the stand-in","latest":\#(published),"manifest":"/shielded/\#(published)/manifest"}"#
            return HTTPResponse(status: log(status), headers: named.merging(["content-type": "application/json", "retry-after": "1"]) { a, _ in a }, body: Data(body.utf8))
        }
        let parts = path.split(separator: "/").map(String.init)
        // The height a route names: nil for the latest file route.
        var h = published
        if parts.count >= 3, parts[0] == "shielded", let asked = Int(parts[1]) {
            if asked > published { return refusal(409, "height-ahead") }
            if asked < oldest { return refusal(410, "height-gone") }
            h = asked
            if parts.count == 3 && parts[2] == "manifest" {
                return HTTPResponse(status: log(200), headers: named.merging(["content-type": "application/json"]) { a, _ in a },
                                    body: Data(try! writeManifest(manifest(at: asked)).utf8))
            }
        }
        let name = request.url.lastPathComponent
        let asFile = path == "shielded/file/\(name)" || path == "shielded/\(h)/file/\(name)"
        guard asFile, let range, ["commitments", "nullifiers"].contains(name) else {
            return HTTPResponse(status: log(404), headers: named, body: Data())
        }
        let bytes = file(name, at: h)
        var headers = ["etag": "\"\(etag(name, at: h))\"", "x-umbra-height": String(committed)]
        let ends = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        let first = Int(ends[0])!
        if first >= bytes.count {
            headers["content-range"] = "bytes */\(bytes.count)"
            return HTTPResponse(status: log(416), headers: headers, body: Data())
        }
        let last = ends[1].isEmpty ? bytes.count - 1 : Swift.min(Int(ends[1])!, bytes.count - 1)
        headers["content-range"] = "bytes \(first)-\(last)/\(bytes.count)"
        return HTTPResponse(status: log(206), headers: headers, body: Data(bytes[first...last]))
    }
}

/// In front of `ShieldedWithTables`: `answer` answers the requests it takes (nil passes one on); `/shielded/…` goes to
/// the stand-in module, any other path is answered `404` in the core's envelope. Every request's path is kept.
final class RoutedTransport: HTTPTransport, @unchecked Sendable {
    let shielded: ShieldedWithTables
    let answer: (HTTPRequest) -> HTTPResponse?
    private let lock = NSLock()
    private var pathsNow: [String] = []

    init(_ module: StandInShielded, answer: @escaping (HTTPRequest) -> HTTPResponse?) {
        shielded = ShieldedWithTables(module)
        self.answer = answer
    }

    var paths: [String] { lock.withLock { pathsNow } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { pathsNow.append(request.url.path) }
        if let answered = answer(request) { return answered }
        return try await shielded.send(request)
    }
}

final class TopicTests: XCTestCase {
    /// A wallet with no Dust half as a sync at height `h` of the stand-in left it: the files of that height, scanned, its
    /// manifest, and a coin whose nullifier is the stand-in's entry 7. `finds`: the scan vector's wallet A, whose scan
    /// finds entries of the chain; else the BIP-39 test phrase, whose scan finds none. `delay`: blocks before a private
    /// read.
    func wallet(_ module: StandInShielded, at h: Int, finds: Bool = false, delay: Int = 0, storage: Storage = MemoryStorage(),
                transport: HTTPTransport? = nil) throws -> Wallet {
        let keys: WalletKeys
        if finds {
            let scan = try vectorJSON("commitments-file/scan.json")
            let a = try XCTUnwrap(scan["wallets"]?.array?.first { $0["name"]?.string == "A" })
            keys = try WalletKeys.fromZswapSeed(seed: Data(try hexBytes(a["stream"])))
        } else {
            keys = try keysFromSecret(followPhrase)
        }
        var options = WalletOptions()
        options.dust = false
        options.readDelay = delay
        options.sync.expectedGenesis = StandInShielded.genesis
        options.sync.heightAheadSeconds = 0.02
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: keys, options: options, storage: storage, transport: transport ?? module.transport,
                                         scanner: CoreScanner(threads: 2))
        XCTAssertNil(wallet.dust)
        let w = wallet.shielded
        w.state.genesis = StandInShielded.genesis
        w.state.manifest = module.manifest(at: h)
        w.commitments = module.file("commitments", at: h)
        w.nullifiers = module.file("nullifiers", at: h)
        w.state.scanned = w.commitmentsHeld
        w.state.filesHeight = h
        let entry7 = Array(module.nullifierFile[(7 * 7)..<(8 * 7)])
        w.state.coins = [WalletCoin(position: 0, commitment: String(repeating: "00", count: 32), nonce: String(repeating: "00", count: 32),
                                    type: String(repeating: "00", count: 32), value: "1", nullifier: Bytes.hex(entry7 + [UInt8](repeating: 0, count: 25)),
                                    foundAt: h, spentEntries: [], spend: nil, cleanReads: [], pathHeight: nil, sentIn: nil)]
        wallet.see(h)
        return wallet
    }

    private func pending(_ wallet: Wallet) -> [Int] { wallet.shielded.state.candidates.map(\.position) }

    /// The server's height, asked by an update that no topic message gave one: a range past every file on the latest
    /// route, answered `416` with no byte of the file.
    static let probe = "shielded/file/commitments bytes=\(1 << 50)- 416"

    /// Whether the stand-in's lines hold a private read: the manifest of a height and a masks request (`404` here).
    private func privateRead(_ lines: [String], at height: Int? = nil) -> Bool {
        lines.contains { $0.hasPrefix("shielded/\(height.map(String.init) ?? "")") && $0.hasSuffix("/manifest 200") }
            && lines.contains { $0.contains("/masks/") }
    }

    /// Whether the stand-in's lines hold a read of the latest manifest.
    private func latestManifest(_ lines: [String]) -> Bool { lines.contains { $0.hasPrefix("shielded/manifest") } }

    /// An update that finds nothing: the server's height, then every file's missing bytes as of it, `bytes=<held>-`, no
    /// manifest, mask or call; a spend in the new nullifier entries shown at once; the files at that height, stored with
    /// them; a second update finds nothing new (`416` of the size held); the files and the state saved.
    func testAnUpdateThatFindsNothingSendsNoManifestMaskOrCall() async throws {
        let module = try StandInShielded(height: 5)
        let storage = MemoryStorage()
        let wallet = try self.wallet(module, at: 2, storage: storage)
        let outcome = await wallet.update(readFiles: true)
        XCTAssertEqual(outcome.shielded, 6 + 6, "commitment entries 5 to 10 and nullifier entries 4 to 9")
        XCTAssertFalse(outcome.privateRead)
        XCTAssertEqual(module.lines().sorted(), ["shielded/5/file/commitments bytes=180- 206", "shielded/5/file/nullifiers bytes=28- 206", Self.probe])
        XCTAssertEqual(module.lines().first, Self.probe, "the height first")
        XCTAssertEqual(wallet.shielded.state.filesHeight, 5)
        XCTAssertEqual(wallet.filesAt.shielded, 5, "in step with the topic at the height every file was read as of")
        XCTAssertEqual(wallet.shielded.commitments, module.file("commitments", at: 5))
        XCTAssertEqual(wallet.shielded.nullifiers, module.file("nullifiers", at: 5))
        XCTAssertEqual(pending(wallet), [], "nothing of this wallet's")
        XCTAssertEqual(wallet.shielded.state.coins[0].spentEntries, [7], "the coin's spend, shown at once")
        XCTAssertEqual(wallet.heightSeen, 5, "the answers' X-Umbra-Height")
        let report = try XCTUnwrap(wallet.lastUpdate)
        XCTAssertEqual(report.kind, "update")
        XCTAssertNil(report.error)
        XCTAssertEqual(report.totals.calls, 0)
        XCTAssertNil(wallet.lastIncrementalSync, "not a sync")
        XCTAssertTrue(report.log.contains("shielded spends: 6 new nullifier entries, 1 coin newly spent"), report.log.joined())
        XCTAssertTrue(report.phases.first { $0.phase == "shielded · files" }?.note?.contains("etag checked: commitments, nullifiers") == true)
        // Saved: the files and the state, as a later launch reads them.
        XCTAssertEqual(try storage.read("\(wallet.storagePrefix)/shielded/commitments").map { [UInt8]($0) }, module.file("commitments", at: 5))
        let reopened = try Wallet.withKeys(server: "http://stand-in", keys: wallet.keys, storage: storage, transport: module.transport)
        XCTAssertEqual(reopened.shielded.state.coins.first?.spentEntries, [7])
        XCTAssertEqual(reopened.shielded.nullifiersHeld, 10)
        XCTAssertEqual(reopened.shielded.state.filesHeight, 5, "the height stored with the files")

        // Nothing new: a 416 of the size held for each file, checked; nothing gained.
        let before = module.count
        let again = await wallet.update(readFiles: true)
        XCTAssertEqual(again.shielded, 0)
        XCTAssertEqual(module.lines(from: before).sorted(), ["shielded/5/file/commitments bytes=396- 416", "shielded/5/file/nullifiers bytes=70- 416", Self.probe])
        XCTAssertFalse(module.lines().contains { $0.contains("manifest") || $0.contains("/masks/") || $0.contains("/query/") })
    }

    /// An update at a missed height (the topic message that showed the gap): every file as of that height, no request for
    /// the server's height, no manifest, mask or call; the files then at that height, in step.
    func testAnUpdateAtAMissedHeightReadsEveryFileAsOfItAndNoManifest() async throws {
        let module = try StandInShielded(height: 6)
        let wallet = try self.wallet(module, at: 3)
        let outcome = await wallet.update(readFiles: true, height: 5)
        XCTAssertFalse(outcome.privateRead)
        XCTAssertEqual(wallet.filesAt.shielded, 5)
        XCTAssertEqual(wallet.shielded.state.filesHeight, 5)
        XCTAssertEqual(module.lines().sorted(), ["shielded/5/file/commitments bytes=252- 206", "shielded/5/file/nullifiers bytes=42- 206"])
        XCTAssertEqual(wallet.shielded.commitments, module.file("commitments", at: 5), "as of 5, though the server holds 6")
        XCTAssertTrue(module.transport.sent.allSatisfy { $0.headers["If-Match"] == nil })
        XCTAssertEqual(wallet.shielded.state.coins[0].spentEntries, [7])
        XCTAssertEqual(wallet.lastUpdate?.kind, "update")
        XCTAssertEqual(wallet.lastUpdate?.totals.calls, 0)
    }

    /// A target height the module has not published yet (the server's committed height is above it): each file read as of
    /// it is answered `409 height-ahead`, asked again after the wait, and served once published; every file then at it.
    func testAHeightAheadIsAskedAgainUntilServed() async throws {
        let module = try StandInShielded(height: 6)
        module.published = 5
        let wallet = try self.wallet(module, at: 3)
        let publish = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            module.published = nil
        }
        let outcome = await wallet.update(readFiles: true)
        await publish.value
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertEqual(outcome.shielded, (module.file("commitments", at: 6).count - 252) / commitmentEntryBytes + 6, "the entries of heights 4 to 6")
        XCTAssertEqual(wallet.shielded.state.filesHeight, 6)
        XCTAssertEqual(wallet.shielded.commitments, module.file("commitments", at: 6))
        let lines = module.lines()
        XCTAssertEqual(lines.first, Self.probe)
        XCTAssertGreaterThanOrEqual(lines.filter { $0 == "shielded/6/file/commitments bytes=252- 409" }.count, 2, lines.joined(separator: "\n"))
        XCTAssertEqual(lines.filter { $0 == "shielded/6/file/commitments bytes=252- 206" }.count, 1)
        XCTAssertEqual(lines.filter { $0 == "shielded/6/file/nullifiers bytes=42- 206" }.count, 1)
        XCTAssertTrue(wallet.lastUpdate?.log.contains { $0.contains("409 height-ahead") } == true)
        XCTAssertEqual(wallet.lastUpdate?.requests.filter { $0.status == 409 }.count, lines.filter { $0.hasSuffix(" 409") }.count, "each refusal counted")
    }

    /// A missed height that no server reached (a frame 1,000 heights ahead, as the stand-in server's made-up frames send):
    /// the first read as of it is refused `409` with the server's committed height below it, and the update takes that
    /// height at once, not waiting; a later update's target is the server's height, not the frame's, which raised
    /// `heightSeen`.
    func testAMissedHeightAheadOfTheServerTakesTheServersHeight() async throws {
        let module = try StandInShielded(height: 5)
        let wallet = try self.wallet(module, at: 3)
        wallet.see(1005)
        let started = Date()
        let outcome = await wallet.update(readFiles: true, height: 1005)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "no wait for a height the server did not commit")
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertFalse(outcome.privateRead)
        XCTAssertEqual(wallet.shielded.state.filesHeight, 5)
        XCTAssertEqual(wallet.filesAt.shielded, 5)
        let lines = module.lines()
        XCTAssertTrue(lines.contains { $0.hasPrefix("shielded/1005/file/") && $0.hasSuffix(" 409") }, lines.joined(separator: "\n"))
        XCTAssertEqual(lines.filter { $0.hasSuffix(" 206") }.sorted(), ["shielded/5/file/commitments bytes=252- 206", "shielded/5/file/nullifiers bytes=42- 206"])
        XCTAssertFalse(lines.contains(Self.probe), "the refusal's own X-Umbra-Height: no request for the server's height")
        module.height = 6
        let before = module.count
        await wallet.update(readFiles: true)
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertEqual(wallet.shielded.state.filesHeight, 6, "the server's height, not the frame's 1005")
        XCTAssertFalse(module.lines(from: before).contains { $0.contains("/1005/") })
    }

    /// A wallet whose scan finds coins at the server's 5, its delay 3 blocks: a frame of 1005, a height no server reached,
    /// is a gap; the update it asks for is refused at 1005 and reads every file as of 5. Neither the frame's height nor the
    /// refused target counts as seen, so what was found waits for its delay (spec 00105, B1).
    func testAFrameOfAHeightNoServerReachedDoesNotHastenThePrivateRead() async throws {
        let module = try StandInShielded(height: 5)
        let wallet = try self.wallet(module, at: 2, finds: true, delay: 3)
        wallet.filesAt = (2, nil)
        let follow = wallet.follow()
        let owner = TopicOwner(wallet, follow)
        let loop = Task { await owner.run(tailReadSeconds: 5) }
        let socket = try await self.follow(owner)
        socket.feed.yield(.message(frame(module, 1005)))
        try await until("the files at the server's height") { await owner.filesAt == 5 }
        try await sleep(0.3)
        let lines = module.lines()
        XCTAssertTrue(lines.contains { $0.hasPrefix("shielded/1005/file/") && $0.hasSuffix(" 409") }, lines.joined(separator: "\n"))
        XCTAssertFalse(lines.contains { $0.hasSuffix("/manifest 200") }, "no private read: \(lines.joined(separator: "\n"))")
        let pending = await owner.pending, seen = await owner.heightSeen, readIn = await owner.readIn
        XCTAssertEqual(pending, [6, 8, 9])
        XCTAssertEqual(seen, 5)
        XCTAssertEqual(readIn, 3)
        await owner.stop()
        await loop.value
        try await until("no work running") { await !owner.busy }
    }

    /// A sync whose shielded half read privately at 5 and whose Dust half's private read was refused `410` (the target
    /// moves to 7): both halves read their files as of 7, and the shielded half reads privately again at 7, so it ends at
    /// the height its files are at (spec 00105, B3, Decision 2). Dust, answered `404` from then on, is left out.
    func testATargetMovedAfterAHalfsPrivateReadReadsThatHalfAgain() async throws {
        let module = try StandInShielded(height: 5)
        let refused = Guarded(wrappedValue: false)
        let transport = RoutedTransport(module) { request in
            let path = request.url.path
            guard path.hasPrefix("/dust/") else { return nil }
            if refused.wrappedValue { return StandInUnshielded.notFound(path) }
            if path.hasSuffix("/manifest") {
                refused.wrappedValue = true
                module.height = 7
                let body = #"{"code":"height-gone","message":"refused by the stand-in","latest":7,"manifest":"/dust/7/manifest"}"#
                return HTTPResponse(status: 410, headers: ["content-type": "application/json", "x-umbra-height": "7"], body: Data(body.utf8))
            }
            return HTTPResponse(status: 416, headers: ["content-range": "bytes */0", "x-umbra-height": String(module.height)], body: Data())
        }
        var options = WalletOptions()
        options.sync.expectedGenesis = StandInShielded.genesis
        options.sync.heightAheadSeconds = 0.02
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: try keysFromSecret(followPhrase), options: options, storage: MemoryStorage(),
                                         transport: transport, scanner: CoreScanner(threads: 2))
        XCTAssertNotNil(wallet.dust)
        let w = wallet.shielded
        w.state.genesis = StandInShielded.genesis
        w.state.manifest = module.manifest(at: 2)
        w.commitments = module.file("commitments", at: 2)
        w.nullifiers = module.file("nullifiers", at: 2)
        w.state.scanned = w.commitmentsHeld
        w.state.filesHeight = 2
        let report = try await wallet.sync()
        XCTAssertNil(report.error, report.error ?? "")
        let paths = transport.paths
        XCTAssertTrue(paths.contains("/shielded/5/manifest"), paths.joined(separator: "\n"))
        XCTAssertTrue(paths.contains("/dust/5/manifest"), paths.joined(separator: "\n"))
        XCTAssertTrue(paths.contains("/shielded/7/manifest"), "a second private read at the new target: \(paths.joined(separator: "\n"))")
        XCTAssertEqual(w.state.manifest?.height, 7, "the shielded half at the height its files are at")
        XCTAssertEqual(w.state.filesHeight, 7)
        XCTAssertEqual(w.commitments, module.file("commitments", at: 7))
    }

    /// A target height that left the server's window (`410 height-gone`): the update moves to the latest height the
    /// refusal names and reads every file as of it.
    func testATargetGoneMovesEveryFileToTheLatestHeight() async throws {
        let module = try StandInShielded(height: 7)
        module.oldest = 6
        let wallet = try self.wallet(module, at: 3)
        let outcome = await wallet.update(readFiles: true, height: 5)
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertFalse(outcome.privateRead)
        XCTAssertEqual(wallet.shielded.state.filesHeight, 7)
        XCTAssertEqual(wallet.filesAt.shielded, 7)
        XCTAssertEqual(wallet.shielded.commitments, module.file("commitments", at: 7))
        let lines = module.lines()
        XCTAssertTrue(lines.contains { $0.hasPrefix("shielded/5/file/") && $0.hasSuffix(" 410") }, lines.joined(separator: "\n"))
        XCTAssertEqual(Array(lines.filter { $0.hasSuffix(" 206") }).sorted(), ["shielded/7/file/commitments bytes=252- 206", "shielded/7/file/nullifiers bytes=42- 206"])
        XCTAssertTrue(wallet.lastUpdate?.log.contains { $0.contains("every file read again as of height 7") } == true, wallet.lastUpdate?.log.joined() ?? "")
        XCTAssertFalse(latestManifest(lines))
    }

    /// A server that refuses every target height (`410 file-changed`, naming a later one): the update moves five times,
    /// then ends with the refusal as its error, the files as they were.
    func testAnUpdateMovesItsTargetFiveTimesAtMost() async throws {
        let transport = StandInTransport { request, _ in
            let parts = request.url.path.split(separator: "/").map(String.init)
            if parts.count >= 2, let h = Int(parts[1]) {
                let body = #"{"code":"file-changed","message":"rewritten since","latest":\#(h + 1),"manifest":"/shielded/\#(h + 1)/manifest"}"#
                return HTTPResponse(status: 410, headers: ["content-type": "application/json", "x-umbra-height": String(h + 1)], body: Data(body.utf8))
            }
            return HTTPResponse(status: 416, headers: ["content-range": "bytes */0", "x-umbra-height": "5"], body: Data())
        }
        var options = WalletOptions()
        options.dust = false
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: try keysFromSecret(followPhrase), options: options, storage: MemoryStorage(),
                                         transport: transport, scanner: CoreScanner(threads: 2))
        let w = wallet.shielded
        w.state.genesis = StandInShielded.genesis
        let module = try StandInShielded(height: 2)
        w.state.manifest = module.manifest(at: 2)
        w.commitments = module.file("commitments", at: 2)
        w.nullifiers = module.file("nullifiers", at: 2)
        w.state.filesHeight = 2
        let outcome = await wallet.update(readFiles: true)
        XCTAssertEqual(outcome.shielded, 0)
        let error = try XCTUnwrap(wallet.lastUpdate?.error)
        XCTAssertTrue(error.contains("file-changed") && error.contains("the target height moved 5 times"), error)
        let heights = Set(transport.sent.compactMap { request -> Int? in
            let parts = request.url.path.split(separator: "/")
            return parts.count >= 2 ? Int(parts[1]) : nil
        })
        XCTAssertEqual(heights, [5, 6, 7, 8, 9, 10], "the server's height, then five moves")
        XCTAssertEqual(w.state.filesHeight, 2, "the files as they were")
        XCTAssertEqual(wallet.filesAt.shielded, 2, "the topic's next message is the one after the files' own height")
        XCTAssertEqual(w.commitments, module.file("commitments", at: 2))
    }

    /// Range reads that find something: at a delay of 0 the update reads it privately at once (the manifest of the
    /// update's height, the masks: a sync's requests); at a delay of 3 not until 3 heights have passed since it was found,
    /// the heights counted by the update's target heights.
    func testARangeHitIsReadAfterTheDelay() async throws {
        let module = try StandInShielded(height: 5)
        let now = try self.wallet(module, at: 2, finds: true, delay: 0)
        let atOnce = await now.update(readFiles: true)
        XCTAssertTrue(atOnce.privateRead)
        XCTAssertTrue(privateRead(module.lines(), at: 5), module.lines().joined(separator: "\n"))
        XCTAssertEqual(now.shielded.state.candidates.map(\.foundHeight), [5, 5, 5], "found at the height every file was read as of")
        XCTAssertFalse(latestManifest(module.lines()))

        let later = try StandInShielded(height: 5)
        let wallet = try self.wallet(later, at: 2, finds: true, delay: 3)
        var outcome = await wallet.update(readFiles: true)
        XCTAssertFalse(outcome.privateRead, "found at 5, the delay not passed")
        XCTAssertEqual(pending(wallet), [6, 8, 9], "incoming")
        XCTAssertEqual(wallet.readIn, 3)
        XCTAssertFalse(later.lines().contains { $0.contains("manifest") || $0.contains("/masks/") })
        later.height = 7
        outcome = await wallet.update(readFiles: true)
        XCTAssertFalse(outcome.privateRead, "2 heights since 5")
        XCTAssertEqual(wallet.readIn, 1)
        XCTAssertFalse(later.lines().contains { $0.contains("manifest") || $0.contains("/masks/") })
        later.height = 8
        let before = later.count
        outcome = await wallet.update(readFiles: true)
        XCTAssertTrue(outcome.privateRead, "3 heights since 5")
        XCTAssertTrue(privateRead(later.lines(from: before), at: 8), later.lines(from: before).joined(separator: "\n"))
        XCTAssertFalse(latestManifest(later.lines()))
    }

    /// The owner of the follower in the test, an actor as the app's model: it opens stand-in sockets (closed at once
    /// while `refusing`), runs the follower's work in turn (held while `paused`).
    actor TopicOwner {
        let wallet: Wallet
        let follow: Follow
        var sockets: [FollowTests.StandInSocket] = []
        var refusing = false
        var paused = false
        var busy = false
        var works = 0
        init(_ wallet: Wallet, _ follow: Follow) {
            self.wallet = wallet
            self.follow = follow
        }
        func run(tailReadSeconds: Double) async {
            await follow.run(open: { _ in
                let socket = FollowTests.StandInSocket()
                self.sockets.append(socket)
                if self.refusing { socket.close() }
                return socket
            }, reconnectSeconds: 0.015, tailReadSeconds: tailReadSeconds, due: { Task { await self.work() } }, changed: {})
        }
        func work() async {
            while busy || paused { try? await Task.sleep(nanoseconds: 5_000_000) }
            busy = true
            works += 1
            await follow.work()
            busy = false
        }
        /// Refuses no more socket; returns how many were opened so far (the next one is not refused).
        func stopRefusing() -> Int {
            refusing = false
            return sockets.count
        }
        func set(refusing: Bool? = nil, paused: Bool? = nil) {
            if let refusing { self.refusing = refusing }
            if let paused { self.paused = paused }
        }
        func socket(_ i: Int) -> FollowTests.StandInSocket? { i < sockets.count ? sockets[i] : nil }
        var socketCount: Int { sockets.count }
        func sent(_ i: Int) -> [String] { sockets[i].sent }
        var view: SocketView { follow.socketView }
        var filesAt: Int? { wallet.filesAt.shielded }
        var pending: [Int] { wallet.shielded.state.candidates.map(\.position) }
        var spent: [Int] { wallet.shielded.state.coins[0].spentEntries }
        var commitments: [UInt8] { wallet.shielded.commitments }
        var lastOutcome: SocketOutcome? { follow.socketView.log.last?.messages.first?.outcome }
        var frames: Int { follow.socketView.frames }
        var reportKinds: [String] { wallet.reports.map(\.kind) }
        var heightSeen: Int? { wallet.heightSeen }
        var readIn: Int? { wallet.readIn }
        func stop() { follow.stop() }
    }

    /// A height's message of `shielded.generations`, as the topic sends it: the height's new bytes of each file.
    private func frame(_ module: StandInShielded, _ h: Int) -> String {
        func grown(_ name: String) -> String { Bytes.hex(Array(module.file(name, at: h)[module.file(name, at: h - 1).count...])) }
        return #"{"type":"height","messages":[{"topic":"shielded.generations","value":{"height":\#(h),"entries":{"commitments":"\#(grown("commitments"))","nullifiers":"\#(grown("nullifiers"))"}}}]}"#
    }

    private func until(_ what: String, seconds: Double = 8, _ condition: () async -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("waited for: \(what)")
    }

    private func sleep(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    /// Opens a follower's socket and takes the subscription (its work held meanwhile).
    private func follow(_ owner: TopicOwner) async throws -> FollowTests.StandInSocket {
        try await until("a socket") { await owner.socket(0) != nil }
        let v0 = await owner.socket(0)
        let first = try XCTUnwrap(v0)
        first.feed.yield(.opened)
        try await until("the subscription sent") { await owner.sent(0).count == 1 }
        first.feed.yield(.message(#"{"type":"subscribed","topics":["shielded.generations"]}"#))
        try await until("connected") { await owner.view.state == .connected }
        return first
    }

    /// The web wallet's `test/follow.test.ts`, with a wallet whose scan finds nothing: in step nothing is sent; the next
    /// height applies; a gap, then one update: every file as of the message's height, no manifest; the socket cut (every
    /// new one refused): the server's height and every file as of it, about every interval; back (connected again, a
    /// missed height): the server's height and every file as of it, then nothing. No manifest, mask or call, no sync at
    /// any point.
    func testInStepNothingAfterAMissedHeightTheFilesAsOfItWhileTheSocketIsDownTheServersHeight() async throws {
        let module = try StandInShielded(height: 2)
        let wallet = try self.wallet(module, at: 2)
        wallet.filesAt = (2, nil)
        let follow = wallet.follow()
        let owner = TopicOwner(wallet, follow)
        await owner.set(paused: true)
        let interval = 0.25
        let loop = Task { await owner.run(tailReadSeconds: interval) }
        let first = try await self.follow(owner)
        let v1 = await owner.sent(0)
        XCTAssertEqual(v1, [#"{"type":"subscribe","topics":["shielded.generations"]}"#])
        await owner.set(paused: false)
        try await sleep(0.3)
        XCTAssertEqual(module.lines(), [], "in step: nothing sent")

        // Height 3 follows 2: applied, nothing sent.
        first.feed.yield(.message(frame(module, 3)))
        try await until("height 3") { await owner.frames == 1 }
        let v2 = await owner.lastOutcome, v3 = await owner.filesAt
        XCTAssertEqual(v2, .applied)
        XCTAssertEqual(v3, 3)
        try await sleep(0.3)
        XCTAssertEqual(module.lines(), [])

        // Height 5 after 3: a gap; one update: every file as of 5, the message's height; no manifest, mask or call.
        module.height = 6
        module.published = 5
        first.feed.yield(.message(frame(module, 5)))
        try await until("height 5") { await owner.frames == 2 }
        let v4 = await owner.lastOutcome
        XCTAssertEqual(v4, .gap)
        try await until("in step at 5") { await owner.filesAt == 5 }
        XCTAssertEqual(module.lines().sorted(), ["shielded/5/file/commitments bytes=252- 206", "shielded/5/file/nullifiers bytes=42- 206"],
                       "as of the message's height: no request for the server's, which is ahead")
        let v5 = await owner.commitments, v6 = await owner.spent
        XCTAssertEqual(v5, module.file("commitments", at: 5))
        XCTAssertEqual(v6, [7], "the coin's spend, from the update's nullifier entries")
        try await sleep(0.3)
        XCTAssertEqual(module.count, 2)

        // The socket cut: every new one refused; the updates go on: the server's height, every file as of it.
        module.published = nil
        module.height = 6
        let cut = module.count
        await owner.set(refusing: true)
        let refusedFrom = await owner.socketCount
        first.feed.yield(.closed)
        first.feed.finish()
        try await until("the cut's bytes") { await owner.commitments.count == module.file("commitments", at: 6).count }
        try await sleep(interval + 0.1)
        await owner.set(paused: true)
        try await until("no work running") { await !owner.busy }
        let opened = await owner.stopRefusing()
        let v7 = await owner.socketCount
        XCTAssertGreaterThan(v7 - refusedFrom, 5, "sockets opened and refused during the cut")
        let during = module.lines(from: cut)
        XCTAssertGreaterThanOrEqual(during.count, 6, during.joined(separator: "\n"))
        XCTAssertTrue(during.allSatisfy { $0 == Self.probe || $0.range(of: #"^shielded/6/file/(commitments|nullifiers) bytes=\d+- (206|416)$"#, options: .regularExpression) != nil },
                      during.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(during.filter { $0 == Self.probe }.count, 2, "the server's height asked at each round")
        let v8 = await owner.filesAt, v9 = await owner.view
        XCTAssertEqual(v8, 6, "every file at the height of the last round")
        XCTAssertGreaterThanOrEqual(v9.tailReads, 2)

        // Back, connected again: a missed height; the tails and one manifest, then nothing.
        try await until("a socket not refused") { await owner.socketCount > opened }
        module.height = 7
        let v10 = await owner.socketCount
        let v11 = await owner.socket(v10 - 1)
        let second = try XCTUnwrap(v11)
        second.feed.yield(.opened)
        let back = module.count
        second.feed.yield(.message(#"{"type":"subscribed","topics":["shielded.generations"]}"#))
        try await until("connected again") { await owner.view.state == .connected }
        await owner.set(paused: false)
        try await until("in step at 7") { await owner.filesAt == 7 }
        XCTAssertEqual(module.lines(from: back).sorted(), ["shielded/7/file/commitments bytes=504- 206", "shielded/7/file/nullifiers bytes=84- 206",
                                                            Self.probe])
        second.feed.yield(.message(frame(module, 7)))
        try await until("height 7's message") { await owner.frames == 3 }
        let v12 = await owner.lastOutcome
        XCTAssertEqual(v12, .alreadyHeld)
        let settled = module.count
        try await sleep(0.4)
        XCTAssertEqual(module.count, settled, "in step: nothing more is sent")
        XCTAssertFalse(module.lines().contains { $0.contains("manifest") || $0.contains("/masks/") || $0.contains("/query/") },
                       "nothing found: no manifest, mask or call")
        let v13 = await owner.reportKinds
        XCTAssertTrue(v13.allSatisfy { $0 == "update" }, v13.joined(separator: ", "))
        await owner.stop()
        await loop.value
    }

    /// A topic message in step that holds something of the wallet's: shown as incoming at once; read privately (the
    /// manifest, the masks: a sync's requests) at once at a delay of 0, and at a delay of 2 once two more heights came,
    /// the heights counted by the topic's frames. A message with nothing of the wallet's sends nothing.
    func testATopicHitIsReadAfterTheDelay() async throws {
        for delay in [0, 2] {
            let module = try StandInShielded(height: 2)
            let wallet = try self.wallet(module, at: 2, finds: true, delay: delay)
            wallet.filesAt = (2, nil)
            let follow = wallet.follow()
            let owner = TopicOwner(wallet, follow)
            let loop = Task { await owner.run(tailReadSeconds: 5) }
            let socket = try await self.follow(owner)
            try await sleep(0.2)
            XCTAssertEqual(module.lines(), [], "delay \(delay): in step, nothing found: nothing sent")
            module.height = 3
            socket.feed.yield(.message(frame(module, 3)))
            try await until("height 3") { await owner.frames == 1 }
            let v1 = await owner.pending
            XCTAssertEqual(v1, [6], "delay \(delay): incoming at once")
            if delay == 0 {
                try await until("the private read") { self.privateRead(module.lines(), at: 3) }
            } else {
                try await sleep(0.3)
                XCTAssertEqual(module.lines(), [], "delay 2: nothing before 2 more heights")
                module.height = 4
                socket.feed.yield(.message(frame(module, 4)))
                try await until("height 4") { await owner.frames == 2 }
                try await sleep(0.3)
                XCTAssertEqual(module.lines(), [], "delay 2: one height since 3")
                module.height = 5
                socket.feed.yield(.message(frame(module, 5)))
                try await until("the private read after 2 heights") { self.privateRead(module.lines(), at: 5) }
            }
            XCTAssertFalse(module.lines().contains { $0.contains("/query/") }, "the masks answered 404 here: the read stops before its calls")
            XCTAssertFalse(module.lines().contains { $0.contains("/file/") }, "delay \(delay): the files came by the topic, at the read's height")
            XCTAssertFalse(latestManifest(module.lines()))
            await owner.stop()
            await loop.value
        }
    }

    /// A message's spend entries a read of the file already holds are skipped; an entry past the next one is a gap.
    func testASpendChunkOfEntriesHeldIsSkippedAndOnePastTheNextIsAGap() throws {
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
        let follow = wallet.follow()
        let d = try XCTUnwrap(wallet.dust)
        let chunks = try XCTUnwrap(try vectorJSON("dust-spends/chunks.json")["chunks"]?.array)
        let chunk = try XCTUnwrap(chunks.first { $0["first"]?.int == 4093 })
        let count = try XCTUnwrap(chunk["count"]?.int)
        func dustFrame(_ h: Int, _ spends: String) -> String {
            #"{"type":"height","messages":[{"topic":"dust.generations","value":{"height":\#(h),"entries":{"first-coins":"","first-coins-changes":"","spends":"\#(spends)"}}}]}"#
        }
        // The file read past the files' height holds the chunk's first entry: it is skipped, the others appended.
        d.spends = SpendColumns(first: 4094)
        wallet.filesAt = (100, 100)
        follow.received(dustFrame(101, chunk["bytes"]!.string!))
        XCTAssertEqual(follow.socketView.log.last?.messages.first?.outcome, .applied)
        XCTAssertEqual(d.spendsHeld, 4093 + count)
        XCTAssertEqual(wallet.filesAt.dust, 101)
        // Entries past the next one: a gap, nothing appended, out of step.
        d.spends = SpendColumns(first: 4000)
        follow.received(dustFrame(102, chunk["bytes"]!.string!))
        XCTAssertEqual(follow.socketView.log.last?.messages.first?.outcome, .gap)
        XCTAssertEqual(d.spendsHeld, 4000)
        XCTAssertNil(wallet.filesAt.dust)
        XCTAssertFalse(follow.inStep)
    }

    /// The bytes a message brings for the append-only files reach the stored files (with the state) within 30 seconds,
    /// never while the wallet works; Stop saves what waits.
    func testAMessagesBytesAreSavedWithin30Seconds() throws {
        let module = try StandInShielded(height: 3)
        let storage = MemoryStorage()
        let wallet = try self.wallet(module, at: 2, finds: true, delay: 100, storage: storage)
        try wallet.saveFiles()
        wallet.filesAt = (2, nil)
        let follow = wallet.follow()
        var now = 1000.0
        follow.clock = { now }
        let key = "\(wallet.storagePrefix)/shielded/commitments"
        XCTAssertFalse(follow.received(frame(module, 3)), "found, and the delay of 100 blocks not passed")
        XCTAssertEqual(follow.socketView.log.last?.messages.first?.outcome, .applied)
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 2), "not yet")
        now += 29
        _ = follow.tick {}
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 2), "not before 30 seconds")
        follow.holdFrames()
        now += 2
        _ = follow.tick {}
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 2), "not while the wallet works")
        follow.releaseFrames()
        _ = follow.tick {}
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 3))
        let reopened = try Wallet.withKeys(server: "http://stand-in", keys: wallet.keys, storage: storage, transport: module.transport)
        XCTAssertEqual(reopened.shielded.state.candidates.map(\.position), [6], "the state with it")
        XCTAssertEqual(reopened.shielded.state.candidates.first?.foundHeight, 3, "found at the message's height")
        XCTAssertEqual(reopened.shielded.state.scanned, 7)
        // Stop saves what waits.
        wallet.filesAt = (3, nil)
        module.height = 4
        follow.received(frame(module, 4))
        wallet.stopFollowing()
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 4))
        XCTAssertEqual(module.count, 0, "nothing sent")
    }

    /// The ledger parameters read at one sync, then answered `503` at the next: the wallet holds none after it, so a
    /// draft refuses and a transfer syncs first (spec 00105, B4).
    func testAFailedParameterReadLeavesNoParameters() async throws {
        let module = try StandInShielded(height: 5)
        let reads = Guarded(wrappedValue: 0)
        let transport = RoutedTransport(module) { request in
            guard request.url.path == "/chain/parameters" else { return nil }
            reads.wrappedValue += 1
            if reads.wrappedValue == 1 {
                return HTTPResponse(status: 200, headers: ["content-type": "application/json"], body: Data(#"{"parameters":"00","shieldedRootTtl":3600}"#.utf8))
            }
            return HTTPResponse(status: 503, headers: ["content-type": "application/json"],
                                body: Data(#"{"error":{"code":"unavailable","message":"the node is not reachable"}}"#.utf8))
        }
        let wallet = try self.wallet(module, at: 2, transport: transport)
        _ = try await wallet.sync()
        XCTAssertEqual(wallet.parameters?["parameters"]?.string, "00")
        module.height = 6
        let second = try await wallet.sync()
        XCTAssertNil(second.error, "a note, not the sync's error")
        XCTAssertEqual(reads.wrappedValue, 2)
        XCTAssertNil(wallet.parameters, "none held after the failed read")
        XCTAssertThrowsError(try wallet.transferInputs(TransferRequest(tokenType: Data(count: 32), amount: "1", to: "x"), now: 0)) { error in
            XCTAssertEqual(errorMessage(error), "the server gave no ledger parameters: the fee cannot be priced")
        }
    }

    /// A private read that fails (the stand-in serves no masks) is not made again before a new height arrives: the
    /// follower runs a due read at once, and would otherwise send them back to back. At the next height it is made once
    /// more (spec 00105, B6).
    func testAPrivateReadThatFailedWaitsForANewHeight() async throws {
        let module = try StandInShielded(height: 2)
        let wallet = try self.wallet(module, at: 2, finds: true, delay: 0)
        wallet.filesAt = (2, nil)
        let follow = wallet.follow()
        let owner = TopicOwner(wallet, follow)
        let loop = Task { await owner.run(tailReadSeconds: 5) }
        let socket = try await self.follow(owner)
        for h in [3, 4] {
            module.height = h
            socket.feed.yield(.message(frame(module, h)))
            try await until("the private read at \(h)") { self.privateRead(module.lines(), at: h) }
            try await sleep(0.5)
            let lines = module.lines()
            XCTAssertEqual(lines.filter { $0 == "shielded/\(h)/manifest 200" }.count, 1, lines.joined(separator: "\n"))
            let left = await owner.readIn
            XCTAssertEqual(left, 1, "the read waits for a new height")
        }
        await owner.stop()
        await loop.value
        try await until("no work running") { await !owner.busy }
    }

    /// A pass that fails before its private read (the store full: the files' save refused) is not run again before a
    /// new height arrives either: one update a height, not updates back to back (spec 00105, B6).
    func testAPassThatFailedBeforeItsPrivateReadWaitsForANewHeight() async throws {
        let module = try StandInShielded(height: 2)
        let storage = FailingStorage()
        let wallet = try self.wallet(module, at: 2, finds: true, delay: 0, storage: storage)
        wallet.filesAt = (2, nil)
        storage.failingSuffix = "/commitments"
        let follow = wallet.follow()
        let owner = TopicOwner(wallet, follow)
        let loop = Task { await owner.run(tailReadSeconds: 5) }
        let socket = try await self.follow(owner)
        for (i, h) in [3, 4].enumerated() {
            module.height = h
            socket.feed.yield(.message(frame(module, h)))
            try await until("the update at \(h)") { await owner.reportKinds.filter { $0 == "update" }.count > i }
            try await sleep(0.5)
            let updates = await owner.reportKinds.filter { $0 == "update" }.count
            XCTAssertEqual(updates, i + 1, "one update at \(h)")
        }
        let lines = module.lines()
        XCTAssertFalse(lines.contains { $0.hasSuffix("/manifest 200") }, "no private read: \(lines.joined(separator: "\n"))")
        await owner.stop()
        await loop.value
        try await until("no work running") { await !owner.busy }
    }

    /// A stored commitments file and a stored Dust map, each with one byte changed: an update at the files' height reads
    /// each whole again in place of the copy, of the same length, and saves it, so the next launch loads the repaired
    /// files (spec 00105, B7).
    func testARepairOfTheSameLengthIsSaved() async throws {
        let module = try StandInShielded(height: 5)
        let era = 0
        let map = (0..<(4 * 6)).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
        let mapTag = try fileEtag(genesis: StandInShielded.genesis, era: era, module: SyncModule.dust.rawValue, name: "first-coins", bytes: map)
        let example = try parseManifest(.dust, String(decoding: try vectorData("manifest/dust-mainnet.json"), as: UTF8.self))
        let dustManifest = Manifest(module: .dust, format: example.format, genesis: StandInShielded.genesis, height: 5, blockHash: example.blockHash,
                                    blockTime: example.blockTime, oldestHeight: 5, globalTtl: example.globalTtl, eraFirstHeight: era,
                                    parameters: example.parameters, profile: example.profile,
                                    names: example.names.mapValues { var entry = $0; entry.changed = entry.changed?.map { $0.map { _ in 5 } }; return entry })
        let transport = RoutedTransport(module) { request in
            let path = request.url.path
            guard path.hasPrefix("/dust/") else { return nil }
            var headers = ["x-umbra-height": "5"]
            if path == "/dust/5/manifest" {
                headers["content-type"] = "application/json"
                return HTTPResponse(status: 200, headers: headers, body: Data(try! writeManifest(dustManifest).utf8))
            }
            guard path == "/dust/5/file/first-coins", let from = request.headers["Range"].flatMap({ Int($0.dropFirst("bytes=".count).dropLast()) }) else {
                headers["content-range"] = "bytes */0"
                return HTTPResponse(status: 416, headers: headers, body: Data())
            }
            headers["etag"] = "\"\(mapTag)\""
            if from >= map.count {
                headers["content-range"] = "bytes */\(map.count)"
                return HTTPResponse(status: 416, headers: headers, body: Data())
            }
            headers["content-range"] = "bytes \(from)-\(map.count - 1)/\(map.count)"
            return HTTPResponse(status: 206, headers: headers, body: Data(map[from...]))
        }
        var options = WalletOptions()
        options.sync.expectedGenesis = StandInShielded.genesis
        let storage = MemoryStorage()
        let keys = try keysFromSecret(followPhrase)
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: keys, options: options, storage: storage, transport: transport,
                                         scanner: CoreScanner(threads: 2))
        let w = wallet.shielded
        w.state.genesis = StandInShielded.genesis
        w.state.manifest = module.manifest(at: 5)
        w.commitments = module.file("commitments", at: 5)
        w.commitments[40] ^= 0xff
        w.nullifiers = module.file("nullifiers", at: 5)
        w.state.scanned = w.commitmentsHeld
        w.state.filesHeight = 5
        let d = try XCTUnwrap(wallet.dust)
        d.state.genesis = StandInShielded.genesis
        d.state.eraFirstHeight = era
        d.map = map
        d.map[5] ^= 0xff
        d.state.scanned = d.mapHeld
        d.state.filesHeight = 5
        try wallet.saveFiles()
        wallet.see(5)

        await wallet.update(readFiles: true, height: 5)
        XCTAssertNil(wallet.lastUpdate?.error, wallet.lastUpdate?.error ?? "")
        XCTAssertEqual(w.commitments, module.file("commitments", at: 5), "repaired in memory")
        XCTAssertEqual(d.map, map)
        let reopened = try Wallet.withKeys(server: "http://stand-in", keys: keys, options: options, storage: storage, transport: transport)
        XCTAssertEqual(reopened.shielded.commitments, module.file("commitments", at: 5), "the repaired commitments saved")
        XCTAssertEqual(reopened.dust?.map, map, "the repaired map saved")
    }
}
