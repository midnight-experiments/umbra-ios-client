// The following against a real UmbraDB server, through the system's WebSocket (`URLSessionTopicSocket`): skipped unless
// `UMBRA_FOLLOW_SERVER` names the server (for example `http://127.0.0.1:10540`). The wallet of the BIP-39 test phrase
// (public) syncs, follows until three heights were applied to its files, stops, and syncs again: that sync reads the
// files from the counts held and checks a file held whole against the manifest's etag, so it passes only when every
// message applied appended the server's own bytes in order. Nothing is sent but the subscription and the syncs' reads.

import Foundation
import UmbraClient
@testable import UmbraWallet
import XCTest

final class FollowLiveTests: XCTestCase {
    /// The owner of the live follower: runs its syncs when it asks, tells it of each.
    actor LiveOwner {
        let wallet: Wallet
        let follow: Follow
        var syncs: [SyncReport] = []
        var syncing = false
        init(_ wallet: Wallet, _ follow: Follow) {
            self.wallet = wallet
            self.follow = follow
        }
        func run() async {
            await follow.run(syncDue: { if !self.syncing { Task { await self.sync() } } }, changed: {})
        }
        func sync() async {
            if syncing { return }
            syncing = true
            follow.syncStarted()
            let report = await wallet.sync()
            syncing = false
            if report.error == nil { follow.synced() } else { follow.syncFailed() }
            syncs.append(report)
        }
        func view() -> SocketView { follow.socketView }
        func stop() { follow.stop() }
    }

    func testFollowsTheServersHeightsAndASyncAfterThemPasses() async throws {
        guard let server = ProcessInfo.processInfo.environment["UMBRA_FOLLOW_SERVER"] else {
            throw XCTSkip("UMBRA_FOLLOW_SERVER is not set: no server to follow")
        }
        let wallet = try Wallet.open(server: server, secret: followPhrase, storage: MemoryStorage())
        let first = await wallet.sync()
        XCTAssertNil(first.error)
        let follow = wallet.follow(everyHeights: 1000)
        let owner = LiveOwner(wallet, follow)
        let loop = Task { await owner.run() }
        let started = Date()
        var applied = 0
        while Date().timeIntervalSince(started) < 120 {
            try await Task.sleep(nanoseconds: 500_000_000)
            let view = await owner.view()
            applied = view.log.flatMap(\.messages).filter { $0.topic == "mod-shielded.generations" && $0.outcome == .applied }.count
            if applied >= 3 { break }
        }
        await owner.stop()
        await loop.value
        let view = await owner.view()
        let syncs = await owner.syncs
        print("FOLLOW-LIVE frames \(view.frames), gaps \(view.gaps), applied \(applied), syncs \(syncs.count), received \(view.bytes) characters, "
              + "heights \(view.shieldedHeight.map(String.init) ?? "-")/\(view.dustHeight.map(String.init) ?? "-"), "
              + "outcomes \(view.log.flatMap(\.messages).map(\.outcome.rawValue))")
        XCTAssertGreaterThanOrEqual(applied, 3, "three heights applied within two minutes")
        XCTAssertEqual(view.log.first?.type, "subscribed")
        XCTAssertTrue(syncs.allSatisfy { $0.error == nil }, "the subscription's sync passed")
        // The files as the messages left them: the next sync reads from their counts and checks them against the etag.
        let after = await wallet.sync()
        XCTAssertNil(after.error, "a sync after the applied heights: \(after.error ?? "")")
        print("FOLLOW-LIVE the sync after: \(after.kind), \(after.totals.requests) requests, \(after.totals.bytesDown) bytes down, \(Int(after.totals.ms)) ms; "
              + "shielded \(after.shielded.map { "\($0.newEntries) new entries" } ?? "-")")
    }
}
