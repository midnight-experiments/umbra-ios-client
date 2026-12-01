// The tests of the following of new heights (`Follow.swift`), with no server: the web wallet's own answer replayed step
// for step (`Fixtures/follow-web-wallet.json`, written by `scripts/follow-web-wallet.mts` from the web wallet's class
// `Follow`), then what the Swift port adds: frames held during the wallet's other operations, the frames it reads
// more strictly, the files appended in place, the record kept after Stop, and the socket's loop with a stand-in
// socket (the subscription, the frames, a sync due, the reconnect after its delay, Stop).
//
// The wallet is the BIP-39 test phrase of 32 zero bytes of entropy (public), its storage in memory; what its files hold
// is set by each case. Where the web wallet reads the heights its files are at from its manifests (made-up there), the
// replay gives them to the follower (`synced(shielded:dust:)`), and its stand-in sync sets the counts the web wallet's
// real sync reached.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// The BIP-39 test phrase of 32 zero bytes of entropy: public.
let followPhrase = Array(repeating: "abandon", count: 23).joined(separator: " ") + " art"
let followServer = "http://127.0.0.1:10540"

private func fixtureURL(_ name: String) -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
}

/// A JSON value's text with every object's keys sorted: two values compare by content.
private func sortedText(_ value: JSONValue) -> String {
    switch value {
    case let .object(members):
        return "{" + members.sorted { $0.0 < $1.0 }.map { "\"\($0.0)\":\(sortedText($0.1))" }.joined(separator: ",") + "}"
    case let .array(items):
        return "[" + items.map(sortedText).joined(separator: ",") + "]"
    default:
        return value.compactText
    }
}

private func n(_ v: Int) -> JSONValue { .number(JSONNumber(v)) }
private func orNull(_ v: Int?) -> JSONValue { v.map(n) ?? .null }
private func s(_ v: String) -> JSONValue { .string(v) }

final class FollowTests: XCTestCase {
    // MARK: - the web wallet's answer, replayed

    /// What the web wallet's harness records after each step, from the Swift side.
    private func record(_ wallet: Wallet, sent: [String], sockets: Int, syncs: Int, syncing: Bool) throws -> JSONValue {
        let view = try wallet.view()
        var socket: JSONValue = .null
        if let k = view.socket {
            socket = .object([
                ("url", s(k.url)), ("state", s(k.state.rawValue)), ("topics", .array(k.topics.map(s))), ("frames", n(k.frames)), ("bytes", n(k.bytes)),
                ("gaps", n(k.gaps)), ("shieldedHeight", orNull(k.shieldedHeight)), ("dustHeight", orNull(k.dustHeight)),
                ("everyHeights", n(k.everyHeights)), ("sinceSync", n(k.sinceSync)),
                ("log", .array(k.log.map { f in
                    .object([("type", s(f.type)), ("bytes", n(f.bytes)), ("height", orNull(f.height)),
                             ("messages", .array(f.messages.map { m in
                                 .object([("topic", s(m.topic)), ("height", n(m.height)),
                                          ("entries", .array(m.entries.map { .array([s($0.name), n($0.bytes)]) })), ("outcome", s(m.outcome.rawValue))])
                             }))])
                })),
                ("lastFrame", s(k.lastFrame)),
            ])
        }
        let following: JSONValue = view.following.map {
            .object([("connected", .bool($0.connected)), ("shieldedHeight", orNull($0.shieldedHeight)), ("dustHeight", orNull($0.dustHeight)),
                     ("frames", n($0.frames)), ("gaps", n($0.gaps))])
        } ?? .null
        return .object([("socket", socket), ("following", following), ("wallet", holdings(wallet)), ("sent", .array(sent.map(s))),
                        ("sockets", n(sockets)), ("syncs", n(syncs)), ("syncing", .bool(syncing))])
    }

