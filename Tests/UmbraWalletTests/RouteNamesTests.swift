// The names the wallet sends, compared with written-out text and not through the wallet's own constants: every route
// of the two sync modules under its area (`/shielded/…`, `/dust/…`), the ledger parameters (`/chain/parameters`), and
// the topics (`shielded.generations`, `dust.generations`), as UmbraDB serves them from `07fe2633` on. The modules keep
// their names (`mod-shielded`, `mod-dust`) as their identity: in a file's `etag` and in what the wallet reports. State
// saved before the areas (`Fixtures/state-before-route-names.json`, written by the wallet at `70365fb`: the BIP-39 test
// phrase's wallet, public, synced to height 5 of the stand-in of `TopicTests`) is taken up as it is. Needs no server.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

final class RouteNamesTests: XCTestCase {
    private let genesis = String(repeating: "5e", count: 32)

    /// One request of every route a module's client has, each answered `404`: what was sent, as `METHOD path?query`.
    private func sent(_ module: SyncModule, file: String, table: String) async -> (wire: [String], metered: [String]) {
        let transport = StandInTransport { _, _ in HTTPResponse(status: 404, headers: [:], body: Data()) }
        let meter = Meter()
        let client = ModuleClient(base: "http://stand-in", module: module, transport: transport, meter: meter)
        _ = try? await client.latestManifest()
        _ = try? await client.manifestAt(7, genesis: genesis)
        _ = try? await client.manifestAt(7)
        _ = try? await client.serverHeight(file)
        _ = try? await client.fileRange(file, start: 0, end: 36, etag: "ab")
        _ = try? await client.fileRange(file, start: 0, end: 36, etag: "ab", height: 7)
        _ = try? await client.fileTail(file, from: 36)
        _ = try? await client.fileTail(file, from: 36, height: 7)
        _ = try? await client.masks(height: 7, name: table, table: 0, block: 1, genesis: genesis)
        _ = try? await client.query(height: 7, name: table, genesis: genesis, body: Data([1]), counts: nil)
        _ = try? await client.query(height: 7, name: table, genesis: genesis, body: Data([1]), counts: "1,0")
        _ = try? await client.parameters()
        let wire = transport.sent.map { "\($0.method) \($0.url.path)\($0.url.query.map { "?\($0)" } ?? "")" }
        return (wire, meter.requests.map { "\($0.method) \($0.path)" })
    }

    func testEveryRouteOfTheShieldedModuleIsSentUnderItsArea() async throws {
        let (wire, metered) = await sent(.shielded, file: "commitments", table: "paths")
        let g = "5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e"
        XCTAssertEqual(wire, [
            "GET /shielded/manifest",
            "GET /shielded/7/manifest?genesis=\(g)",
            "GET /shielded/7/manifest",
            "GET /shielded/file/commitments",
            "GET /shielded/file/commitments",
            "GET /shielded/7/file/commitments",
            "GET /shielded/file/commitments",
            "GET /shielded/7/file/commitments",
            "GET /shielded/7/masks/paths/0/1?genesis=\(g)",
            "POST /shielded/7/query/paths?genesis=\(g)",
            "POST /shielded/7/query/paths?genesis=\(g)&counts=1,0",
            "GET /chain/parameters",
        ])
        // What the meter keeps, and so what a report and Details show: the same paths, the genesis written `…`.
        XCTAssertEqual(metered, [
            "GET shielded/manifest",
            "GET shielded/7/manifest?genesis=…",
            "GET shielded/7/manifest",
            "GET shielded/file/commitments",
            "GET shielded/file/commitments",
            "GET shielded/7/file/commitments",
            "GET shielded/file/commitments",
            "GET shielded/7/file/commitments",
            "GET shielded/7/masks/paths/0/1?genesis=…",
            "POST shielded/7/query/paths?genesis=…",
            "POST shielded/7/query/paths?genesis=…&counts=1,0",
            "GET chain/parameters",
        ])
    }

    func testEveryRouteOfTheDustModuleIsSentUnderItsArea() async throws {
        let (wire, _) = await sent(.dust, file: "spends", table: "generation-paths")
        let g = "5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e"
        XCTAssertEqual(wire, [
            "GET /dust/manifest",
            "GET /dust/7/manifest?genesis=\(g)",
            "GET /dust/7/manifest",
            "GET /dust/file/spends",
            "GET /dust/file/spends",
            "GET /dust/7/file/spends",
            "GET /dust/file/spends",
            "GET /dust/7/file/spends",
            "GET /dust/7/masks/generation-paths/0/1?genesis=\(g)",
            "POST /dust/7/query/generation-paths?genesis=\(g)",
            "POST /dust/7/query/generation-paths?genesis=\(g)&counts=1,0",
            "GET /chain/parameters",
        ])
    }

