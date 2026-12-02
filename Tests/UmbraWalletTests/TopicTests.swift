// The files read between syncs, with no mask and no call: the tail reads (`Wallet.watch`), the step that puts the files
// in step with the topic (`Wallet.step`), and the following that runs them (`Follow`: nothing sent in step, one manifest
// after a gap, tail reads while the socket is down), against a stand-in `mod-shielded` whose files grow with the fixture
// chain's heights (the commitments file of
// `commitments-file/fixture-chain.json`, two made-up nullifier entries a height). The wallet is the scan vector's
// wallet A, opened from its Zswap seed (no Dust half), so the scan finds its entries 0, 1, 2, 6, 8, 9, 11, 12 and 13.
// Ported from the web wallet's `test/follow.test.ts`. Needs no server.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// A stand-in `mod-shielded` at a height the test moves: its manifest (Mainnet's example manifest given the stand-in's
/// genesis, height, counts and etags, `commitments` and `nullifiers` only) and its files' tails as the core answers them
/// (`206` with `Content-Range` and the file's `ETag`, `416` with `bytes */<size>`; a closed range too). Every request is
/// a line: `<path> <range> <status>`.
final class StandInShielded: @unchecked Sendable {
    static let genesis = String(repeating: "a1", count: 32)
    private let lock = NSLock()
    private var heightNow: Int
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

