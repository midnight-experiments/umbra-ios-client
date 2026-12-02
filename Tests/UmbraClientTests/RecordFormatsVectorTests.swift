// The record formats (task 2.3) against the vectors that hold them, beyond the plan's list: the commitments file's
// entries and the read records (`commitments-file/entries.json`, `read-record/`), the Dust spend file's chunks, the
// ranges a returning wallet reads, the file and its index, and a wallet's walk (`dust-spends/`), and the first coins'
// map entries, records, change log and rows (`first-coins/`). Asserted as far as the formats go: what the ledger
// computes from them (a coin's nonce, commitment and generation leaf, a Dust nullifier, which candidate the commitment
// check keeps) is asserted with the Rust library in `Tests/UmbraWalletTests/DustTests.swift`.

import UmbraClient
import XCTest

final class RecordFormatsVectorTests: XCTestCase {
    private func hex(_ value: JSONValue?) throws -> [UInt8] { try Bytes.fromHex(try XCTUnwrap(value?.string)) }

    func testTheCommitmentsFilesEntries() throws {
        let v = try Vectors.json("commitments-file/entries.json")
        XCTAssertEqual(v["entryBytes"]?.int, commitmentEntryBytes)
        let outputs = try XCTUnwrap(v["outputs"]?.array)
        XCTAssertTrue(outputs.contains { $0["evidence"]?.string == "none" })
        for o in outputs {
            let ciphertext = o["ciphertext"]!.isNull ? nil : try hex(o["ciphertext"])
            let entry = try commitmentEntry(ciphertext: ciphertext)
            XCTAssertEqual(Bytes.hex(entry), o["entry"]?.string)
            let parts = try commitmentEntryParts(entry)
            assertSameJSON(parts.map { j(["point": j(Bytes.hex($0.point)), "tag": j(Bytes.hex($0.tag))]) } ?? .null, o["parts"]!, "position \(o["treeIndex"]!.int!)")
        }
    }

    func testTheReadRecords() throws {
        let v = try Vectors.json("read-record/records.json")
        XCTAssertEqual(v["recordBytes"]?.int, readRecordBytes)
        let all = try XCTUnwrap(v["outputs"]?.array) + (try XCTUnwrap(v["fixtureChain"]?.array))
        XCTAssertEqual(all.count, 50)
        for o in all {
            let commitment = try hex(o["commitment"])
            let ciphertext = o["ciphertext"]!.isNull ? nil : try hex(o["ciphertext"])
            let record = try readRecord(commitment: commitment, ciphertext: ciphertext)
            XCTAssertEqual(Bytes.hex(record), o["record"]?.string, "position \(o["position"]!.int!)")
            let parts = try readRecordParts(record)
            XCTAssertEqual(parts.commitment, Array(commitment[0..<16]))
            XCTAssertEqual(parts.elements == nil, ciphertext == nil)
            if let ciphertext, let elements = parts.elements {
                // With the ciphertext's own six elements as the pads, each message is zero and each element is
                // rebuilt as its pad: elements 1 to 5 whole (the field arithmetic and the bytes kept, not a decryption).
                let whole = try rebuildElements(shortened: elements, pads: Array(ciphertext[32...]))
                XCTAssertEqual(whole, Array(ciphertext[64..<224]), "position \(o["position"]!.int!): elements 1 to 5 rebuilt")
            }
        }
        let rows = try Vectors.json("read-record/rows.json")
        let entry = rows["commitments"]!
        let layout = Layout(rows: entry["rows"]!.int!, tables: entry["tables"]!.int!)
        let position = rows["position"]!.int!
        let place = try Profile.ipirSp1.placeRecord(recordBytes: readRecordBytes, layout: layout, key: position)
        assertSameJSON(j(["table": j(place.table), "index": j(place.index), "block": j(place.firstBlock), "row": j(place.row), "slot": j(place.slot),
                          "firstColumn": j(place.firstColumn), "lastColumn": j(place.lastColumn)]), rows["place"]!, "the place")
        let cells = try recordCells(try hex(rows["cells"]))
        XCTAssertEqual(cells.count, entry["cols"]!.int!)
        let record = try Profile.ipirSp1.recordOfRow(recordBytes: readRecordBytes, layout: layout, key: position, rowCells: cells)
        XCTAssertEqual(Bytes.hex(record), rows["record"]?.string)
        XCTAssertEqual(rows["record"]?.string, all.first { $0["source"]?.string == "fixture chain" && $0["position"]?.int == position }?["record"]?.string)
        for example in try XCTUnwrap(rows["examples"]?.array) {
            let p = try Profile.ipirSp1.placeRecord(recordBytes: readRecordBytes, layout: Layout(rows: example["rows"]!.int!, tables: example["tables"]!.int!),
                                                    key: example["position"]!.int!)
            assertSameJSON(j(["table": j(p.table), "index": j(p.index), "block": j(p.firstBlock), "row": j(p.row), "slot": j(p.slot),
                              "firstColumn": j(p.firstColumn), "lastColumn": j(p.lastColumn)]), example["place"]!, example["what"]!.string!)
        }
    }