    /// No path names a module or a version, and no topic names a module.
    func testNoPathOrTopicNamesAModule() async throws {
        for module in SyncModule.allCases {
            let (wire, metered) = await sent(module, file: "date-map", table: "paths")
            for line in wire + metered {
                XCTAssertFalse(line.contains("mod-") || line.contains("/v1") || line.contains("core-"), line)
            }
        }
        XCTAssertEqual(ModuleRoutes.parameters, "chain/parameters")
        XCTAssertEqual(SyncModule.allCases.map { GenerationsMessage.topic($0) }, ["shielded.generations", "dust.generations"])
    }

    /// The modules keep their names: the identity a manifest is parsed as, a file's `etag` hashes and the wallet shows.
    func testTheModulesKeepTheirNames() throws {
        XCTAssertEqual(SyncModule.allCases.map(\.rawValue), ["mod-shielded", "mod-dust"])
        XCTAssertEqual(SyncModule.allCases.map(\.area), ["shielded", "dust"])
        XCTAssertEqual(SyncModule(rawValue: "mod-shielded"), .shielded)
        XCTAssertNil(SyncModule(rawValue: "shielded"), "an area is not a module's name")
        // A file's etag is over the module's name, not its area (UmbraDB's vector of the hashed bytes).
        let v = try vectorJSON("file-etag/etags.json")
        let rows = try XCTUnwrap(v["rows"]?.array)
        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            let module = try XCTUnwrap(row["module"]?.string), name = try XCTUnwrap(row["name"]?.string)
            XCTAssertTrue(["mod-shielded", "mod-dust"].contains(module), module)
            let context = FileEtagContext(genesis: try XCTUnwrap(row["genesis"]?.string), era: try XCTUnwrap(row["era"]?.int), module: module, name: name)
            XCTAssertEqual(try fileEtag(context, bytes: try hexBytes(row["bytes"])), row["etag"]?.string, "\(module) \(name)")
            let area = module == "mod-dust" ? "dust" : "shielded"
            let underArea = FileEtagContext(genesis: context.genesis, era: context.era, module: area, name: name)
            XCTAssertNotEqual(try fileEtag(underArea, bytes: try hexBytes(row["bytes"])), row["etag"]?.string, "\(module) \(name): not over the area")
        }
    }

    // MARK: - the topics

    private func oldFrame(_ height: Int, commitments: String) -> String {
        #"{"type":"height","height":"\#(height + 1)","messages":["#
            + #"{"topic":"mod-shielded.generations","value":{"height":\#(height),"entries":{"commitments":"\#(commitments)","nullifiers":""}}},"#
            + #"{"topic":"mod-dust.generations","value":{"height":\#(height),"entries":{"first-coins":"","first-coins-changes":"","spends":""}}}]}"#
    }

    private func frame(_ height: Int, commitments: String) -> String {
        #"{"type":"height","height":"\#(height + 1)","messages":["#
            + #"{"topic":"shielded.generations","value":{"height":\#(height),"entries":{"commitments":"\#(commitments)","nullifiers":""}}},"#
            + #"{"topic":"dust.generations","value":{"height":\#(height),"entries":{"first-coins":"","first-coins-changes":"","spends":""}}}]}"#
    }

    /// The subscription names the topics by area, and a message is taken by that name alone: one under a module's name
    /// (what a server before the areas sent) is of no topic of this wallet and appends nothing.
    func testTheSubscriptionAndTheMessagesAreNamedByArea() throws {
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
        let follow = wallet.follow()
        wallet.filesAt = (100, 100)
        XCTAssertEqual(follow.opened(), [#"{"type":"subscribe","topics":["shielded.generations","dust.generations"]}"#])
        XCTAssertEqual(follow.socketView.topics, ["shielded.generations", "dust.generations"])
        let entry = String(repeating: "11", count: 36)
        follow.received(oldFrame(101, commitments: entry))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.topic), ["mod-shielded.generations", "mod-dust.generations"])
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.notATopicOfThisWallet, .notATopicOfThisWallet])
        XCTAssertEqual(wallet.shielded.commitments.count, 0)
        XCTAssertEqual(wallet.filesAt.shielded, 100)
        follow.received(frame(101, commitments: entry))
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.topic), ["shielded.generations", "dust.generations"])
        XCTAssertEqual(follow.socketView.log.last?.messages.map(\.outcome), [.applied, .applied])
        XCTAssertEqual(wallet.shielded.commitments.count, 36)
        XCTAssertEqual(wallet.filesAt.shielded, 101)
        XCTAssertEqual(wallet.filesAt.dust, 101)
    }

    /// A wallet with no Dust half subscribes to the shielded topic alone.
    func testAWalletWithNoDustSubscribesToTheShieldedTopicAlone() throws {
        var options = WalletOptions()
        options.dust = false
        let wallet = try Wallet.withKeys(server: followServer, keys: try keysFromSecret(followPhrase), options: options, storage: MemoryStorage())
        XCTAssertEqual(wallet.follow().opened(), [#"{"type":"subscribe","topics":["shielded.generations"]}"#])
    }

    // MARK: - state saved before the areas

    /// The store the wallet at `70365fb` left after an update to height 5 of the stand-in (its requests then under
    /// `/mod-shielded/…`): its keys and values as they were written.
    private func savedBefore() throws -> MemoryStorage {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/state-before-route-names.json")
        let json = try JSON.value(String(decoding: try Data(contentsOf: url), as: UTF8.self))
        XCTAssertEqual(json["revision"]?.string, "70365fb")
        let storage = MemoryStorage()
        for (key, value) in try XCTUnwrap(json["values"]?.members) { try storage.write(key, Data(try hexBytes(value))) }
        return storage
    }

    /// State and files saved before the change are read under the same keys, and the next update goes on from them:
    /// each file's tail from the byte held, as of the server's height, under the area's routes; the whole copy's `etag`,
    /// which hashes the module's name, equals the server's; no manifest, nothing read again, no restart.
    func testStateSavedBeforeTheAreasIsTakenUpAndUpdated() async throws {
        let storage = try savedBefore()
        let keysBefore = try storage.keys(prefix: "")
        XCTAssertEqual(keysBefore.count, 4)
        let module = try StandInShielded(height: 7)
        var options = WalletOptions()
        options.dust = false
        options.sync.expectedGenesis = StandInShielded.genesis
        options.sync.heightAheadSeconds = 0.02
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: try keysFromSecret(followPhrase), options: options, storage: storage,
                                         transport: module.transport, scanner: CoreScanner(threads: 2))
        // As saved: the files of height 5, the manifest and the coin with its spend.
        XCTAssertTrue(keysBefore.allSatisfy { $0.hasPrefix("\(wallet.storagePrefix)/") }, "the keys are the ones this wallet reads: \(keysBefore)")
        XCTAssertEqual(wallet.shielded.state.filesHeight, 5)
        XCTAssertEqual(wallet.shielded.state.genesis, StandInShielded.genesis)
        XCTAssertEqual(wallet.shielded.state.manifest?.module, .shielded)
        XCTAssertEqual(wallet.shielded.state.manifest?.height, 2)
        XCTAssertEqual(wallet.shielded.commitments, module.file("commitments", at: 5))
        XCTAssertEqual(wallet.shielded.nullifiers, module.file("nullifiers", at: 5))
        XCTAssertEqual(wallet.shielded.state.scanned, 11)
        XCTAssertEqual(wallet.shielded.state.coins.map(\.spentEntries), [[7]])
        XCTAssertEqual(module.count, 0, "opening asks nothing")

        let outcome = await wallet.update(readFiles: true)
        XCTAssertEqual(module.lines().sorted(), ["shielded/7/file/commitments bytes=396- 206", "shielded/7/file/nullifiers bytes=70- 206",
                                                 "shielded/file/commitments bytes=\(1 << 50)- 416"])
        XCTAssertFalse(outcome.privateRead)
        let report = try XCTUnwrap(wallet.lastUpdate)
        XCTAssertNil(report.error)
        XCTAssertEqual(report.kind, "update")
        XCTAssertTrue(report.phases.first { $0.phase == "shielded · files" }?.note?.contains("etag checked: commitments, nullifiers") == true,
                      "\(report.phases.map { "\($0.phase): \($0.note ?? "")" })")
        XCTAssertEqual(wallet.shielded.state.filesHeight, 7)
        XCTAssertEqual(wallet.shielded.commitments, module.file("commitments", at: 7))
        XCTAssertEqual(wallet.shielded.nullifiers, module.file("nullifiers", at: 7))
        XCTAssertEqual(wallet.shielded.state.coins.map(\.spentEntries), [[7]])
        XCTAssertEqual(try storage.keys(prefix: ""), keysBefore, "the same keys, written again")
        XCTAssertEqual(try storage.read("\(wallet.storagePrefix)/shielded/commitments").map { [UInt8]($0) }, module.file("commitments", at: 7))
        XCTAssertEqual(try storage.read("\(wallet.storagePrefix)/shielded/nullifiers").map { [UInt8]($0) }, module.file("nullifiers", at: 7))

        // Opened again from what the update saved: the same state with no request, and the tables shown under the
        // module's name.
        let asked = module.count
        let again = try Wallet.withKeys(server: "http://stand-in", keys: try keysFromSecret(followPhrase), options: options, storage: storage,
                                        transport: module.transport, scanner: CoreScanner(threads: 2))
        XCTAssertEqual(again.shielded.state.filesHeight, 7)
        XCTAssertEqual(again.shielded.commitments, module.file("commitments", at: 7))
        XCTAssertEqual(again.shielded.nullifiers, module.file("nullifiers", at: 7))
        XCTAssertEqual(again.shielded.state.coins.map(\.spentEntries), [[7]])
        let tables = try again.view().tables
        XCTAssertFalse(tables.isEmpty)
        XCTAssertEqual(Set(tables.map(\.module)), ["mod-shielded"])
        XCTAssertEqual(module.count, asked, "opening asks nothing")
    }
}
