// The assertions of `dust-commitment-path/groups.json` that wait for the ledger's tree hash (task 2.4 of the plan),
// with the Rust library's `treeLeaf` and `treeNode` (`RustTreeHash`), for each of the vector's 4 reads: (1) the group's
// root from its record is the group's closed root in `file/paths`, or `openRoot` for the open group; (2) `merklePath`,
// checked against the manifest's root, gives the vector's 32 siblings; (3) the path's root is the vector's and the
// ledger's; (4) `rootFromPath` of the leaf and the siblings gives that root; (5) the refreshed read: the earlier path's
// siblings do not lead to the later root. Needs no server.
import Foundation
import UmbraClient
@testable import UmbraWallet
import XCTest

final class DustCommitmentPathHashTests: XCTestCase {
    func testEachReadsGroupRootPathAndRootWithTheLedgersHash() throws {
        let v = try vectorJSON("dust-commitment-path/groups.json")
        let hash = RustTreeHash()
        var checked = 0
        var paths: [Int: (siblings: [[UInt8]], root: [UInt8], leaf: [UInt8])] = [:]
        for h in try XCTUnwrap(v["heights"]?.array) {
            let height = h["height"]!.int!
            let manifest = try parseManifest(.dust, h["manifest"]!.string!)
            let entry = try XCTUnwrap(manifest.names["paths"])
            let size = try manifest.treeSize("paths")
            let closedRoots = try hexBytes(h["filePaths"])
            let openRoot = try Bytes.fromHex(entry.openRoot!)
            let root = try Bytes.fromHex(entry.root!)
            let roots = GroupRoots(size: size, closedRoots: closedRoots, openRoot: openRoot)
            for read in try XCTUnwrap(h["reads"]?.array) {
                let position = read["position"]!.int!
                let at = "position \(position) at \(height)"
                let group = position / groupSize
                let record = try hexBytes(read["record"])
                let filled = Swift.min(groupSize, size - group * groupSize)
                // (1) The group's root from its record.
                let groupRoot = try groupRootOf(hash, record: record, filled: filled)
                let expected = group < size / groupSize ? Array(closedRoots[(group * nodeBytes)..<((group + 1) * nodeBytes)]) : openRoot
                XCTAssertEqual(groupRoot, expected, "\(at): the group's root")
                // (2) The path, checked against the manifest's root, and its siblings.
                let path = try merklePath(hash, roots: roots, position: position, record: record, options: PathOptions(expectedRoot: root))
                let siblings = try read["siblings"]!.array!.map { try Bytes.fromHex($0.string!) }
                XCTAssertEqual(path.siblings, siblings, "\(at): the 32 siblings")
                XCTAssertEqual(path.goesLeft, read["goesLeft"]!.array!.map { $0.bool! }, at)
                // (3) Its root: the vector's and the ledger's.
                XCTAssertEqual(Bytes.hex(path.root), read["root"]?.string, at)
                XCTAssertEqual(Bytes.hex(path.root), h["ledgerRoot"]?.string, at)
                // (4) From the leaf and the siblings alone.
                XCTAssertEqual(try rootFromPath(hash, leaf: path.leaf, position: position, siblings: siblings), path.root, at)
                XCTAssertEqual(path.leaf, try hash.leaf(Array(record[((position % groupSize) * nodeBytes)..<((position % groupSize + 1) * nodeBytes)])), at)
                if let earlier = paths[position] {
                    // (5) The refreshed read: the earlier siblings do not lead to the later root.
                    XCTAssertNotEqual(earlier.root, path.root, "\(at): the root moved")
                    XCTAssertNotEqual(try rootFromPath(hash, leaf: earlier.leaf, position: position, siblings: earlier.siblings), path.root,
                                      "\(at): the earlier path does not lead to the later root")
                }
                paths[position] = (path.siblings, path.root, path.leaf)
                checked += 1
            }
        }
        XCTAssertEqual(checked, 4)
    }
}