    private func holdings(_ wallet: Wallet) -> JSONValue {
        let w = wallet.shielded
        let d = wallet.dust!
        return .object([
            ("shielded", .object([
                ("commitmentsHeld", n(w.commitmentsHeld)), ("nullifiersHeld", n(w.nullifiersHeld)), ("scanned", n(w.state.scanned)),
                ("candidates", .array(w.state.candidates.map { n($0.position) })),
                ("coins", .array(w.state.coins.map { .object([("position", n($0.position)), ("nullifier", s($0.nullifier)), ("spentEntries", .array($0.spentEntries.map(n)))]) })),
            ])),
            ("dust", .object([
                ("mapHeld", n(d.mapHeld)), ("scanned", n(d.state.scanned)), ("candidates", .array(d.state.candidates.map { n($0.index) })),
                ("changesHeld", orNull(d.state.changesHeld)),
                ("chains", .array(d.state.chains.map { .object([("index", n($0.index)), ("record", s(Bytes.hex($0.record)))]) })),
                ("spendsHeld", n(d.spendsHeld)),
            ])),
        ])
    }

    private static let noCoin = DustCoin(initialValue: "0", nonce: Data(count: 32), seq: 0, ctime: 0, backingNight: String(repeating: "00", count: 32), mtIndex: 0)

    private func coin(position: Int, nullifier: String, spentEntries: [Int], foundAt: Int) -> WalletCoin {
        let zero = String(repeating: "00", count: 32)
        return WalletCoin(position: position, commitment: zero, nonce: zero, type: zero, value: "0", nullifier: nullifier, foundAt: foundAt,
                          spentEntries: spentEntries, spend: nil, cleanReads: [], pathHeight: nil, sentIn: nil)
    }

    /// Sets what the wallet's halves hold, as the web wallet's harness does (`apply`). Returns the heights its files
    /// are at (the web wallet's made-up manifests).
    private func apply(_ wallet: Wallet, _ setup: JSONValue) throws -> (Int?, Int?) {
        var heights: (Int?, Int?) = (nil, nil)
        if let sh = setup["shielded"] {
            let start = sh["start"]!.array!.map { $0.int! }
            heights.0 = sh["height"]!.int!
            wallet.shielded.state.start = (start[0], start[1])
            wallet.shielded.state.scanned = sh["scanned"]!.int!
            wallet.shielded.state.coins = try (sh["coins"]?.array ?? []).map {
                coin(position: $0["position"]!.int!, nullifier: try XCTUnwrap($0["nullifier"]?.string), spentEntries: $0["spentEntries"]!.array!.map { $0.int! },
                     foundAt: heights.0!)
            }
        }
        if let du = setup["dust"] {
            let d = wallet.dust!
            let start = du["start"]!.array!.map { $0.int! }
            heights.1 = du["height"]!.int!
            d.state.start = (start[0], start[1])
            d.spends = SpendColumns(first: start[0])
            d.state.scanned = du["scanned"]!.int!
            d.state.changesHeld = du["changesHeld"]?.int
            d.state.chains = try (du["chains"]?.array ?? []).map {
                DustChain(index: $0["index"]!.int!, record: Data(try hexBytes($0["record"])), first: Self.noCoin, last: Self.noCoin, steps: 0, status: .checked,
                          commitmentPathHeight: nil, generationPathHeight: nil, commitmentPath: nil, generationPath: nil, sentIn: nil)
            }
        }
        return heights
    }

    /// Sets what the wallet holds as the web wallet's real sync left it: the counts, the coins, the candidates.
    private func reach(_ wallet: Wallet, _ holdings: JSONValue) throws {
        let sh = holdings["shielded"]!
        let w = wallet.shielded
        w.commitments = []
        w.nullifiers = []
        w.state.start = (sh["commitmentsHeld"]!.int!, sh["nullifiersHeld"]!.int!)
        w.state.scanned = sh["scanned"]!.int!
        w.state.candidates = sh["candidates"]!.array!.map { ShieldedCandidate(position: $0.int!, entry: Data(count: commitmentEntryBytes), tries: 0) }
        w.state.coins = try sh["coins"]!.array!.map {
            coin(position: $0["position"]!.int!, nullifier: try XCTUnwrap($0["nullifier"]?.string), spentEntries: $0["spentEntries"]!.array!.map { $0.int! }, foundAt: 0)
        }
        let du = holdings["dust"]!
        let d = wallet.dust!
        d.map = []
        d.state.start = (du["spendsHeld"]!.int!, du["mapHeld"]!.int!)
        d.spends = SpendColumns(first: du["spendsHeld"]!.int!)
        d.state.scanned = du["scanned"]!.int!
        d.state.changesHeld = du["changesHeld"]?.int
        d.state.candidates = du["candidates"]!.array!.map { DustCandidate(index: $0.int!, tries: 0) }
        XCTAssertEqual(du["chains"]?.array?.count, 0, "the test phrase has no Dust chain")
    }