    func testTheSpendChunksAndTheirRefusals() throws {
        let v = try Vectors.json("dust-spends/chunks.json")
        for c in try XCTUnwrap(v["chunks"]?.array) {
            let name = c["name"]!.string!
            let bytes = try hex(c["bytes"])
            XCTAssertEqual(Bytes.sha256Hex(bytes), c["sha256"]?.string, name)
            let chunk = try decodeSpendChunk(bytes)
            XCTAssertEqual([chunk.first, chunk.firstHeight, chunk.count], [c["first"]!.int!, c["firstHeight"]!.int!, c["count"]!.int!], name)
            let entries = try (0..<chunk.count).map { try spendChunkEntry(chunk, $0) }
            assertSameJSON(.array(entries.map { e in
                j(["prefix": j(Bytes.hex(e.prefix)), "declaredTime": j(e.declaredTime), "fee": j(e.fee.description), "position": j(e.position)])
            }), c["entries"]!, name)
            let l = try spendChunkLayout(bytes)
            assertSameJSON(j(["magicAndHeader": j(l.magicAndHeader), "prefixes": j(l.prefixes), "feeList": j(l.feeList), "times": j(l.times), "fees": j(l.fees),
                              "positions": j(l.positions), "total": j(l.total), "listedFees": j(l.listedFees), "feesByPlace": j(l.feesByPlace)]),
                           c["layout"]!, "\(name): layout")
            XCTAssertEqual(try spendChunkEnd(bytes, at: 0).end, bytes.count, name)
            // Each entry's prefix is found where it is.
            for (i, e) in entries.enumerated() { XCTAssertTrue(try findSpendPrefix(chunk, prefix: e.prefix).contains(i), name) }
        }
        let refusals = try XCTUnwrap(v["refusals"]?.array)
        XCTAssertEqual(refusals.count, 7)
        for r in refusals {
            XCTAssertThrowsError(try decodeSpendChunk(try hex(r["bytes"])), r["name"]!.string!)
        }
    }

    func testTheRangesAReturningWalletReads() throws {
        for r in try XCTUnwrap(try Vectors.json("dust-spends/ranges.json")["ranges"]?.array) {
            let name = r["name"]!.string!
            let bytes = try hex(r["bytes"])
            let chunk = r["chunk"]!.int!
            if let reason = r["refused"]?.string {
                XCTAssertThrowsError(try decodeSpendChunks(bytes, chunk: chunk), name) { error in
                    // The reason the vector gives, in the decoder's words: the entry a range begins at, or the short chunk.
                    let message = (error as? RangeError)?.message ?? ""
                    let numbers = reason.split(whereSeparator: { !$0.isNumber }).map(String.init)
                    XCTAssertTrue(numbers.allSatisfy { message.contains($0) }, "\(name): \(message)")
                }
            } else {
                let decoded = try decodeSpendChunks(bytes, chunk: chunk)
                assertSameJSON(.array(decoded.map { j(["first": j($0.first), "count": j($0.count)]) }), r["decoded"]!, name)
            }
        }
    }

