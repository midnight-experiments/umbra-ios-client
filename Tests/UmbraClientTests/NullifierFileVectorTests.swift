// The nullifier file vector (`vectors/nullifier-file/entries.json`): nullifiers with their entry of `file/nullifiers`
// and their 33-byte record, the file of those entries, and a wallet's coins with every position each matches and where
// the records at all of them settle it. The whole file is made again here from its stream, as UmbraDB's
// `test/private-sync/tables/nullifier-matches.test.ts` makes it (each nullifier the SHA-256 of `<stream>/<label>`, two
// sharing a coin's first 7 bytes), and compared; then each record is read back, as its 33 bytes and as the 34 bytes its
// cells decode to.

import UmbraClient
import XCTest

final class NullifierFileVectorTests: XCTestCase {
    private let stream = "nullifier entries"

    /// 32 bytes drawn from `label`.
    private func drawn(_ label: String) -> [UInt8] { Bytes.sha256(Bytes.ascii("\(stream)/\(label)")) }

    /// `nullifier`'s first 7 bytes with 25 bytes drawn from `label`: another nullifier with the same entry.
    private func sharing(_ nullifier: [UInt8], _ label: String) -> [UInt8] { Array(nullifier[0..<7]) + Array(drawn(label)[7...]) }

    func testTheVectorIsWhatTheFunctionsGive() throws {
        let v = try Vectors.json("nullifier-file/entries.json")
        XCTAssertEqual(v["stream"]?.string, stream)
        let wallet = drawn("wallet coin spent")
        let twice = drawn("wallet coin unspent, its 7 bytes in the file twice")
        let never = drawn("wallet coin unspent")
        let chain: [(label: String, nullifier: [UInt8], height: UInt32, transactionIndex: UInt32)] = [
            ("a", drawn("a"), 3, 0),
            ("another nullifier with the spent coin's 7 bytes", sharing(wallet, "shares the spent coin's"), 3, 1),
            ("b", drawn("b"), 5, 0),
            ("the wallet's spent coin", wallet, 8, 2),
            ("c", drawn("c"), 8, 2),
            ("one of two nullifiers with an unspent coin's 7 bytes", sharing(twice, "first"), 9, 0),
            ("two of two nullifiers with an unspent coin's 7 bytes", sharing(twice, "second"), 12, 4_294_967_295),
            ("d", drawn("d"), 4_294_967_295, 0),
        ]
        let spent = try chain.map { s in
            j(["label": j(s.label), "nullifier": j(Bytes.hex(s.nullifier)), "height": j(Int(s.height)), "transactionIndex": j(Int(s.transactionIndex)),
               "entry": j(Bytes.hex(try nullifierEntry(s.nullifier))),
               "record": j(Bytes.hex(try nullifierRecord(s.nullifier, height: s.height, transactionIndex: s.transactionIndex)))])
        }
        let file = try chain.flatMap { try nullifierEntry($0.nullifier) }
        let records = try chain.map { try nullifierRecord($0.nullifier, height: $0.height, transactionIndex: $0.transactionIndex) }
        let coins = try [("spent, its 7 bytes shared with an earlier entry", wallet), ("unspent, its 7 bytes in two entries of other nullifiers", twice),
                         ("unspent, no entry", never)].map { label, nullifier -> JSONValue in
            let matches = try nullifierMatches(file, nullifier: nullifier)
            let settled = try settleNullifier(nullifier, records: matches.map { NullifierRecordAt(position: $0, record: records[$0]) })
            return j(["label": j(label), "nullifier": j(Bytes.hex(nullifier)), "matches": j(matches),
                      "spent": settled.map { j(["position": j($0.position), "height": j(Int($0.height)), "transactionIndex": j(Int($0.transactionIndex))]) } ?? .null])
        }
        assertSameJSON(.array(spent), try XCTUnwrap(v["spent"]), "spent")
        XCTAssertEqual(Bytes.hex(file), v["file"]?.string)
        assertSameJSON(.array(coins), try XCTUnwrap(v["coins"]), "coins")
        XCTAssertEqual(v.keys, ["about", "stream", "spent", "file", "coins"])
    }

    func testEachRecordReadsBackFromItsBytesAndItsCells() throws {
        let v = try Vectors.json("nullifier-file/entries.json")
        let file = try Bytes.fromHex(v["file"]!.string!)
        let spent = try XCTUnwrap(v["spent"]?.array)
        XCTAssertEqual(file.count, spent.count * nullifierEntryBytes)
        let geometry = try Profile.ipirSp1.recordGeometry(recordBytes: NullifierRecordLayout.bytes)
        XCTAssertEqual(geometry.cellsPerRecord * Profile.ipirSp1.cellBytes, NullifierRecordLayout.cellsBytes)
        for (i, s) in spent.enumerated() {
            let nullifier = try Bytes.fromHex(s["nullifier"]!.string!)
            let record = try Bytes.fromHex(s["record"]!.string!)
            XCTAssertEqual(Array(file[(i * 7)..<((i + 1) * 7)]), try Bytes.fromHex(s["entry"]!.string!))
            let expected = NullifierSpend(height: UInt32(s["height"]!.int!), transactionIndex: UInt32(s["transactionIndex"]!.int!))
            XCTAssertEqual(try readNullifierRecord(record, nullifier: nullifier), expected)
            // Record i read by PIR: its 17 cells, decoded to 34 bytes, the last zero.
            let cells = try recordCells(record, cells: geometry.cellsPerRecord)
            let decoded = try bytesOfCells(cells)
            XCTAssertEqual(decoded, record + [0])
            XCTAssertEqual(try readNullifierRecord(decoded, nullifier: nullifier), expected)
            XCTAssertEqual(try nullifierMatches(file, nullifier: nullifier).contains(i), true)
        }
        // The cells of a stale or mixed answer (the 34th byte not zero) are no record: settled as unread.
        let coin = try XCTUnwrap(v["coins"]?[0])
        let nullifier = try Bytes.fromHex(coin["nullifier"]!.string!)
        var unread: [Int] = []
        let garbled = try Bytes.fromHex(spent[3]["record"]!.string!) + [1]
        XCTAssertNil(try settleNullifier(nullifier, records: [NullifierRecordAt(position: 3, record: garbled)], unread: { unread.append($0) }))
        XCTAssertEqual(unread, [3])
        XCTAssertThrowsError(try readNullifierRecord(garbled, nullifier: nullifier))
        // A position given twice is refused.
        let record = try Bytes.fromHex(spent[3]["record"]!.string!)
        XCTAssertThrowsError(try settleNullifier(nullifier, records: [NullifierRecordAt(position: 3, record: record), NullifierRecordAt(position: 3, record: record)]))
    }

    func testTheFolderHoldsTheVectorTested() throws {
        XCTAssertEqual(try Vectors.files("nullifier-file"), ["entries.json"])
    }
}