    func testOutcomesEqualTheWebWallets() throws {
        let fixture = try JSON.value(String(decoding: try Data(contentsOf: fixtureURL("follow-web-wallet.json")), as: UTF8.self))
        let cases = try XCTUnwrap(fixture["cases"]?.array)
        XCTAssertEqual(cases.count, 7)
        let keys = try keysFromSecret(followPhrase)
        var compared = 0
        for c in cases {
            let name = c["name"]!.string!
            let wallet = try Wallet.withKeys(server: followServer, keys: keys, storage: MemoryStorage())
            let heights = try apply(wallet, c["setup"]!)
            var follow = wallet.follow(everyHeights: c["everyHeights"]!.int!)
            follow.synced(shielded: heights.0, dust: heights.1)
            // The owner of the web wallet's run: its syncs start when the follower asks, and are joined while one runs.
            var sent: [String] = [], sockets = 1, syncs = 0, syncing = false
            var reconnectIn: Int?
            func due() {
                if syncing { return }
                syncs += 1
                syncing = true
                follow.syncStarted()
            }
            for (i, step) in c["steps"]!.array!.enumerated() {
                let what = step["do"]!.string!
                switch what {
                case "open":
                    sent.append(follow.opened())
                case "frame":
                    if follow.received(step["raw"]!.string!) { due() }
                case "close":
                    reconnectIn = follow.closed() ? Int(Follow.reconnectSeconds * 1000) : nil
                case "wait":
                    if let left = reconnectIn {
                        reconnectIn = left - step["ms"]!.int!
                        if reconnectIn! <= 0 {
                            reconnectIn = nil
                            sockets += 1
                            follow.connecting()
                        }
                    }
                case "syncFails":
                    syncing = false
                    follow.syncFailed()
                case "syncPasses":
                    let reached = step["reached"]!
                    try reach(wallet, reached["holdings"]!)
                    for raw in step["frames"]!.array! where follow.received(raw.string!) { due() }
                    syncing = false
                    follow.synced(shielded: reached["heights"]!["shielded"]!.int!, dust: reached["heights"]!["dust"]!.int!)
                case "stop":
                    wallet.stopFollowing()
                case "follow":
                    follow = wallet.follow(everyHeights: step["everyHeights"]!.int!)
                    follow.synced(shielded: heights.0, dust: heights.1)
                    sockets += 1
                default:
                    XCTFail("\(name): a step \(what)")
                }
                let swift = sortedText(try record(wallet, sent: sent, sockets: sockets, syncs: syncs, syncing: syncing))
                let web = sortedText(step["after"]!)
                XCTAssertEqual(swift, web, "\(name), step \(i + 1) (\(what))")
                compared += 1
            }
        }
        XCTAssertEqual(compared, 53)
    }

    // MARK: - what the Swift port adds

    private func wallet(height: Int = 100) throws -> (Wallet, Follow) {
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
        let follow = wallet.follow(everyHeights: 1000)
        follow.synced(shielded: height, dust: height)
        return (wallet, follow)
    }