    func testTheFileAndItsIndexAtEachHeight() throws {
        let v = try Vectors.json("dust-spends/file.json")
        for h in try XCTUnwrap(v["heights"]?.array) {
            let height = h["height"]!.int!
            let chunks = h["chunks"]!.array!
            let index = try hex(h["index"])
            let starts = chunks.map { ints($0["range"])[0] }
            XCTAssertEqual(try spendIndexStarts(index), starts, "the index at \(height)")
            for k in 0..<starts.count {
                XCTAssertEqual(try spendIndexStarts(Array(index[(8 * k)...]), firstChunk: k), Array(starts[k...]), "the index from chunk \(k) at \(height)")
                XCTAssertEqual(try spendIndexEntry(start: starts[k]), Array(index[(8 * k)..<(8 * k + 8)]))
            }
            XCTAssertEqual(chunks.map { $0["count"]!.int! }.reduce(0, +), h["entries"]!.int!, "\(height)")
            XCTAssertEqual(ints(chunks.last!["range"])[1] + 1, h["bytes"]!.int!, "\(height)")
            XCTAssertTrue(chunks.dropLast().allSatisfy { $0["count"]!.int! == spendChunkEntries }, "\(height)")
            XCTAssertEqual(chunks.map { $0["first"]!.int! }, (0..<chunks.count).map { $0 * spendChunkEntries })
            XCTAssertEqual(h["mark"]!.int!, chunks.dropLast().last.map { ints($0["range"])[1] + 1 } ?? 0, "where the full chunks end at \(height)")
            if chunks.count == 1 { XCTAssertEqual(h["contentHash"]?.string, chunks[0]["sha256"]?.string, "a file of one chunk is that chunk") }
        }
    }

    func testAWalletsWalkThroughTheSpendFile() throws {
        let v = try Vectors.json("dust-spends/walk.json")
        let chunks = try decodeSpendChunks(try hex(v["file"]))
        XCTAssertEqual(chunks.count, 1)
        let chunk = chunks[0]
        XCTAssertEqual(chunk.count, v["entries"]?.int)
        XCTAssertEqual(try (0..<chunk.count).map { Bytes.hex(try spendChunkEntry(chunk, $0).prefix) }, v["prefixes"]!.array!.map { $0.string! })
        let falseMatches = Dictionary(grouping: v["falseMatches"]!.array!, by: { $0["of"]!.string!.prefix(1) }).mapValues { $0.map { $0["entry"]!.int! } }
        for c in try XCTUnwrap(v["chains"]?.array) {
            let name = c["name"]!.string!
            let kept = c["kept"]!.array!
            let dropped = ints(c["dropped"])
            var matched = Set<Int>()
            for (s, search) in c["searches"]!.array!.enumerated() {
                let found = try findSpendPrefix(chunk, prefix: try hex(search["prefix"]), from: search["from"]!.int!)
                matched.formUnion(found)
                if s == 0 {
                    // The first search starts at the first entry whose position is above the first coin's.
                    let from = chunk.positions.firstIndex { $0 > c["firstCoinPosition"]!.int! } ?? chunk.count
                    XCTAssertEqual(search["from"]?.int, from, name)
                }
            }
            // Every entry a search matched was kept or dropped, and nothing else was.
            XCTAssertEqual(matched, Set(kept.map { $0["entry"]!.int! } + dropped), name)
            // A kept entry gives the coin at its position.
            for k in kept { XCTAssertEqual(chunk.positions[k["entry"]!.int!], k["position"]!.int!, name) }
            // The dropped entries are the false matches of the chain's owner.
            XCTAssertEqual(Set(dropped), Set(falseMatches[name.prefix(1)] ?? []), name)
        }
    }

