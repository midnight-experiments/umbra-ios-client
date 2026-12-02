// The `etag`s of UmbraDB's example manifests (`manifest/`): no file lies behind an example manifest, so each `etag` is
// the file etag of a file whose bytes are the label `manifest/etags.json` gives it, with the genesis, the
// `eraFirstHeight` (0 when absent) and the module of the manifest it is in, and the name. Each is computed again here
// with `fileEtag`, as UmbraDB's `test/private-sync/tables/manifest-etags.test.ts` does, and a `changes.json` case's
// recorded `ifMatch` is its new manifest's `etag` of the name.

import Foundation
import UmbraClient
import XCTest

final class ManifestEtagsVectorTests: XCTestCase {
    private struct Example {
        let file: String
        let `case`: String?
        let side: String?
        let module: String
        let text: String
        var key: String { [file, `case`, side].compactMap { $0 }.joined(separator: ", ") }
    }

    /// Every example manifest of the folder: where it is, its module and its text.
    private func examples() throws -> [Example] {
        var found: [Example] = []
        for (file, module) in [("shielded-mainnet.json", "mod-shielded"), ("dust-mainnet.json", "mod-dust"),
                               ("shielded-50-million.json", "mod-shielded"), ("shielded-table-0-ahead.json", "mod-shielded")] {
            found.append(Example(file: file, case: nil, side: nil, module: module, text: try Vectors.text("manifest/\(file)")))
        }
        for c in try XCTUnwrap(try Vectors.json("manifest/changes.json")["cases"]?.array) {
            for side in ["copy", "now"] {
                found.append(Example(file: "changes.json", case: c["name"]!.string!, side: side, module: c["module"]!.string!, text: c[side]!.string!))
            }
        }
        for c in try XCTUnwrap(try Vectors.json("manifest/refusals.json")["cases"]?.array) {
            found.append(Example(file: "refusals.json", case: c["why"]!.string!, side: nil, module: c["module"]!.string!, text: c["manifest"]!.string!))
        }
        return found
    }

    /// A manifest's names that hold an `etag`, with it: from its JSON, whatever else in it a client refuses.
    private func etags(_ text: String) throws -> [String: String] {
        var out: [String: String] = [:]
        for (name, entry) in try XCTUnwrap(try JSON.value(text).members) {
            if let etag = entry["etag"]?.string { out[name] = etag }
        }
        return out
    }

    func testEachIsTheFileEtagOfItsLabelWithItsManifestsGenesisEraAndModule() throws {
        let given = try XCTUnwrap(try Vectors.json("manifest/etags.json")["manifests"]?.array)
        var rows: [String: JSONValue] = [:]
        for row in given {
            let key = [row["file"]?.string, row["case"]?.string, row["side"]?.string].compactMap { $0 }.joined(separator: ", ")
            rows[key] = row
        }
        var checked = 0
        for m in try examples() {
            let row = try XCTUnwrap(rows[m.key], m.key)
            let value = try JSON.value(m.text)
            let genesis = try XCTUnwrap(value["genesis"]?.string, m.key)
            let era = value["eraFirstHeight"]?.int ?? 0
            XCTAssertEqual(row["module"]?.string, m.module, m.key)
            XCTAssertEqual(row["genesis"]?.string, genesis, m.key)
            XCTAssertEqual(row["era"]?.int, era, m.key)
            let named = try etags(m.text)
            let labelled = try XCTUnwrap(row["etags"]?.members, m.key)
            XCTAssertEqual(labelled.map(\.0).sorted(), named.keys.sorted(), m.key)
            for (name, etag) in named {
                let entry = try XCTUnwrap(row["etags"]?[name], "\(m.key): \(name)")
                let label = Array(try XCTUnwrap(entry["label"]?.string).utf8)
                let context = FileEtagContext(genesis: genesis, era: era, module: m.module, name: name)
                XCTAssertEqual(entry["contentHash"]?.string, Bytes.sha256Hex(label), "\(m.key): \(name)")
                XCTAssertEqual(try fileEtag(context, bytes: label), etag, "\(m.key): \(name)")
                XCTAssertEqual(entry["etag"]?.string, etag, "\(m.key): \(name)")
                checked += 1
            }
            rows[m.key] = nil
        }
        XCTAssertEqual(rows.keys.sorted(), [], "entries of etags.json for no manifest")
        XCTAssertEqual(checked, 357)
    }

    func testAChangesCasesIfMatchIsItsNewManifestsEtagOfTheName() throws {
        var checked = 0
        for c in try XCTUnwrap(try Vectors.json("manifest/changes.json")["cases"]?.array) {
            let now = try etags(c["now"]!.string!)
            for n in c["expect"]?["names"]?.array ?? [] {
                guard let ifMatch = n["file"]?["ifMatch"]?.string else { continue }
                XCTAssertEqual(ifMatch, now[n["name"]!.string!], "\(c["name"]!.string!): \(n["name"]!.string!)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 20)
    }

    func testALabelOneByteOtherOrTheGenesisOrEraGivesAnotherEtag() throws {
        let row = try XCTUnwrap(try Vectors.json("manifest/etags.json")["manifests"]?.array?.first { $0["file"]?.string == "dust-mainnet.json" })
        let genesis = row["genesis"]!.string!, era = row["era"]!.int!
        let label = row["etags"]!["spends"]!["label"]!.string!, etag = row["etags"]!["spends"]!["etag"]!.string!
        func other(_ text: String) -> String { String(text.dropLast()) + (text.hasSuffix("0") ? "1" : "0") }
        func value(_ module: String, _ genesis: String, _ era: Int, _ label: String) throws -> String {
            try fileEtag(FileEtagContext(genesis: genesis, era: era, module: module, name: "spends"), bytes: Array(label.utf8))
        }
        XCTAssertEqual(try value("mod-dust", genesis, era, label), etag)
        XCTAssertNotEqual(try value("mod-dust", genesis, era, other(label)), etag)
        XCTAssertNotEqual(try value("mod-dust", other(genesis), era, label), etag)
        XCTAssertNotEqual(try value("mod-dust", genesis, era + 1, label), etag)
        XCTAssertNotEqual(try value("mod-shielded", genesis, era, label), etag)
    }
}