    private func frame(_ height: Int, shielded: [String: String] = ["commitments": "", "nullifiers": ""],
                       dust: [String: String] = ["first-coins": "", "first-coins-changes": "", "spends": ""]) -> String {
        func entries(_ e: [String: String]) -> String { "{" + e.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\"\($0.value)\"" }.joined(separator: ",") + "}" }
        return #"{"type":"height","height":"\#(height + 1)","messages":["#
            + #"{"topic":"mod-shielded.generations","value":{"height":\#(height),"entries":\#(entries(shielded))}},"#
            + #"{"topic":"mod-dust.generations","value":{"height":\#(height),"entries":\#(entries(dust))}}]}"#
    }

    func testFramesWaitDuringTheWalletsOtherOperationsAndAreTakenAfter() throws {
        let (wallet, follow) = try wallet()
        follow.holdFrames()
        XCTAssertFalse(follow.received(frame(101, shielded: ["commitments": String(repeating: "11", count: 36), "nullifiers": ""])))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.waitingForTheSync, .waitingForTheSync])
        XCTAssertEqual(wallet.shielded.commitments.count, 0, "nothing is appended while the wallet's operation runs")
        follow.releaseFrames()
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.applied, .applied])
        XCTAssertEqual(wallet.shielded.commitments.count, 36)
        XCTAssertEqual(follow.status.shieldedHeight, 101)
    }

    func testAFrameOutsideTheTopicsSchemaIsUnreadableAndNothingOfItApplies() throws {
        let (wallet, follow) = try wallet()
        // Not whole entries of file/commitments (35 bytes), upper-case hex, a spend chunk that does not decode.
        for raw in [frame(101, shielded: ["commitments": String(repeating: "11", count: 35), "nullifiers": ""]),
                    frame(101, shielded: ["commitments": "", "nullifiers": "AABBCCDDEEFF00"]),
                    frame(101, dust: ["first-coins": "", "first-coins-changes": "", "spends": "0011"]),
                    #"{"type":"height","messages":{"topic":"mod-shielded.generations"}}"#] {
            XCTAssertFalse(follow.received(raw))
            XCTAssertEqual(follow.socketView.log.last?.type, "unreadable", raw)
        }
        XCTAssertEqual(follow.status.gaps, 4)
        XCTAssertEqual(follow.status.frames, 0, "an unreadable frame is not a height received")
        XCTAssertEqual(follow.status.shieldedHeight, 100)
        XCTAssertEqual(wallet.shielded.commitments.count + wallet.shielded.nullifiers.count + wallet.dust!.spends.count, 0)
    }

    func testAFrameIsAppendedToTheFilesInPlace() throws {
        let (wallet, follow) = try wallet()
        let w = wallet.shielded
        w.commitments = [UInt8](repeating: 7, count: 36 * 1000)
        w.state.scanned = 1000
        w.commitments.reserveCapacity(36 * 2000)
        let d = wallet.dust!
        d.spends = SpendColumns(first: 4093)
        d.spends.prefixes.reserveCapacity(100)
        let before = w.commitments.withUnsafeBufferPointer { $0.baseAddress }
        let prefixesBefore = d.spends.prefixes.withUnsafeBufferPointer { $0.baseAddress }
        let chunk = try XCTUnwrap(try vectorJSON("dust-spends/chunks.json")["chunks"]?.array?.first { $0["first"]?.int == 4093 })
        XCTAssertFalse(follow.received(frame(101, shielded: ["commitments": String(repeating: "22", count: 72), "nullifiers": ""],
                                             dust: ["first-coins": "", "first-coins-changes": "", "spends": chunk["bytes"]!.string!])))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.applied, .applied])
        XCTAssertEqual(w.commitmentsHeld, 1002)
        XCTAssertEqual(d.spendsHeld, 4093 + chunk["count"]!.int!)
        XCTAssertEqual(w.commitments.withUnsafeBufferPointer { $0.baseAddress }, before, "the commitments file is appended to where it is held")
        XCTAssertEqual(d.spends.prefixes.withUnsafeBufferPointer { $0.baseAddress }, prefixesBefore, "the spend entries too")
    }

    func testStopKeepsTheSocketsRecordAsStoppedAndAFollowOpensANewOne() throws {
        let (wallet, follow) = try wallet()
        XCTAssertFalse(follow.received(frame(101)))
        XCTAssertNotNil(try wallet.view().following)
        wallet.stopFollowing()
        let view = try wallet.view()
        XCTAssertNil(view.following)
        XCTAssertEqual(view.socket?.state, .stopped)
        XCTAssertEqual(view.socket?.frames, 1)
        XCTAssertEqual(view.json["socket"]?["state"]?.string, "stopped")
        XCTAssertEqual(view.json["following"], .null)
        let again = wallet.follow(everyHeights: 0)
        XCTAssertEqual(try wallet.view().socket?.frames, 0)
        XCTAssertEqual(try wallet.view().socket?.state, .connecting)
        XCTAssertEqual(again.socketView.url, "ws://127.0.0.1:10540")
        try wallet.forget()
        XCTAssertNil(wallet.following, "Forget synced data stops following")
    }

    // MARK: - the socket's loop

    /// A socket the test opens and feeds: its events are the test's, what the follower sends is kept.
    final class StandInSocket: TopicSocket {
        let events: AsyncStream<TopicSocketEvent>
        let feed: AsyncStream<TopicSocketEvent>.Continuation
        var sent: [String] = []
        init() {
            var made: AsyncStream<TopicSocketEvent>.Continuation?
            events = AsyncStream { made = $0 }
            feed = made!
        }
        func send(_ text: String) { sent.append(text) }
        func close() {
            feed.yield(.closed)
            feed.finish()
        }
    }

    /// The owner of a follower in the test: an actor, as the app's model.
    actor Owner {
        let follow: Follow
        var sockets: [StandInSocket] = []
        var addresses: [String] = []
        var dues = 0
        var changes = 0
        init(_ follow: Follow) { self.follow = follow }
        func run(reconnectSeconds: Double) async {
            await follow.run(open: { url in
                self.addresses.append(url.absoluteString)
                let socket = StandInSocket()
                self.sockets.append(socket)
                return socket
            }, reconnectSeconds: reconnectSeconds, syncDue: { self.dues += 1 }, changed: { self.changes += 1 })
        }
        func socket(_ i: Int) -> StandInSocket? { i < sockets.count ? sockets[i] : nil }
        func sent(_ i: Int) -> [String] { sockets[i].sent }
        func view() -> SocketView { follow.socketView }
        func stop() { follow.stop() }
    }

    private func until(_ what: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("waited for: \(what)")
    }

    func testTheLoopSubscribesFollowsReconnectsAndStops() async throws {
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
        let follow = wallet.follow(everyHeights: 2)
        follow.synced(shielded: 100, dust: 100)
        let owner = Owner(follow)
        XCTAssertEqual(Follow.reconnectSeconds, 3)
        let loop = Task { await owner.run(reconnectSeconds: 0.3) }
        try await until("a socket opened") { await owner.socket(0) != nil }
        let addresses = await owner.addresses
        XCTAssertEqual(addresses, ["ws://127.0.0.1:10540"])
        let opened = await owner.socket(0)
        let first = try XCTUnwrap(opened)
        first.feed.yield(.opened)
        try await until("the subscription sent") { await owner.sent(0).count == 1 }
        let subscription = await owner.sent(0)
        XCTAssertEqual(subscription, [#"{"type":"subscribe","topics":["mod-shielded.generations","mod-dust.generations"]}"#])
        first.feed.yield(.message(#"{"type":"subscribed","topics":["mod-shielded.generations","mod-dust.generations"],"height":"100"}"#))
        try await until("the subscription taken") { await owner.view().state == .connected }
        var dues = await owner.dues
        XCTAssertEqual(dues, 1, "a sync when the subscription is taken")
        first.feed.yield(.message(frame(101)))
        first.feed.yield(.message(frame(102)))
        try await until("two heights") { await owner.view().frames == 2 }
        dues = await owner.dues
        XCTAssertEqual(dues, 2, "a sync every 2 heights")
        let held = await owner.view().shieldedHeight
        XCTAssertEqual(held, 102)
        // The server closes it: another opens after the delay, and the heights held stay.
        let closedAt = Date()
        first.feed.yield(.closed)
        first.feed.finish()
        try await until("connecting again") { await owner.view().state == .connecting }
        try await until("a second socket") { await owner.socket(1) != nil }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(closedAt), 0.29)
        let reopened = await owner.socket(1)
        let second = try XCTUnwrap(reopened)
        second.feed.yield(.opened)
        try await until("subscribed again") { await owner.sent(1).count == 1 }
        // Stop: the socket closes, the loop ends, no other opens.
        await owner.stop()
        await loop.value
        let state = await owner.view().state
        XCTAssertEqual(state, .stopped)
        try await Task.sleep(nanoseconds: 400_000_000)
        let third = await owner.socket(2)
        XCTAssertNil(third)
    }
}
