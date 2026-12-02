// The Dust commitment path vectors (`vectors/dust-commitment-path/`): a Dust chain's commitment groups at two heights
// with the paths they give, and the one call of a wallet's sync that reads every coin its walk reached. Asserted here as
// far as the vectors' own data allows without the ledger's tree hash, which the Rust library gives in phase 3: the
// manifests, each read's place, record, slot and direction bits, the siblings that need no hash (the neighbouring leaf,
// the neighbouring group's root, every empty subtree's zero), the roots against the manifest's and the ledger's, and the
// walk's call, reads and chains. What needs the hash (each group's root from its record, the other siblings, the path's
// root, the refreshed path not leading to the later root) and the Dust functions (each candidate's derived commitment)
// is listed in the plan under task 2.4, for phases 3 and 4.

import UmbraClient
import XCTest

final class DustCommitmentPathVectorTests: XCTestCase {
    private func groups() throws -> JSONValue { try Vectors.json("dust-commitment-path/groups.json") }
    private func check() throws -> JSONValue { try Vectors.json("dust-commitment-path/check.json") }

    func testTwoHeightsTheOpenPositionReadAgainAfterItsGroupClosed() throws {
        let v = try groups()
        XCTAssertEqual(v["profile"]?.string, Profile.ipirSp1.name)
        XCTAssertEqual(v["eraFirstHeight"]?.int, 3)
        let heights = try XCTUnwrap(v["heights"]?.array)
        XCTAssertEqual(heights.count, 2)
        let (first, later) = (heights[0], heights[1])
        XCTAssertEqual(first["reads"]!.array!.map { $0["open"]!.bool! }, [false, true])
        XCTAssertEqual(later["reads"]!.array!.map { $0["open"]!.bool! }, [false, true])
        XCTAssertEqual(later["reads"]![0]!["position"]!.int, first["reads"]![1]!["position"]!.int)
        XCTAssertTrue(try first["reads"]!.array!.contains { try Bytes.fromHex($0["commitment"]!.string!)[nodeBytes - 1] != 0 })
        // Refreshed: the root moved, and the lower siblings changed as the group filled.
        let before = first["reads"]![1]!
        let after = later["reads"]![0]!
        XCTAssertNotEqual(after["root"]?.string, before["root"]?.string)
        XCTAssertNotEqual(Array(after["siblings"]!.array!.prefix(8)), Array(before["siblings"]!.array!.prefix(8)))
    }

