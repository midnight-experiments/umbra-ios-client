// A sync's order (`Sync/Shielded.swift`, `bringToManifest`): after the files' tails and the scan, the sync's manifest,
// and the files brought to its counts by closed ranges with no If-Match. A manifest ahead of the files reads what it
// names more; one equal to them reads nothing; one behind them reads nothing and drops nothing (its counts limit the
// calls and paths). Against a stand-in file route, with Mainnet's example manifest given other counts. Needs no server.

import Foundation
import UmbraClient
@testable import UmbraWallet
import XCTest

final class SyncOrderTests: XCTestCase {
    typealias TailServer = ModuleClientTests.TailServer

    /// The example manifest of `mod-shielded` with `commitments` and `nullifiers` entries given.
    private func manifest(commitments: Int, nullifiers: Int) throws -> Manifest {
        let base = try parseManifest(.shielded, String(decoding: try vectorData("manifest/shielded-mainnet.json"), as: UTF8.self))
        var names = base.names
        names["commitments"]!.entries = commitments
        names["nullifiers"]!.entries = nullifiers
        return Manifest(module: base.module, format: base.format, genesis: base.genesis, height: base.height, blockHash: base.blockHash,
                        blockTime: base.blockTime, oldestHeight: base.oldestHeight, globalTtl: base.globalTtl, eraFirstHeight: base.eraFirstHeight,
                        parameters: base.parameters, profile: base.profile, names: names)
    }

    private func bytes(_ n: Int, _ seed: UInt8) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: $0 &* 7) &+ seed } }

    /// The three files of a server whose tree holds `commitments` outputs and whose nullifier file `nullifiers` entries.
    private func routes(commitments: Int, nullifiers: Int) -> (files: [String: [UInt8]], transport: StandInTransport) {
        let files = ["commitments": bytes(commitments * commitmentEntryBytes, 1), "nullifiers": bytes(nullifiers * nullifierEntryBytes, 2),
                     "paths": bytes(commitments / groupSize * nodeBytes, 3)]
        let servers = files.mapValues { TailServer(file: $0, limit: 1 << 20) }
        return (files, StandInTransport { request, _ in servers[request.url.lastPathComponent]!.answer(request) })
    }

    private func wallet(_ files: [String: [UInt8]], commitments: Int, nullifiers: Int) throws -> ShieldedWallet {
        let storage = MemoryStorage()
        let w = ShieldedWallet(storage: storage, prefix: "wallet/w/s/shielded", stateFile: try WalletStateFile(storage: storage, key: "wallet/w/s/wallet.plist"))
        w.commitments = Array(files["commitments"]!.prefix(commitments * commitmentEntryBytes))
        w.nullifiers = Array(files["nullifiers"]!.prefix(nullifiers * nullifierEntryBytes))
        w.roots = Array(files["paths"]!.prefix(commitments / groupSize * nodeBytes))
        return w
    }

    func testAManifestAheadOfTheFilesReadsWhatItNamesMore() async throws {
        let (files, transport) = routes(commitments: 900, nullifiers: 400)
        let w = try wallet(files, commitments: 500, nullifiers: 300)
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter())
        let brought = try await bringToManifest(client, w, try manifest(commitments: 800, nullifiers: 350))
        XCTAssertEqual(brought.commitments, 300)
        XCTAssertEqual(w.commitments, Array(files["commitments"]!.prefix(800 * 36)))
        XCTAssertEqual(w.nullifiers, Array(files["nullifiers"]!.prefix(350 * 7)))
        XCTAssertEqual(w.rootsHeld, 3, "the full groups of 800 outputs")
        XCTAssertEqual(transport.sent.map { "\($0.url.lastPathComponent) \($0.headers["Range"]!)" },
                       ["commitments bytes=18000-28799", "nullifiers bytes=2100-2449", "paths bytes=32-95"])
        XCTAssertTrue(transport.sent.allSatisfy { $0.headers["If-Match"] == nil }, "closed ranges of append-only files: no If-Match")
        XCTAssertFalse(brought.note.contains("behind"))
    }

    func testAManifestEqualToTheFilesReadsNothing() async throws {
        let (files, transport) = routes(commitments: 900, nullifiers: 400)
        let w = try wallet(files, commitments: 800, nullifiers: 350)
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter())
        let brought = try await bringToManifest(client, w, try manifest(commitments: 800, nullifiers: 350))
        XCTAssertEqual(brought.commitments, 0)
        XCTAssertEqual(transport.sent.count, 0)
        XCTAssertFalse(brought.note.contains("behind"))
    }

    func testAManifestBehindTheFilesReadsAndDropsNothing() async throws {
        let (files, transport) = routes(commitments: 900, nullifiers: 400)
        let w = try wallet(files, commitments: 900, nullifiers: 400)
        let client = ModuleClient(base: "http://stand-in", module: .shielded, transport: transport, meter: Meter())
        let brought = try await bringToManifest(client, w, try manifest(commitments: 600, nullifiers: 380))
        XCTAssertEqual(brought.commitments, 0)
        XCTAssertEqual(transport.sent.count, 0)
        XCTAssertEqual(w.commitmentsHeld, 900, "nothing held is dropped")
        XCTAssertEqual(w.nullifiersHeld, 400)
        XCTAssertEqual(w.rootsHeld, 3)
        XCTAssertTrue(brought.note.contains("the manifest is behind the files"), brought.note)
    }
}
