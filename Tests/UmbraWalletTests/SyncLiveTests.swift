// Syncs against a real UmbraDB server, skipped unless `UMBRA_SYNC_SERVER` names it (for example `http://127.0.0.1:10540`).
// Ordinary wallet requests only.
//
// - A test wallet's first and second syncs, its words taken from the environment (`PSS_MNEMONIC_A` or `PSS_MNEMONIC_B`,
//   put there by `with-mnemonic.sh`; never printed): both pass, every request is counted to its own half's phase while
//   the halves run at the same time, each sync asks the server's height first and reads every file, the manifest and
//   the calls as of that one height, no request goes to the latest manifest, the second sync reads the files by their
//   tails, and the reading is printed (`SYNC-LIVE`: the coins, the balances, the Dust; per sync and per module the
//   requests, bytes and time).
// - A sync whose Dust half fails (the public BIP-39 test phrase; every `mod-dust` request fails in the transport): the
//   shielded half's result stands, the Dust half is as before, the report names the Dust failure.

import Foundation
import UmbraClient
@testable import UmbraWallet
import XCTest

final class SyncLiveTests: XCTestCase {
    private var server: String {
        get throws {
            guard let server = ProcessInfo.processInfo.environment["UMBRA_SYNC_SERVER"] else { throw XCTSkip("UMBRA_SYNC_SERVER names the server") }
            return server
        }
    }

    /// Per module: requests, calls, bytes up and down, and the time of its phases (added up).
    static func costs(_ report: SyncReport) -> String {
        ["shielded", "dust"].map { module -> String in
            let phases = report.phases.filter { $0.phase.hasPrefix(module + " · ") }
            let requests = phases.reduce(0) { $0 + $1.requests }
            let calls = phases.reduce(0) { $0 + $1.calls }
            let up = phases.reduce(0) { $0 + $1.bytesUp }
            let down = phases.reduce(0) { $0 + $1.bytesDown }
            let ms = phases.reduce(0.0) { $0 + $1.ms }
            return "\(module) \(requests) requests (\(calls) calls), \(up) B up, \(down) B down, \(Int(ms)) ms"
        }.joined(separator: "; ")
    }

    func testATestWalletsFirstAndSecondSync() async throws {
        let server = try server
        let env = ProcessInfo.processInfo.environment
        guard let name = ["PSS_MNEMONIC_A", "PSS_MNEMONIC_B"].first(where: { env[$0] != nil }), let secret = env[name] else {
            throw XCTSkip("PSS_MNEMONIC_A or PSS_MNEMONIC_B holds a test wallet's words")
        }
        let who = name == "PSS_MNEMONIC_A" ? "A" : "B"
        var options = WalletOptions()
        options.sync.expectedGenesis = preprodGenesis
        let wallet = try Wallet.open(server: server, secret: secret, options: options, storage: MemoryStorage())
        for round in ["first", "second"] {
            let report = try await wallet.sync()
            XCTAssertNil(report.error, "\(round) sync of wallet \(who)")
            XCTAssertEqual(report.kind, round == "first" ? "first" : "incremental")
            // Each request is counted to its own half's phase, though the halves ran at the same time.
            for request in report.requests {
                if request.phase.hasPrefix("shielded · ") { XCTAssertTrue(request.path.hasPrefix("mod-shielded/"), "\(request.phase): \(request.path)") }
                if request.phase.hasPrefix("dust · ") { XCTAssertTrue(request.path.hasPrefix("mod-dust/"), "\(request.phase): \(request.path)") }
            }
            // One height for every file, the manifests and the calls: the target the server's height gave.
            XCTAssertEqual(report.requests.first?.phase, "height")
            XCTAssertEqual(report.requests.first?.path, "mod-shielded/file/commitments")
            let target = try XCTUnwrap(report.shielded?.height)
            XCTAssertEqual(report.dust?.height, target)
            Self.assertOneHeight(report, target)
            if round == "second" {
                let files = report.requests.filter { $0.phase == "shielded · files" }
                XCTAssertEqual(files.map(\.path).sorted(), ["mod-shielded/\(target)/file/commitments", "mod-shielded/\(target)/file/nullifiers",
                                                            "mod-shielded/\(target)/file/paths"])
            }
            print("SYNC-LIVE wallet \(who) \(round) sync: \(Int(report.wallMs ?? 0)) ms, \(report.totals.requests) requests (\(report.totals.calls) calls), "
                  + "\(report.totals.bytesUp) B up, \(report.totals.bytesDown) B down; \(Self.costs(report))")
            for request in report.requests {
                print("SYNC-LIVE request \(round) \(request.phase) | \(request.method) \(request.path) \(request.status) \(request.bytesDown) B")
            }
        }
        let view = try wallet.view()
        let balances = view.balances.map { "\($0.type.prefix(8))… \($0.value)" }.joined(separator: ", ")
        print("SYNC-LIVE wallet \(who) at \(view.shieldedHeight ?? 0): \(view.coins.count) coins (\(view.coins.filter(\.spent).count) spent), \(view.pending) pending; "
              + "\(balances); Dust \(view.dust?.chains.count ?? 0) chains, \(view.dust?.balance ?? "-") specks at \(view.dust?.at ?? "-")")
    }