    func testEachHeightTheManifestTheClosedRootsAndEachRead() throws {
        let v = try groups()
        for h in try XCTUnwrap(v["heights"]?.array) {
            let height = h["height"]!.int!
            let text = h["manifest"]!.string!
            let manifest = try parseManifest(.dust, text)
            XCTAssertEqual([manifest.height, manifest.eraFirstHeight], [height, v["eraFirstHeight"]!.int])
            XCTAssertEqual(try writeManifest(manifest), text, "the canonical text at \(height)")
            let entry = try XCTUnwrap(manifest.names["paths"])
            XCTAssertEqual(entry.root, h["ledgerRoot"]?.string)
            let size = try manifest.treeSize("paths")
            XCTAssertEqual(size, entry.leaves)
            let closedRoots = try Bytes.fromHex(h["filePaths"]!.string!)
            XCTAssertEqual(closedRoots.count, size / groupSize * nodeBytes)
            XCTAssertEqual(closedRoots.count, try manifest.fileLength("paths"))
            let openRoot = try Bytes.fromHex(entry.openRoot!)
            let roots = GroupRoots(size: size, closedRoots: closedRoots, openRoot: openRoot)
            for read in try XCTUnwrap(h["reads"]?.array) {
                let position = read["position"]!.int!
                let at = "position \(position) at \(height)"
                let place = try manifest.pathOf("paths", position: position)
                assertSameJSON(j(["group": j(place.group), "slot": j(place.offset), "open": j(place.open), "table": j(place.place.table),
                                  "row": j(place.place.row)]),
                               j(["group": read["group"]!, "slot": read["slot"]!, "open": read["open"]!, "table": read["table"]!, "row": read["row"]!]), at)
                XCTAssertEqual([place.place.firstBlock, place.place.firstBlock + 1], ints(read["blocks"]), at)
                XCTAssertEqual(place.place.firstColumn, read["firstColumn"]!.int, at)
                let record = try Bytes.fromHex(read["record"]!.string!)
                let cells = try recordCells(record)
                XCTAssertEqual(try bytesOfCells(cells), record)
                XCTAssertEqual(try Profile.ipirSp1.recordOfRow(recordBytes: 8192, layout: Layout(rows: entry.rows!, tables: entry.tables!), key: place.group,
                                                               rowCells: cells), record, at)
                // The slot holds the whole commitment, byte 31 included.
                let slot = place.offset
                XCTAssertEqual(Bytes.hex(record[(slot * nodeBytes)..<((slot + 1) * nodeBytes)]), read["commitment"]?.string, at)
                let filled = Swift.min(groupSize, size - place.group * groupSize)
                XCTAssertTrue(record[(filled * nodeBytes)...].allSatisfy { $0 == 0 }, at)
                XCTAssertEqual(read["goesLeft"]!.array!.map { $0.bool! }, try directions(position), at)
                XCTAssertEqual(read["root"]?.string, h["ledgerRoot"]?.string, at)
                XCTAssertEqual(read["root"]?.string, entry.root, at)

                // The siblings that need no hash.
                let siblings = try read["siblings"]!.array!.map { try Bytes.fromHex($0.string!) }
                XCTAssertEqual(siblings.count, treeDepth)
                XCTAssertTrue(siblings.allSatisfy { $0.count == nodeBytes })
                let neighbour = slot ^ 1
                let leaf = neighbour < filled ? try degrade(Array(record[(neighbour * nodeBytes)..<((neighbour + 1) * nodeBytes)])) : zeroNode()
                XCTAssertEqual(siblings[0], leaf, "\(at): the neighbouring leaf")
                // The library's siblings, with a stand-in hash, at every level the vector's need none.
                let standIn = StandInTreeHash()
                let lower = try lowerSiblings(standIn, record: record, slot: slot, filled: filled)
                XCTAssertEqual(lower.siblings[0], siblings[0], "\(at): the library's neighbouring leaf")
                let upper = try upperSiblings(standIn, roots: roots, group: place.group)
                var hashFree = 0
                for u in 0..<upperDepth {
                    let subtree = (place.group >> u) ^ 1
                    let firstGroup = subtree << u
                    if firstGroup * groupSize >= size {
                        XCTAssertEqual(siblings[groupDepth + u], zeroNode(), "\(at): the empty subtree at level \(groupDepth + u)")
                    } else if u == 0 {
                        let groupRoot = firstGroup < size / groupSize ? Array(closedRoots[(firstGroup * nodeBytes)..<((firstGroup + 1) * nodeBytes)]) : openRoot
                        XCTAssertEqual(siblings[groupDepth], groupRoot, "\(at): the neighbouring group's root")
                    } else {
                        continue
                    }
                    XCTAssertEqual(upper[u], siblings[groupDepth + u], "\(at): the library's sibling at level \(groupDepth + u)")
                    hashFree += 1
                }
                XCTAssertGreaterThanOrEqual(hashFree, upperDepth - 2, "\(at): the upper siblings that need no hash")
            }
        }
    }

