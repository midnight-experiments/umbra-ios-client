// The vectors' list (`vectors/bundle.json`): every item of the specification's list of vectors has a folder that holds
// files, every file is listed with its length and SHA-256, and every writer is one of the four kinds. Checked against
// the copy vendored here: each listed file of a vendored folder has its length and SHA-256, no other file is there, and
// the folders left out are the server's own two (`scripts/vendor-umbradb-vectors.sh`).

import Foundation
import UmbraClient
import XCTest

final class BundleTests: XCTestCase {
    /// The specification's list of vectors, in its words.
    private let specificationItems = [
        "Manifests with their derived values (the worked examples, the 50-million splits among them)",
        "A date map and the pointers it gives",
        "Spend-file chunks and their entries",
        "A change-log range",
        "Scan inputs and the entries that match",
        "A Dust chain's walk",
        "A group with its roots and the path it gives",
        "IPIR+SP answers for a known table and the rows they decode to",
    ]

    /// The folders `scripts/vendor-umbradb-vectors.sh` leaves out: the server's.
    private let leftOut: Set<String> = ["answer-at-a-height", "table-follow"]

    func testTheEightItemsAreTheSpecificationsAndEachHasAFolderWithFiles() throws {
        let list = try Vectors.json("bundle.json")
        let items = try XCTUnwrap(list["items"]?.array)
        XCTAssertEqual(items.map { $0["words"]!.string! }, specificationItems)
        XCTAssertEqual(items.map { $0["item"]!.int! }, Array(1...8))
        let folders = try XCTUnwrap(list["folders"]?.array)
        for item in items {
            let number = item["item"]!.int!
            let named = item["folders"]!.array!.map { $0.string! }
            XCTAssertFalse(named.isEmpty, "item \(number)")
            for folder in named {
                let set = try XCTUnwrap(folders.first { $0["folder"]?.string == folder }, "item \(number): \(folder)")
                XCTAssertFalse(set["files"]!.array!.isEmpty, "item \(number): \(folder)")
                XCTAssertTrue(ints(set["items"]).contains(number), "item \(number): \(folder)")
            }
        }
    }

    func testEveryFileOfAVendoredFolderHasItsLengthAndSHA256() throws {
        let list = try Vectors.json("bundle.json")
        let folders = try XCTUnwrap(list["folders"]?.array)
        let names = folders.map { $0["folder"]!.string! }
        XCTAssertEqual(names, names.sorted())
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertEqual(names.count, 26)
        XCTAssertEqual(folders.reduce(0) { $0 + $1["files"]!.array!.count }, 110)
        var checked = 0
        for folder in folders {
            let name = folder["folder"]!.string!
            XCTAssertTrue(folder["writers"]!.array!.allSatisfy { ["write-mode", "rust-example", "script", "recorded"].contains($0["kind"]!.string!) }, name)
            XCTAssertFalse(folder["readers"]!.array!.isEmpty, name)
            XCTAssertNotNil(folder["about"]?.string, name)
            let files = folder["files"]!.array!
            let present = FileManager.default.fileExists(atPath: Vectors.url(name).path)
            XCTAssertEqual(present, !leftOut.contains(name), "\(name) is vendored unless it is the server's")
            guard present else { continue }
            XCTAssertEqual(try Vectors.files(name), files.map { $0["path"]!.string! }.sorted(), "\(name): the files listed and no other")
            for file in files {
                let path = "\(name)/\(file["path"]!.string!)"
                let data = try Vectors.data(path)
                XCTAssertEqual(data.count, file["bytes"]!.int, path)
                XCTAssertEqual(Bytes.sha256Hex(data), file["sha256"]!.string, path)
                checked += 1
            }
        }
        XCTAssertEqual(checked, 107)
        // The vendored folder holds the listed folders, the list and its page, and nothing else.
        XCTAssertEqual(Set(try Vectors.files("")), Set(names).subtracting(leftOut).union(["README.md", "bundle.json"]))
    }

    func testThePageNamesTheListsTotalsAndTheVectorsTheirCommit() throws {
        let readme = try Vectors.text("README.md")
        XCTAssertTrue(readme.contains("26 folders, 110 files."))
        let commit = try String(contentsOf: Vectors.root.appendingPathComponent("../../../COMMIT").standardized, encoding: .utf8)
        XCTAssertEqual(commit.trimmingCharacters(in: .whitespacesAndNewlines), "a7bcd41e01bb09620d0d320d8707024945befea7")
    }
}
