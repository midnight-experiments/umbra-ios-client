// A public file's `etag` (`Files/FileEtag.swift`) against UmbraDB's vectors: every row of `file-etag/etags.json` (the
// bytes hashed and the etag, the rows that differ from another in one field), and the test chains' vectors that carry
// an `etag`: the fixture chain's `commitments`, the spend file at each height, the first-coins map and its change log,
// and `generation-paths` with the manifest that names it. The running hash gives what a hash of the whole gives.

import Foundation
import UmbraClient
import XCTest

final class FileEtagVectorTests: XCTestCase {
    private func hex(_ value: JSONValue?) throws -> [UInt8] { try Bytes.fromHex(try XCTUnwrap(value?.string)) }

    func testEveryRowOfTheEtagVectors() throws {
        let v = try Vectors.json("file-etag/etags.json")
        XCTAssertEqual(v["domain"]?.string, fileEtagDomain)
        let rows = try XCTUnwrap(v["rows"]?.array)
        XCTAssertEqual(rows.count, 18)
        var etags: [String: String] = [:]
        var names = Set<String>()
        for row in rows {
            let label = row["label"]!.string!
            let context = FileEtagContext(genesis: row["genesis"]!.string!, era: row["era"]!.int!, module: row["module"]!.string!, name: row["name"]!.string!)
            let bytes = try hex(row["bytes"])
            XCTAssertEqual(Bytes.sha256Hex(bytes), row["contentHash"]?.string, label)
            XCTAssertEqual(try fileEtagInput(context, contentHash: Bytes.sha256(bytes)), try hex(row["hashed"]), label)
            XCTAssertEqual(try fileEtag(context, bytes: bytes), row["etag"]?.string, label)
            XCTAssertEqual(try fileEtag(context, contentHash: try hex(row["contentHash"])), row["etag"]?.string, label)
            // The running hash, fed in two parts, gives the same.
            var running = ContentHash(of: bytes.prefix(bytes.count / 2))
            running.append(bytes.dropFirst(bytes.count / 2))
            XCTAssertEqual(running.count, bytes.count, label)
            XCTAssertEqual(try fileEtag(context, hash: running), row["etag"]?.string, label)
            etags[label] = row["etag"]!.string!
            if row["differsFrom"] == nil { names.insert("\(context.module) \(context.name)") }
        }
        // Every file name of both modules.
        XCTAssertEqual(names, ["mod-shielded commitments", "mod-shielded nullifiers", "mod-shielded paths", "mod-shielded date-map",
                               "mod-dust spends", "mod-dust spends-chunks", "mod-dust paths", "mod-dust generation-paths", "mod-dust first-coins",
                               "mod-dust first-coins-changes", "mod-dust date-map"])
        // A row that differs from another in one field has another etag.
        for row in rows {
            guard let from = row["differsFrom"]?.string else { continue }
            XCTAssertNotNil(row["differsIn"]?.string)
            XCTAssertNotEqual(etags[row["label"]!.string!], try XCTUnwrap(etags[from]), row["label"]!.string!)
        }
        XCTAssertEqual(Set(etags.values).count, etags.count, "no two rows share an etag")
    }

    func testTheFixtureChainsCommitmentsAtEachHeight() throws {
        let v = try Vectors.json("commitments-file/fixture-chain.json")
        let genesis = try XCTUnwrap(v["genesis"]?.string)
        var running = ContentHash()
        var before: [UInt8] = []
        for h in try XCTUnwrap(v["heights"]?.array) {
            let file = try hex(h["file"])
            XCTAssertEqual(try fileEtag(genesis: genesis, era: 0, module: "mod-shielded", name: "commitments", bytes: file), h["etag"]?.string,
                           "height \(h["height"]!.int!)")
            // The file only grows: the running hash takes the new bytes alone.
            XCTAssertEqual(Array(file.prefix(before.count)), before)
            running.append(file.dropFirst(before.count))
            XCTAssertEqual(try fileEtag(genesis: genesis, era: 0, module: "mod-shielded", name: "commitments", hash: running), h["etag"]?.string)
            before = file
        }
    }