    func testTheFirstCoinsMapEntriesRecordsAndChangeLog() throws {
        let v = try Vectors.json("first-coins/records.json")
        let firstCoins = try XCTUnwrap(v["firstCoins"]?.array)
        for f in firstCoins {
            let owner = try hex(f["owner"])
            let record = try hex(f["record"])
            XCTAssertEqual(Bytes.hex(try firstCoinMapEntry(owner: owner)), f["mapEntry"]?.string)
            XCTAssertEqual(try firstCoinMatches(try hex(f["mapEntry"]), keys: [owner], first: f["index"]!.int!), [FirstCoinMatch(index: f["index"]!.int!, key: 0)])
            let parts = try firstCoinRecordParts(record)
            XCTAssertEqual(try firstCoinRecord(parts), record, "the record written again from its parts")
            XCTAssertEqual(parts.position, Bytes.readLittleEndian(record, at: 48, count: 4))
        }
        for u in try XCTUnwrap(v["updates"]?.array) {
            let index = u["index"]!.int!
            let spentTime = UInt64(u["spentTime"]!.string!)!
            XCTAssertEqual(Bytes.hex(try firstCoinChange(index: index, spentTime: spentTime)), u["change"]?.string)
            XCTAssertEqual(Bytes.hex(try spentTimeBytes(spentTime)), u["spentBytes"]?.string)
            XCTAssertEqual(try firstCoinChanges(try hex(u["change"])), [FirstCoinChange(index: index, spentTime: spentTime)])
            XCTAssertEqual(try firstCoinChangesOf(try hex(u["change"]), indexes: [index + 1]), [])
        }
        let s = try XCTUnwrap(v["spentInPlace"])
        let spentTime = UInt64(s["spentTime"]!.string!)!
        let before = try hex(s["before"])
        XCTAssertEqual(Bytes.hex(try withSpentTime(before, spentTime: spentTime)), s["after"]?.string)
        XCTAssertEqual(try withSpentTime(try hex(s["after"]), spentTime: nil), before)
        XCTAssertNil(try firstCoinRecordParts(before).spentTime)
        XCTAssertEqual(try firstCoinRecordParts(try hex(s["after"])).spentTime, spentTime)
        XCTAssertEqual(Bytes.hex(try firstCoinChange(index: s["index"]!.int!, spentTime: spentTime)), s["change"]?.string)
        // The initial value above 2^64 of this coin is read as a 128-bit value, not cut.
        XCTAssertGreaterThan(try firstCoinRecordParts(before).initialValue, Unsigned128(0))
    }

    func testTheFirstCoinsRow() throws {
        let v = try Vectors.json("first-coins/rows.json")
        let index = try XCTUnwrap(v["index"]?.int)
        var records: [[UInt8]] = []
        for h in try XCTUnwrap(v["heights"]?.array) {
            let entry = h["entry"]!
            let layout = Layout(rows: entry["rows"]!.int!, tables: entry["tables"]!.int!)
            let place = try Profile.ipirSp1.placeRecord(recordBytes: firstCoinRecordBytes, layout: layout, key: index)
            assertSameJSON(j(["table": j(place.table), "row": j(place.row), "slot": j(place.slot), "block": j(place.firstBlock),
                              "columns": j([place.firstColumn, place.lastColumn])]), h["place"]!, "the place at \(h["height"]!.int!)")
            let cells = try recordCells(try hex(h["cells"]))
            XCTAssertEqual(cells.count, entry["cols"]!.int!)
            let record = try Profile.ipirSp1.recordOfRow(recordBytes: firstCoinRecordBytes, layout: layout, key: index, rowCells: cells)
            XCTAssertEqual(Bytes.hex(record), h["record"]?.string)
            records.append(record)
        }
        // The second height rewrote bytes 60 to 63 only: the Night was spent.
        XCTAssertEqual(Array(records[0][0..<60]), Array(records[1][0..<60]))
        XCTAssertNil(try firstCoinRecordParts(records[0]).spentTime)
        XCTAssertNotNil(try firstCoinRecordParts(records[1]).spentTime)
    }
}