    func testTheWalkAtTheHead() throws {
        let walk = try XCTUnwrap(try check()["headWalk"])
        XCTAssertEqual([walk["height"], walk["leaves"], walk["spendsHeight"]].map { $0?.int }, [13, 775, 13])
        let manifest = try parseManifest(.dust, try XCTUnwrap(try groups()["heights"]?[1]?["manifest"]?.string))
        XCTAssertEqual(try manifest.treeSize("paths"), walk["leaves"]?.int)
        let call = [10, 200, 261, 523, 773, 50, 524, 774, 90, 422, 771]
        XCTAssertEqual(walk["calls"]?.array?.map(ints), [call])
        try checkReads(walk, call: call, manifest: manifest)
        let chains = try XCTUnwrap(walk["chains"]?.array)
        XCTAssertEqual(chains.map { $0["name"]!.string! }, ["A", "B", "C", "D"])
        assertSameJSON(.object(chains.map { ($0["name"]!.string!, $0["dropped"]!) }),
                       j(["A": j([200, 773]), "B": j([Int]()), "C": j([422]), "D": j([Int]())]), "the coins dropped")
        let held = Dictionary(uniqueKeysWithValues: walk["reads"]!.array!.map { ($0["position"]!.int!, $0["held"]!.string!) })
        for c in chains {
            let name = c["name"]!.string!
            XCTAssertEqual(c["status"]?.string, "checked", name)
            let position = c["position"]!.int!
            XCTAssertEqual([c["group"]!.int!, c["slot"]!.int!], [position / groupSize, position % groupSize], name)
            // The chain ends at a coin that passed: its slot held the commitment.
            XCTAssertEqual(held[position], c["commitment"]?.string, name)
            // Its first coin and its steps are in the call.
            XCTAssertTrue(([c["first"]!.int!] + ints(c["steps"]) + ints(c["dropped"])).allSatisfy(call.contains), name)
            XCTAssertEqual(ints(c["steps"]).last ?? c["first"]!.int!, position, name)
        }
        // A2 (523) and B2 (774) are the coins groups.json reads at height 13.
        let reads = try XCTUnwrap(try groups()["heights"]?[1]?["reads"]?.array)
        for read in reads { XCTAssertEqual(held[read["position"]!.int!], read["commitment"]?.string) }
    }

    func testTheWalkPastTheLeaves() throws {
        let walk = try XCTUnwrap(try check()["pastLeaves"])
        XCTAssertEqual([walk["height"], walk["leaves"], walk["spendsHeight"]].map { $0?.int }, [8, 422, 13])
        XCTAssertEqual(walk["chains"]!.array!.map { [$0["name"]!.string!, $0["status"]!.string!, String($0["position"]!.int!)] },
                       [["A", "not-checkable", "261"], ["B", "not-checkable", "50"], ["C", "not-checkable", "90"]])
        // One call: the first coins and the coins reached below 422; none at or past it.
        let call = [10, 200, 261, 50, 90]
        XCTAssertEqual(walk["calls"]?.array?.map(ints), [call])
        XCTAssertTrue(call.allSatisfy { $0 < walk["leaves"]!.int! })
        try checkReads(walk, call: call, manifest: nil)
        // The coins both walks read held the same commitment.
        let head = Dictionary(uniqueKeysWithValues: try check()["headWalk"]!["reads"]!.array!.map { ($0["position"]!.int!, $0["held"]!.string!) })
        for read in walk["reads"]!.array! { XCTAssertEqual(head[read["position"]!.int!], read["held"]?.string) }
        for c in walk["chains"]!.array! {
            XCTAssertEqual(head[c["position"]!.int!], c["commitment"]?.string)
        }
    }

    /// Each read's group and slot, in the call's order; with the manifest, the call is one full call of `paths`.
    private func checkReads(_ walk: JSONValue, call: [Int], manifest: Manifest?) throws {
        let reads = try XCTUnwrap(walk["reads"]?.array)
        XCTAssertEqual(reads.map { $0["position"]!.int! }, call)
        for read in reads {
            let position = read["position"]!.int!
            XCTAssertEqual([read["group"]!.int!, read["slot"]!.int!], [position / groupSize, position % groupSize])
            XCTAssertEqual(try Bytes.fromHex(read["held"]!.string!).count, nodeBytes)
        }
        guard let manifest else { return }
        let rows = try call.map { position -> RowRead in
            let place = try manifest.pathOf("paths", position: position).place
            return RowRead(table: place.table, row: place.row)
        }
        let plans = try manifest.planCalls("paths", reads: rows, call: .full, random: { _ in 0 })
        XCTAssertEqual(plans.count, 1, "every coin the walk reached, read in one padded call")
        XCTAssertEqual(plans[0].layout.requests, Profile.ipirSp1.callRequests)
    }

    func testTheFolderHoldsTheVectorsTestedAndTheirWriter() throws {
        XCTAssertEqual(try Vectors.files("dust-commitment-path"), ["check.json", "groups.json", "write-vectors.ts"])
    }
}