    func testTheSpendFileAtEachHeight() throws {
        let v = try Vectors.json("dust-spends/file.json")
        let context = FileEtagContext(genesis: try XCTUnwrap(v["genesis"]?.string), era: try XCTUnwrap(v["eraFirstHeight"]?.int), module: "mod-dust", name: "spends")
        let heights = try XCTUnwrap(v["heights"]?.array)
        XCTAssertFalse(heights.isEmpty)
        for h in heights {
            XCTAssertEqual(try fileEtag(context, contentHash: try hex(h["contentHash"])), h["etag"]?.string, "height \(h["height"]!.int!)")
        }
    }

    func testTheFirstCoinsMapAndItsChangeLogAtEachHeight() throws {
        let v = try Vectors.json("first-coins/fixture-world.json")
        let genesis = try XCTUnwrap(v["genesis"]?.string)
        let era = try XCTUnwrap(v["era"]?.int)
        for h in try XCTUnwrap(v["heights"]?.array) {
            let height = h["height"]!.int!
            XCTAssertEqual(try fileEtag(genesis: genesis, era: era, module: "mod-dust", name: "first-coins", bytes: try hex(h["map"])), h["mapEtag"]?.string,
                           "the map at \(height)")
            XCTAssertEqual(try fileEtag(genesis: genesis, era: era, module: "mod-dust", name: "first-coins-changes", bytes: try hex(h["changes"])),
                           h["changesEtag"]?.string, "the change log at \(height)")
        }
    }

    func testTheGenerationPathsFileAndItsManifest() throws {
        let v = try Vectors.json("dust-generation-path/groups.json")
        for h in try XCTUnwrap(v["heights"]?.array) {
            let manifest = try parseManifest(.dust, try XCTUnwrap(h["manifest"]?.string))
            let era = try XCTUnwrap(manifest.eraFirstHeight)
            let etag = try fileEtag(genesis: manifest.genesis, era: era, module: "mod-dust", name: "generation-paths", bytes: try hex(h["fileGenerationPaths"]))
            XCTAssertEqual(etag, h["etag"]?.string, "height \(h["height"]!.int!)")
            XCTAssertEqual(etag, manifest.names["generation-paths"]?.etag)
        }
    }

    func testOneByteGenesisOrEraChangedGivesAnotherEtag() throws {
        let bytes = Array(0..<200).map { UInt8($0) }
        let context = FileEtagContext(genesis: String(repeating: "ab", count: 32), era: 7, module: "mod-dust", name: "spends")
        let etag = try fileEtag(context, bytes: bytes)
        var changed = bytes
        changed[199] ^= 1
        XCTAssertNotEqual(try fileEtag(context, bytes: changed), etag)
        XCTAssertNotEqual(try fileEtag(FileEtagContext(genesis: String(repeating: "ac", count: 32), era: 7, module: "mod-dust", name: "spends"), bytes: bytes), etag)
        XCTAssertNotEqual(try fileEtag(FileEtagContext(genesis: context.genesis, era: 8, module: "mod-dust", name: "spends"), bytes: bytes), etag)
    }

    func testWhatTheServerRefusesIsRefused() {
        let genesis = String(repeating: "00", count: 32)
        let hash = [UInt8](repeating: 0, count: 32)
        for context in [
            FileEtagContext(genesis: String(repeating: "AB", count: 32), era: 0, module: "mod-dust", name: "spends"),
            FileEtagContext(genesis: String(repeating: "00", count: 31), era: 0, module: "mod-dust", name: "spends"),
            FileEtagContext(genesis: genesis, era: -1, module: "mod-dust", name: "spends"),
            FileEtagContext(genesis: genesis, era: maxSafeInteger + 1, module: "mod-dust", name: "spends"),
            FileEtagContext(genesis: genesis, era: 0, module: "Mod-dust", name: "spends"),
            FileEtagContext(genesis: genesis, era: 0, module: "mod-dust", name: "-spends"),
            FileEtagContext(genesis: genesis, era: 0, module: "mod-dust", name: ""),
            FileEtagContext(genesis: genesis, era: 0, module: "mod-dust", name: String(repeating: "a", count: 65)),
        ] {
            XCTAssertThrowsError(try fileEtag(context, contentHash: hash), "\(context)")
        }
        XCTAssertNoThrow(try fileEtag(FileEtagContext(genesis: genesis, era: 0, module: "mod-dust", name: String(repeating: "a", count: 64)), contentHash: hash))
        XCTAssertThrowsError(try fileEtag(FileEtagContext(genesis: genesis, era: 0, module: "mod-dust", name: "spends"), contentHash: Array(hash.prefix(31))))
    }
}
