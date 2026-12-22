// The tests of the following of new heights (`Follow.swift`), with no server: frames held during the wallet's other
// operations, the frames read strictly, the files appended in place, the record kept after Stop, and the socket's loop
// with a stand-in socket (the subscription, the frames, a sync due only with the setting on, the reconnect after its
// delay, Stop).
//
// The wallet is the BIP-39 test phrase of 32 zero bytes of entropy (public), its storage in memory; what its files hold
// is set by each case.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// The BIP-39 test phrase of 32 zero bytes of entropy: public.
let followPhrase = Array(repeating: "abandon", count: 23).joined(separator: " ") + " art"
let followServer = "http://127.0.0.1:10540"

final class FollowTests: XCTestCase {
    // MARK: - what the Swift port adds

    private func wallet(height: Int = 100) throws -> (Wallet, Follow) {
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
        let follow = wallet.follow()
        wallet.filesAt = (height, height)
        return (wallet, follow)
    }

    private func frame(_ height: Int, shielded: [String: String] = ["commitments": "", "nullifiers": ""],
                       dust: [String: String] = ["first-coins": "", "first-coins-changes": "", "spends": ""]) -> String {
        func entries(_ e: [String: String]) -> String { "{" + e.sorted { $0.key < $1.key }.map { "\"\($0.key)\":\"\($0.value)\"" }.joined(separator: ",") + "}" }
        return #"{"type":"height","height":"\#(height + 1)","messages":["#
            + #"{"topic":"shielded.generations","value":{"height":\#(height),"entries":\#(entries(shielded))}},"#
            + #"{"topic":"dust.generations","value":{"height":\#(height),"entries":\#(entries(dust))}}]}"#
    }

