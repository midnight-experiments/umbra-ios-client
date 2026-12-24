// A call the server has no room for. `503 server-busy` (as many answers in the making as the server takes at a time) is
// sent again, the same bytes at the same height, after `Retry-After` and a random part of it, a bounded number of times;
// `503 height-busy` (an older height whose tables the server has no room to prepare again) moves the update to the latest
// height, as a height gone does. Against a stand-in answer, then in a whole sync against `PathsWorld`. The stand-ins'
// `Retry-After` is a fraction of a second, so that no test waits a server's 2. Needs no server.
// Ported from the web wallet's `test/busy.test.ts`; this port's own: a sync cancelled while it waits ends at once.

import Foundation
import UmbraClient
@testable import UmbraWallet
import XCTest

final class BusyTests: XCTestCase {
    private static let genesis = String(repeating: "9a", count: 32)
    /// The refusal's body as UmbraDB writes it (its vector `calls/server-busy.txt`).
    private static let busy = #"{"code":"server-busy","message":"this server is answering as many calls as it takes at a time: send the same call again later","latest":100,"manifest":"/shielded/100/manifest"}"#

    /// A server that refuses the first `refusals` calls `503 server-busy` with `retryAfter`, then answers.
    private func busyServer(_ refusals: Int, retryAfter: String = "0.02") -> StandInTransport {
        StandInTransport { _, n in
            if n > refusals { return HTTPResponse(status: 200, headers: [:], body: Data([7, 8, 9])) }
            return HTTPResponse(status: 503, headers: ["content-type": "application/json; charset=utf-8", "retry-after": retryAfter, "x-umbra-height": "101"],
                                body: Data(Self.busy.utf8))
        }
    }

    // MARK: - A call refused 503 server-busy

