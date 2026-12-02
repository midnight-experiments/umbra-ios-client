// The files read between syncs, with no mask and no call: the tail reads (`Wallet.watch`), against a stand-in
// `mod-shielded` whose files grow with the fixture chain's heights (the commitments file of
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
}