    /// Every request of a report but the server's height names `height`, and none is the latest manifest.
    static func assertOneHeight(_ report: SyncReport, _ height: Int, file: StaticString = #filePath, line: UInt = #line) {
        for request in report.requests where request.phase != "height" && request.phase != "parameters" {
            XCTAssertTrue(request.path.hasPrefix("mod-shielded/\(height)/") || request.path.hasPrefix("mod-dust/\(height)/"),
                          "\(request.phase): \(request.path) is not of height \(height)", file: file, line: line)
        }
        XCTAssertFalse(report.requests.contains { $0.path == "mod-shielded/manifest" || $0.path == "mod-dust/manifest" }, "the latest manifest read",
                       file: file, line: line)
    }

    /// A transport that fails every request to `mod-dust`, and passes the others to URLSession.
    final class DustGone: HTTPTransport, @unchecked Sendable {
        let inner = URLSessionTransport()
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            if request.url.path.hasPrefix("/mod-dust/") { throw URLError(.cannotConnectToHost) }
            return try await inner.send(request)
        }
    }

    func testAFailureOfOneHalfKeepsTheOthersResult() async throws {
        let server = try server
        let storage = MemoryStorage()
        let wallet = try Wallet.open(server: server, secret: followPhrase, storage: storage, transport: DustGone())
        let report = try await wallet.sync()
        XCTAssertNotNil(report.shielded, "the shielded half's result stands")
        XCTAssertNil(report.dust)
        XCTAssertTrue(report.error?.hasPrefix("Dust sync: NetworkError") == true, report.error ?? "")
        XCTAssertNotNil(wallet.shielded.state.manifest)
        XCTAssertNil(wallet.dust?.state.manifest, "the Dust half is as before")
        XCTAssertTrue(try storage.keys(prefix: wallet.storagePrefix + "/dust/").isEmpty, "nothing of the Dust half stored")
        // Opened again from storage: the shielded half as synced, the Dust half empty.
        let again = try Wallet.open(server: server, secret: followPhrase, storage: storage)
        XCTAssertEqual(again.shielded.state.manifest?.height, wallet.shielded.state.manifest?.height)
        XCTAssertEqual(again.shielded.commitments.count, wallet.shielded.commitments.count)
        XCTAssertNil(again.dust?.state.manifest)
        // The next sync, with the Dust routes back, brings the Dust half and goes on from the shielded half held.
        let next = try await again.sync()
        XCTAssertNil(next.error)
        XCTAssertNotNil(next.dust)
        Self.assertOneHeight(next, try XCTUnwrap(next.shielded?.height))
        print("SYNC-LIVE one half failing: \(report.error ?? "")")
    }
}