    func testABusyCallIsSentAgainUntilTheServerAnswersIt() async throws {
        let transport = busyServer(3)
        let meter = Meter()
        let lines = LogLines()
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: meter, onWait: { lines.add($0) })
        let body = Data([1, 2, 3, 4])
        let started = monotonicMilliseconds()
        let answer = try await client.query(height: 100, name: "commitments", genesis: Self.genesis, body: body, counts: "1")
        XCTAssertEqual(answer, [7, 8, 9])
        // Never before the 20 ms of `Retry-After`, three times.
        XCTAssertGreaterThanOrEqual(monotonicMilliseconds() - started, 60)
        // The same bytes at the same height.
        XCTAssertEqual(transport.sent.map(\.url.absoluteString),
                       Array(repeating: "http://stand-in/shielded/100/query/commitments?genesis=\(Self.genesis)&counts=1", count: 4))
        XCTAssertTrue(transport.sent.allSatisfy { $0.method == "POST" && $0.body == body })
        // Each refusal counted, with the bytes it took up, and told to the sync's log.
        XCTAssertEqual(meter.requests.map(\.status), [503, 503, 503, 200])
        XCTAssertEqual(meter.requests.map(\.bytesUp), [4, 4, 4, 4])
        XCTAssertEqual(lines.all, Array(repeating: "a call to commitments: 503 server-busy; sent again in 0.0 s", count: 3))
    }

    func testACallNeverAnsweredEndsWithOneClearErrorAndTheUpdateDoesNotStartAgain() async throws {
        let transport = busyServer(.max)
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter())
        var runs = 0
        do {
            _ = try await withRestarts(target: 100, reset: { _ in }, once: {
                runs += 1
                return try await client.query(height: 100, name: "paths", genesis: Self.genesis, body: Data([1]), counts: nil)
            }, log: { _ in })
            XCTFail("a server always busy")
        } catch let error as ServerBusy {
            XCTAssertEqual(describeError(error), "ServerBusy: the server is busy: it refused a call to paths 11 times (503 server-busy); try again later")
        }
        XCTAssertEqual(transport.sent.count, busyRetries + 1)
        XCTAssertEqual(runs, 1)
    }

    func testTheWaitIsRetryAfterAndUpToAsMuchAgainAtRandom() {
        XCTAssertEqual([nil, 2, 5, 3600].map { busyWait($0, random: 0) }, [2, 2, 5, 10])
        XCTAssertEqual([nil, 2, 5, 3600].map { busyWait($0, random: 0.5) }, [3, 3, 7.5, 15])
        let waits = (0..<200).map { _ in busyWait(2) }
        XCTAssertTrue(waits.allSatisfy { $0 >= 2 && $0 < 4 })
        XCTAssertGreaterThan(Set(waits).count, 100)
    }

    func testServerBusyIsNoHeightGoneAndHeightBusyIs() {
        func refusal(_ code: RouteRefusalCode) -> RouteAnswerError {
            .refusal(status: refusalRule(code).status, code: code.rawValue, message: "", latest: 101, manifest: "/shielded/101/manifest", retryAfterSeconds: 2)
        }
        XCTAssertNil(targetGone(refusal(.serverBusy), target: 100))
        XCTAssertEqual(targetGone(refusal(.heightBusy), target: 100)?.latest, 101)
    }

    /// A call cancelled while it waits for a busy server (the app's Logout) ends at once.
    func testACallCancelledWhileItWaitsEndsAtOnce() async throws {
        let transport = busyServer(.max, retryAfter: "10")
        let lines = LogLines()
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter(), onWait: { lines.add($0) })
        let call = Task { try await client.query(height: 100, name: "paths", genesis: Self.genesis, body: Data([1]), counts: nil) }
        while lines.all.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        let started = monotonicMilliseconds()
        call.cancel()
        let result = await call.result
        XCTAssertLessThan(monotonicMilliseconds() - started, 1000)
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        XCTAssertEqual(transport.sent.count, 1)
    }

    // MARK: - A sync at a busy server

    private func world() throws -> PathsWorld {
        try PathsWorld(PathsWorld.Shape(height: 100, coins: [PathsWorld.Coin(position: 5, value: 1)], shieldedSize: 10,
                                        chains: [PathsWorld.Chain(index: 0, position: 0, nightValue: 1_000_000_000_000)], dustSize: 4, firstCoins: 2))
    }

    func testASyncPassesAtTheHeightItBeganAtWhenACallIsRefusedServerBusyTwice() async throws {
        let server = try world()
        var refusals = 2
        server.busy = { area, name, _ in
            guard area == "shielded", name == "paths", refusals > 0 else { return nil }
            refusals -= 1
            return .serverBusy
        }
        let wallet = try server.wallet()
        let report = try await wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertEqual(server.calls("shielded", "paths").map(\.height), [100, 100, 100])
        XCTAssertEqual(server.calls("shielded", "paths").map(\.status), [503, 503, 200])
        // No other call was sent again.
        XCTAssertEqual(server.calls("shielded", "commitments").count, 1)
        XCTAssertEqual(wallet.shielded.state.coins.map(\.pathHeight), [100])
        XCTAssertEqual(report.log.filter { $0.contains("a call to paths: 503 server-busy; sent again in ") }.count, 2)
    }

    func testASyncEndsWithTheBusyServerNamedAndKeepsTheOtherModulesResult() async throws {
        let server = try world()
        server.busy = { area, name, _ in area == "shielded" && name == "paths" ? .serverBusy : nil }
        let wallet = try server.wallet()
        let report = try await wallet.sync()
        XCTAssertEqual(report.error, "shielded sync: ServerBusy: the server is busy: it refused a call to paths 11 times (503 server-busy); try again later")
        XCTAssertEqual(server.calls("shielded", "paths").map(\.height), Array(repeating: 100, count: 11))
        XCTAssertTrue(server.calls("shielded", "paths").allSatisfy { $0.status == 503 })
        XCTAssertNil(wallet.shielded.state.manifest)
        XCTAssertEqual(wallet.dust?.state.manifest?.height, 100)
        // The server has room again: the next sync passes.
        server.busy = nil
        let again = try await wallet.sync()
        XCTAssertNil(again.error)
        XCTAssertEqual(wallet.shielded.state.coins.map(\.pathHeight), [100])
    }

    func testASyncMovesToTheLatestHeightWhenACallIsRefusedHeightBusy() async throws {
        let server = try world()
        // Height 101 is ready; the server shows 100 until the first call to `paths`.
        _ = try server.spendNight(0, at: server.time - 60)
        server.height = 100
        server.busy = { [unowned server] area, name, height in
            guard area == "shielded", name == "paths", height == 100 else { return nil }
            server.height = 101
            return .heightBusy
        }
        let wallet = try server.wallet()
        let report = try await wallet.sync()
        XCTAssertNil(report.error)
        XCTAssertEqual(server.calls("shielded", "paths").map(\.height), [100, 101])
        XCTAssertEqual(server.calls("shielded", "paths").map(\.status), [503, 200])
        XCTAssertEqual(wallet.shielded.state.coins.map(\.pathHeight), [101])
    }
}