    var height: Int {
        get { lock.withLock { heightNow } }
        set { lock.withLock { heightNow = newValue } }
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
        let h = height
        let path = request.url.path.hasPrefix("/") ? String(request.url.path.dropFirst()) : request.url.path
        let range = request.headers["Range"]
        func log(_ status: Int) -> Int {
            lock.withLock { linesNow.append("\(path)\(range.map { " \($0)" } ?? "") \(status)") }
            return status
        }
        if path == "mod-shielded/manifest" {
            return HTTPResponse(status: log(200), headers: ["content-type": "application/json"], body: Data(try! writeManifest(manifest(at: h)).utf8))
        }
        let name = request.url.lastPathComponent
        guard path == "mod-shielded/file/\(name)", let range, ["commitments", "nullifiers"].contains(name) else {
            return HTTPResponse(status: log(404), headers: [:], body: Data())
        }
        let bytes = file(name, at: h)
        var headers = ["etag": "\"\(etag(name, at: h))\""]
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

final class TopicTests: XCTestCase {
    /// Wallet A of the scan's vector, opened from its Zswap seed (no Dust half), as a sync at height `h` of the stand-in
    /// left it: the files of that height, scanned, its manifest, and a coin whose nullifier is the stand-in's entry 7.
    func wallet(_ module: StandInShielded, at h: Int, storage: Storage = MemoryStorage()) throws -> Wallet {
        let scan = try vectorJSON("commitments-file/scan.json")
        let a = try XCTUnwrap(scan["wallets"]?.array?.first { $0["name"]?.string == "A" })
        let keys = try WalletKeys.fromZswapSeed(seed: Data(try hexBytes(a["stream"])))
        var options = WalletOptions()
        options.sync.expectedGenesis = StandInShielded.genesis
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: keys, options: options, storage: storage, transport: module.transport,
                                         scanner: CoreScanner(threads: 2))
        let w = wallet.shielded
        w.state.genesis = StandInShielded.genesis
        w.state.manifest = module.manifest(at: h)
        w.commitments = module.file("commitments", at: h)
        w.nullifiers = module.file("nullifiers", at: h)
        w.state.scanned = w.commitmentsHeld
        let entry7 = Array(module.nullifierFile[(7 * 7)..<(8 * 7)])
        w.state.coins = [WalletCoin(position: 0, commitment: String(repeating: "00", count: 32), nonce: String(repeating: "00", count: 32),
                                    type: String(repeating: "00", count: 32), value: "1", nullifier: Bytes.hex(entry7 + [UInt8](repeating: 0, count: 25)),
                                    foundAt: h, spentEntries: [], spend: nil, cleanReads: [], pathHeight: nil, sentIn: nil)]
        return wallet
    }

    private func pending(_ wallet: Wallet) -> [Int] { wallet.shielded.state.candidates.map(\.position) }

    /// The tail reads: the files' tails alone, `bytes=<held>-` with no manifest, mask or call; the scan's matches incoming,
    /// a spend in the new nullifier entries shown at once; a second read finds nothing new (`416` of the size held); the
    /// files and the state saved.
    func testTheTailReadsSendNoManifestMaskOrCall() async throws {
        let module = try StandInShielded(height: 5)
        let storage = MemoryStorage()
        let wallet = try self.wallet(module, at: 2, storage: storage)
        let gained = await wallet.watch()
        XCTAssertEqual(gained.shielded, 6 + 6, "commitment entries 5 to 10 and nullifier entries 4 to 9")
        XCTAssertEqual(module.lines().sorted(), ["mod-shielded/file/commitments bytes=180- 206", "mod-shielded/file/nullifiers bytes=28- 206"])
        XCTAssertEqual(wallet.shielded.commitments, module.file("commitments", at: 5))
        XCTAssertEqual(wallet.shielded.nullifiers, module.file("nullifiers", at: 5))
        XCTAssertEqual(pending(wallet), [6, 8, 9], "the scan's matches, incoming")
        XCTAssertEqual(wallet.shielded.state.coins[0].spentEntries, [7], "the coin's spend, shown at once")
        let report = try XCTUnwrap(wallet.lastFileCheck)
        XCTAssertEqual(report.kind, "tail reads")
        XCTAssertNil(report.error)
        XCTAssertEqual(report.totals.calls, 0)
        XCTAssertEqual(wallet.reports.last?.kind, "tail reads")
        XCTAssertNil(wallet.lastIncrementalSync, "not a sync")
        XCTAssertTrue(report.log.contains("shielded spends: 6 new nullifier entries, 1 coin newly spent"), report.log.joined())
        XCTAssertTrue(report.phases.first { $0.phase == "shielded · files" }?.note?.contains("etag checked: commitments, nullifiers") == true)
        // Saved: the files and the state, as a later launch reads them.
        let prefix = wallet.storagePrefix
        XCTAssertEqual(try storage.read("\(prefix)/shielded/commitments").map { [UInt8]($0) }, module.file("commitments", at: 5))
        let reopened = try Wallet.withKeys(server: "http://stand-in", keys: wallet.keys, storage: storage, transport: module.transport)
        XCTAssertEqual(reopened.shielded.state.candidates.map(\.position), [6, 8, 9])
        XCTAssertEqual(reopened.shielded.state.coins.first?.spentEntries, [7])
        XCTAssertEqual(reopened.shielded.nullifiersHeld, 10)

        // Nothing new: a 416 of the size held for each file, checked; nothing gained.
        let before = module.count
        let again = await wallet.watch()
        XCTAssertEqual(again.shielded, 0)
        XCTAssertEqual(module.lines(from: before).sorted(), ["mod-shielded/file/commitments bytes=396- 416", "mod-shielded/file/nullifiers bytes=70- 416"])
        XCTAssertFalse(module.lines().contains { $0.contains("manifest") || $0.contains("/masks/") || $0.contains("/query/") })
    }

    /// The step: one manifest, the files brought to exactly its counts by closed ranges with no If-Match, the scan and the
    /// spends; the files then at its height. Behind the files: nothing read, at no height.
    func testTheStepReadsOneManifestAndTheFilesToItsCounts() async throws {
        let module = try StandInShielded(height: 5)
        let wallet = try self.wallet(module, at: 3)
        await wallet.step(shielded: true, dust: false)
        XCTAssertEqual(wallet.filesAt.shielded, 5)
        XCTAssertEqual(module.lines().sorted(), ["mod-shielded/file/commitments bytes=252-395 206", "mod-shielded/file/nullifiers bytes=42-69 206",
                                                  "mod-shielded/manifest 200"])
        XCTAssertTrue(module.transport.sent.allSatisfy { $0.headers["If-Match"] == nil })
        XCTAssertEqual(pending(wallet), [8, 9])
        XCTAssertEqual(wallet.shielded.state.coins[0].spentEntries, [7])
        XCTAssertEqual(wallet.lastFileCheck?.kind, "in step")
        XCTAssertEqual(wallet.lastFileCheck?.totals.calls, 0)
        // A manifest behind the files (another server's): nothing read, nothing dropped, at no known height.
        module.height = 4
        let before = module.count
        wallet.filesAt.shielded = nil
        await wallet.step(shielded: true, dust: false)
        XCTAssertNil(wallet.filesAt.shielded)
        XCTAssertEqual(module.lines(from: before), ["mod-shielded/manifest 200"])
        XCTAssertEqual(wallet.shielded.commitmentsHeld, 11)
    }

    /// The owner of the follower in the test, an actor as the app's model: it opens stand-in sockets (closed at once
    /// while `refusing`), runs the follower's work in turn (held while `paused`), and counts the syncs asked for.
    actor TopicOwner {
        let wallet: Wallet
        let follow: Follow
        var sockets: [FollowTests.StandInSocket] = []
        var refusing = false
        var paused = false
        var busy = false
        var syncsAsked = 0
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
            }, reconnectSeconds: 0.015, tailReadSeconds: tailReadSeconds, due: { due in
                switch due {
                case .sync: self.syncsAsked += 1
                case .work: Task { await self.work() }
                }
            }, changed: {})
        }
        func work() async {
            while busy || paused { try? await Task.sleep(nanoseconds: 5_000_000) }
            busy = true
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
        func stop() { follow.stop() }
    }

    /// A height's message of `mod-shielded.generations`, as the topic sends it: the height's new bytes of each file.
    private func frame(_ module: StandInShielded, _ h: Int) -> String {
        func grown(_ name: String) -> String { Bytes.hex(Array(module.file(name, at: h)[module.file(name, at: h - 1).count...])) }
        return #"{"type":"height","messages":[{"topic":"mod-shielded.generations","value":{"height":\#(h),"entries":{"commitments":"\#(grown("commitments"))","nullifiers":"\#(grown("nullifiers"))"}}}]}"#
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

    /// The web wallet's `test/follow.test.ts`: in step nothing is sent; the next height applies, its match incoming; a gap,
    /// then exactly one manifest and the files brought to its counts; the socket cut (every new one refused): only the
    /// files' tails, about every interval, and the cut's matches incoming before the socket is back; back: one manifest
    /// and the files to its counts, then nothing. No mask, no call, no sync at any point.
    func testInStepNothingAfterAGapOneManifestWhileTheSocketIsDownTheTails() async throws {
        let module = try StandInShielded(height: 2)
        let wallet = try self.wallet(module, at: 2)
        wallet.filesAt = (2, nil)
        let follow = wallet.follow(everyHeights: 0)
        let owner = TopicOwner(wallet, follow)
        await owner.set(paused: true)
        let interval = 0.25
        let loop = Task { await owner.run(tailReadSeconds: interval) }
        try await until("a socket") { await owner.socket(0) != nil }
        let v1 = await owner.socket(0)
        let first = try XCTUnwrap(v1)
        first.feed.yield(.opened)
        try await until("the subscription sent") { await owner.sent(0).count == 1 }
        let v2 = await owner.sent(0)
        XCTAssertEqual(v2, [#"{"type":"subscribe","topics":["mod-shielded.generations"]}"#])
        first.feed.yield(.message(#"{"type":"subscribed","topics":["mod-shielded.generations"]}"#))
        try await until("connected") { await owner.view.state == .connected }
        await owner.set(paused: false)
        try await sleep(0.3)
        XCTAssertEqual(module.lines(), [], "in step: nothing sent")

        // Height 3 follows 2: applied, its match incoming, nothing sent.
        first.feed.yield(.message(frame(module, 3)))
        try await until("height 3") { await owner.frames == 1 }
        let v3 = await owner.lastOutcome
        XCTAssertEqual(v3, .applied)
        let v4 = await owner.filesAt
        XCTAssertEqual(v4, 3)
        let v5 = await owner.pending
        XCTAssertEqual(v5, [6])
        try await sleep(0.3)
        XCTAssertEqual(module.lines(), [])

        // Height 5 after 3: a gap, not applied; one manifest and the files brought to exactly its counts.
        module.height = 5
        first.feed.yield(.message(frame(module, 5)))
        try await until("height 5") { await owner.frames == 2 }
        let v6 = await owner.lastOutcome
        XCTAssertEqual(v6, .gap)
        try await until("in step at 5") { await owner.filesAt == 5 }
        XCTAssertEqual(module.lines().sorted(), ["mod-shielded/file/commitments bytes=252-395 206", "mod-shielded/file/nullifiers bytes=42-69 206",
                                                  "mod-shielded/manifest 200"])
        let v7 = await owner.commitments
        XCTAssertEqual(v7, module.file("commitments", at: 5))
        let v8 = await owner.pending
        XCTAssertEqual(v8, [6, 8, 9])
        let v9 = await owner.spent
        XCTAssertEqual(v9, [7], "the coin's spend, from the step's nullifier entries")
        try await sleep(0.3)
        XCTAssertEqual(module.count, 3)

        // The socket cut: every new one refused (it closes at once); the tail reads go on, the files' reads alone; a coin
        // of the wallet's in a block of the cut shows as incoming before the socket is back.
        module.height = 6
        let cut = module.count
        await owner.set(refusing: true)
        let refusedFrom = await owner.socketCount
        first.feed.yield(.closed)
        first.feed.finish()
        try await until("the cut's matches") { await owner.pending.contains(13) }
        try await sleep(interval + 0.1)
        // Back: the work asked for meanwhile waits, the socket opens again at height 7.
        await owner.set(paused: true)
        try await until("no work running") { await !owner.busy }
        let opened = await owner.stopRefusing()
        let v10 = await owner.socketCount
        XCTAssertGreaterThan(v10 - refusedFrom, 5, "sockets opened and refused during the cut")
        let during = module.lines(from: cut)
        XCTAssertGreaterThanOrEqual(during.count, 4, during.joined(separator: "\n"))
        XCTAssertTrue(during.allSatisfy { $0.range(of: #"^mod-shielded/file/(commitments|nullifiers) bytes=\d+- (206|416)$"#, options: .regularExpression) != nil },
                      during.joined(separator: "\n"))
        let v11 = await owner.pending
        XCTAssertEqual(v11, [6, 8, 9, 11, 12, 13])
        let v12 = await owner.filesAt
        XCTAssertNil(v12)
        let v13 = await owner.view
        XCTAssertGreaterThanOrEqual(v13.tailReads, 2)

        try await until("a socket not refused") { await owner.socketCount > opened }
        module.height = 7
        let v14 = await owner.socketCount
        let v15 = await owner.socket(v14 - 1)
        let second = try XCTUnwrap(v15)
        second.feed.yield(.opened)
        let back = module.count
        second.feed.yield(.message(#"{"type":"subscribed","topics":["mod-shielded.generations"]}"#))
        try await until("connected again") { await owner.view.state == .connected }
        await owner.set(paused: false)
        try await until("in step at 7") { await owner.filesAt == 7 }
        XCTAssertEqual(module.lines(from: back).sorted(), ["mod-shielded/file/commitments bytes=504-539 206", "mod-shielded/file/nullifiers bytes=84-97 206",
                                                            "mod-shielded/manifest 200"])
        second.feed.yield(.message(frame(module, 7)))
        try await until("height 7's message") { await owner.frames == 3 }
        let v16 = await owner.lastOutcome
        XCTAssertEqual(v16, .alreadyHeld)
        let settled = module.count
        try await sleep(0.4)
        XCTAssertEqual(module.count, settled, "in step: nothing more is sent")
        // No sync ran on its own: no mask, no call, whatever the messages and the scan found.
        XCTAssertFalse(module.lines().contains { $0.contains("/masks/") || $0.contains("/query/") })
        let v17 = await owner.syncsAsked
        XCTAssertEqual(v17, 0)
        let v18 = await owner.reportKinds
        let v19 = await owner.reportKinds
        XCTAssertTrue(v19.allSatisfy { $0 == "tail reads" || $0 == "in step" }, v18.joined(separator: ", "))
        let v20 = await owner.view
        XCTAssertGreaterThanOrEqual(v20.steps, 2)
        await owner.stop()
        await loop.value
    }

    /// A message's spend entries a read of the file already holds are skipped; an entry past the next one is a gap.
    func testASpendChunkOfEntriesHeldIsSkippedAndOnePastTheNextIsAGap() throws {
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
        let follow = wallet.follow(everyHeights: 0)
        let d = try XCTUnwrap(wallet.dust)
        let chunks = try XCTUnwrap(try vectorJSON("dust-spends/chunks.json")["chunks"]?.array)
        let chunk = try XCTUnwrap(chunks.first { $0["first"]?.int == 4093 })
        let count = try XCTUnwrap(chunk["count"]?.int)
        func dustFrame(_ h: Int, _ spends: String) -> String {
            #"{"type":"height","messages":[{"topic":"mod-dust.generations","value":{"height":\#(h),"entries":{"first-coins":"","first-coins-changes":"","spends":"\#(spends)"}}}]}"#
        }
        // The file read past the files' height holds the chunk's first entry: it is skipped, the others appended.
        d.spends = SpendColumns(first: 4094)
        wallet.filesAt = (100, 100)
        XCTAssertFalse(follow.received(dustFrame(101, chunk["bytes"]!.string!)))
        XCTAssertEqual(follow.socketView.log.last?.messages.first?.outcome, .applied)
        XCTAssertEqual(d.spendsHeld, 4093 + count)
        XCTAssertEqual(wallet.filesAt.dust, 101)
        // Entries past the next one: a gap, nothing appended, out of step.
        d.spends = SpendColumns(first: 4000)
        XCTAssertFalse(follow.received(dustFrame(102, chunk["bytes"]!.string!)))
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
        let wallet = try self.wallet(module, at: 2, storage: storage)
        try wallet.saveFiles()
        wallet.filesAt = (2, nil)
        let follow = wallet.follow(everyHeights: 0)
        var now = 1000.0
        follow.clock = { now }
        let key = "\(wallet.storagePrefix)/shielded/commitments"
        XCTAssertFalse(follow.received(frame(module, 3)))
        XCTAssertEqual(follow.socketView.log.last?.messages.first?.outcome, .applied)
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 2), "not yet")
        now += 29
        _ = follow.tick { _ in }
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 2), "not before 30 seconds")
        follow.holdFrames()
        now += 2
        _ = follow.tick { _ in }
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 2), "not while the wallet works")
        follow.releaseFrames()
        _ = follow.tick { _ in }
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 3))
        let reopened = try Wallet.withKeys(server: "http://stand-in", keys: wallet.keys, storage: storage, transport: module.transport)
        XCTAssertEqual(reopened.shielded.state.candidates.map(\.position), [6], "the state with it")
        XCTAssertEqual(reopened.shielded.state.scanned, 7)
        // Stop saves what waits.
        wallet.filesAt = (3, nil)
        module.height = 4
        XCTAssertFalse(follow.received(frame(module, 4)))
        wallet.stopFollowing()
        XCTAssertEqual(try storage.read(key).map { [UInt8]($0) }, module.file("commitments", at: 4))
        XCTAssertEqual(module.count, 0, "nothing sent")
    }
}