    func testFramesWaitDuringTheWalletsOtherOperationsAndAreTakenAfter() throws {
        let (wallet, follow) = try wallet()
        follow.holdFrames()
        XCTAssertFalse(follow.received(frame(101, shielded: ["commitments": String(repeating: "11", count: 36), "nullifiers": ""])))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.waitingForTheWallet, .waitingForTheWallet])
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
                    #"{"type":"height","messages":{"topic":"shielded.generations"}}"#] {
            XCTAssertFalse(follow.received(raw))
            XCTAssertEqual(follow.socketView.log.last?.type, "unreadable", raw)
        }
        XCTAssertEqual(follow.status.gaps, 4)
        XCTAssertEqual(follow.status.frames, 0, "an unreadable frame is not a height received")
        XCTAssertNil(follow.status.shieldedHeight, "an unreadable frame leaves the files out of step")
        XCTAssertFalse(follow.inStep)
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
        let again = wallet.follow()
        XCTAssertEqual(try wallet.view().socket?.frames, 0)
        XCTAssertEqual(try wallet.view().socket?.state, .connecting)
        XCTAssertEqual(again.socketView.url, "ws://127.0.0.1:10540")
        try wallet.forget()
        XCTAssertNil(wallet.following, "Forget synced data stops following")
    }

    /// A frame that is a gap leaves the height seen as it was: its height may be one no server reached. An applied frame's
    /// height counts (spec 00105, B1).
    func testAGapFrameLeavesTheHeightSeenUnset() throws {
        let (wallet, follow) = try wallet()
        XCTAssertFalse(follow.received(frame(105)))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.gap, .gap])
        XCTAssertNil(wallet.heightSeen)
        let (other, next) = try self.wallet()
        XCTAssertFalse(next.received(frame(101)))
        XCTAssertEqual(next.socketView.log.last?.messages.map(\.outcome), [.applied, .applied])
        XCTAssertEqual(other.heightSeen, 101)
    }

    /// A frame marks a held coin spent; the save writes the nullifier file and the state's write fails, as when the
    /// process ends between the two. At the next launch the coin is spent: the entries past the count the stored state
    /// was compared with are compared at load (spec 00105, B8).
    func testASpendWhoseStateWasNotWrittenIsFoundAtTheNextLaunch() throws {
        let storage = FailingStorage()
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: storage)
        let follow = wallet.follow()
        wallet.filesAt = (100, 100)
        let w = wallet.shielded
        w.state.genesis = String(repeating: "a1", count: 32)
        w.state.filesHeight = 100
        let zeros = String(repeating: "00", count: 32)
        w.state.coins = [WalletCoin(position: 0, commitment: zeros, nonce: zeros, type: zeros, value: "1",
                                    nullifier: String(repeating: "ab", count: 7) + String(repeating: "00", count: 25), foundAt: 90, spentEntries: [],
                                    spend: nil, cleanReads: [], pathHeight: nil, sentIn: nil)]
        try wallet.saveFiles()
        XCTAssertFalse(follow.received(frame(101, shielded: ["commitments": "", "nullifiers": String(repeating: "ab", count: 7)])))
        XCTAssertEqual(w.state.coins[0].spentEntries, [0], "spent in memory")
        storage.failingSuffix = "/wallet.plist"
        XCTAssertThrowsError(try wallet.saveFiles())
        storage.failingSuffix = nil
        XCTAssertEqual(try storage.read("\(wallet.storagePrefix)/shielded/nullifiers")?.count, 7, "the nullifier file written")
        let reopened = try Wallet.open(server: followServer, secret: followPhrase, storage: storage)
        XCTAssertEqual(reopened.shielded.nullifiersHeld, 1)
        XCTAssertEqual(reopened.shielded.state.coins.first?.spentEntries, [0], "spent at the next launch")
    }

    /// An unreadable frame during a sync asks for a catch-up; the sync then writes the heights it left: the catch-up
    /// outlasts that write, and the files are out of step after `synced` (spec 00105, C2).
    func testACatchUpAskedForDuringASyncOutlastsItsWrite() throws {
        let (wallet, follow) = try wallet()
        follow.syncStarted()
        XCTAssertFalse(follow.received(#"{"type":"height","messages":{"topic":"shielded.generations"}}"#))
        XCTAssertEqual(follow.socketView.log.last?.type, "unreadable")
        wallet.filesAt = (100, 100)
        follow.synced()
        XCTAssertFalse(follow.inStep)
        XCTAssertNil(follow.status.shieldedHeight)
    }

    /// A frame that waits during a sync, then an unreadable one: after the sync the waiting frame is applied first, at
    /// the heights the sync wrote, and the catch-up comes after it (spec 00105, C2).
    func testAFrameHeldBeforeAnUnreadableOneIsAppliedBeforeTheCatchUp() throws {
        let (wallet, follow) = try wallet()
        follow.syncStarted()
        wallet.filesAt = (100, 100)
        XCTAssertFalse(follow.received(frame(101)))
        XCTAssertFalse(follow.received(#"{"type":"height","messages":{"topic":"shielded.generations"}}"#))
        follow.synced()
        XCTAssertEqual(follow.socketView.log.first { $0.height == 101 }?.messages.map(\.outcome), [.applied, .applied])
        XCTAssertEqual(wallet.heightSeen, 101)
        XCTAssertFalse(follow.inStep)
        XCTAssertNil(follow.status.shieldedHeight)
    }

    /// Frames wait during a sync; Stop; the sync ends: none of them is applied after Stop, and the heights stay where the
    /// sync left them (spec 00105, C3).
    func testFramesHeldWhenFollowingStopsAreNotAppliedAfter() throws {
        let (wallet, follow) = try wallet()
        follow.syncStarted()
        XCTAssertFalse(follow.received(frame(101)))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.waitingForTheWallet, .waitingForTheWallet])
        follow.stop()
        follow.synced()
        XCTAssertEqual(wallet.filesAt.shielded, 100)
        XCTAssertEqual(wallet.filesAt.dust, 100)
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.waitingForTheWallet, .waitingForTheWallet])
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
        var works = 0
        var changes = 0
        init(_ follow: Follow) { self.follow = follow }
        func run(reconnectSeconds: Double) async {
            await follow.run(open: { url in
                self.addresses.append(url.absoluteString)
                let socket = StandInSocket()
                self.sockets.append(socket)
                return socket
            }, reconnectSeconds: reconnectSeconds, due: { self.works += 1 }, changed: { self.changes += 1 })
        }
        func socket(_ i: Int) -> StandInSocket? { i < sockets.count ? sockets[i] : nil }
        func sent(_ i: Int) -> [String] { sockets[i].sent }
        func view() -> SocketView { follow.socketView }
        func stop() { follow.stop() }
        func syncStarted() { follow.syncStarted() }
        /// The end of a sync that left the files at `height`: its write of the heights, then `synced`.
        func synced(at height: Int) {
            follow.wallet.filesAt = (height, height)
            follow.synced()
        }
        func inStep() -> Bool { follow.inStep }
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
        let follow = wallet.follow()
        wallet.filesAt = (100, 100)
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
        XCTAssertEqual(subscription, [#"{"type":"subscribe","topics":["shielded.generations","dust.generations"]}"#])
        first.feed.yield(.message(#"{"type":"subscribed","topics":["shielded.generations","dust.generations"],"height":"100"}"#))
        try await until("the subscription taken") { await owner.view().state == .connected }
        first.feed.yield(.message(frame(101)))
        first.feed.yield(.message(frame(102)))
        try await until("two heights") { await owner.view().frames == 2 }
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
        let works = await owner.works
        XCTAssertEqual(works, 0, "in step and nothing found: no update; the socket's first subscription is no missed height")
        // Stop: the socket closes, the loop ends, no other opens.
        await owner.stop()
        await loop.value
        let state = await owner.view().state
        XCTAssertEqual(state, .stopped)
        try await Task.sleep(nanoseconds: 400_000_000)
        let third = await owner.socket(2)
        XCTAssertNil(third)
    }

    /// The connection ends and a new one is acknowledged while a sync runs: the catch-up the acknowledgement asks for
    /// outlasts the sync's write of the heights it left, and the files are out of step after `synced` (spec 00105, C2).
    func testACatchUpAfterAReconnectDuringASyncOutlastsItsWrite() async throws {
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
        let follow = wallet.follow()
        wallet.filesAt = (100, 100)
        let owner = Owner(follow)
        let loop = Task { await owner.run(reconnectSeconds: 0.05) }
        let subscribed = #"{"type":"subscribed","topics":["shielded.generations","dust.generations"],"height":"100"}"#
        try await until("a socket opened") { await owner.socket(0) != nil }
        let opened = await owner.socket(0)
        let first = try XCTUnwrap(opened)
        first.feed.yield(.opened)
        first.feed.yield(.message(subscribed))
        try await until("connected") { await owner.view().state == .connected }
        await owner.syncStarted()
        first.feed.yield(.closed)
        first.feed.finish()
        try await until("a second socket") { await owner.socket(1) != nil }
        let reopened = await owner.socket(1)
        let second = try XCTUnwrap(reopened)
        second.feed.yield(.opened)
        second.feed.yield(.message(subscribed))
        try await until("connected again") { await owner.view().state == .connected }
        await owner.synced(at: 100)
        let inStep = await owner.inStep()
        XCTAssertFalse(inStep, "the reconnect's catch-up stands")
        await owner.stop()
        await loop.value
    }
}
