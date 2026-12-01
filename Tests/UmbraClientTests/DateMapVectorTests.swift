// The date map vectors (`vectors/date-map/`), read as a client developer reads them: a worked case, a generated chain
// with days that have no block, and Mainnet's chain for both modules. The same assertions as UmbraDB's
// `test/private-sync/tables/files/date-map-vectors.test.ts`: the blocks written give the bytes, the bytes decode to T0
// and the pointers a direct scan of the blocks finds, and each lookup gives its day and pointer.

import UmbraClient
import XCTest

final class DateMapVectorTests: XCTestCase {
    private struct Block {
        let height: Int
        let time: Int
        let before: DateMapCounters
    }

    private func blocks(_ v: JSONValue) -> [Block] {
        v["blocks"]!.array!.map { b in
            let x = ints(b)
            return Block(height: x[0], time: x[1], before: DateMapCounters(x[2], x[3]))
        }
    }

    /// The date map the writer makes of `blocks`, each step committed once its bytes are taken.
    private func write(_ blocks: [Block], writer: DateMapWriter = DateMapWriter()) throws -> [UInt8] {
        var writer = writer
        var bytes: [UInt8] = []
        for block in blocks {
            let step = try writer.block(time: block.time, before: block.before)
            try writer.commit(step)
            bytes += step.bytes
        }
        return bytes
    }

    /// The pointers of `blocks` found by a direct scan, apart from the writer: for each day j up to the last block's, the
    /// counters before the first block whose time is on or after T0 + 86,400 j.
    private func scanPointers(_ blocks: [Block]) -> [DateMapCounters] {
        let t0 = blocks[0].time
        let lastDay = blocks.map { ($0.time - t0) / 86_400 }.max()!
        return (0...lastDay).map { day in blocks.first { $0.time >= t0 + 86_400 * day }!.before }
    }

    private func check(_ name: String) throws {
        let v = try Vectors.json("date-map/\(name)")
        let bytes = try Bytes.fromHex(v["bytes"]!.string!)
        let chain = blocks(v)
        XCTAssertEqual(v["counters"]?.array?.count, 2, name)

        // Its blocks, given to the writer, make its bytes; a writer resumed from the first half's bytes makes the rest.
        XCTAssertEqual(Bytes.hex(try write(chain)), v["bytes"]!.string, name)
        let half = chain.count / 2
        let first = try write(Array(chain[0..<half]))
        XCTAssertEqual(first + (try write(Array(chain[half...]), writer: try DateMapWriter.resume(first))), bytes, "\(name): resumed")

        // Its bytes decode to T0 and its pointers, which a direct scan of its blocks finds too.
        let map = try decodeDateMap(bytes)
        XCTAssertEqual(map.t0, v["t0"]!.int, name)
        XCTAssertEqual(map.t0, chain[0].time, name)
        XCTAssertEqual(map.pointers.map(\.pair), v["pointers"]!.array!.map(ints), name)
        XCTAssertEqual(scanPointers(chain), map.pointers, name)

        // Its lookups give each date's day and pointer.
        let lookups = try XCTUnwrap(v["lookups"]?.array)
        XCTAssertFalse(lookups.isEmpty)
        for lookup in lookups {
            let x = ints(lookup)
            let pointer = try dateMapPointer(map, date: x[0])
            XCTAssertEqual([try dateMapDay(map, date: x[0]), pointer.first, pointer.second], Array(x[1...3]), "\(name): lookup \(x[0])")
            // The start a wallet of that date takes with no step back is the same pointer.
            let start = try dateStart(t0: map.t0, pairs: pairsOf(bytes), date: Swift.max(0, x[0]), stepBackDays: 0)
            if x[0] >= 0 { XCTAssertEqual(start.positions, pointer.pair, "\(name): dateStart \(x[0])") }
        }
    }

    /// The map's pairs as written (day 0 the counters, every later day their growth).
    private func pairsOf(_ bytes: [UInt8]) throws -> [[Int]] {
        var pairs: [[Int]] = []
        var at = dateMapT0Bytes
        while at < bytes.count {
            let a = try decodeLEB128(bytes, at: at)
            let b = try decodeLEB128(bytes, at: a.next)
            pairs.append([Int(a.value), Int(b.value)])
            at = b.next
        }
        return pairs
    }

    func testSmall() throws { try check("small.json") }
    func testGenerated() throws { try check("generated.json") }
    func testMainnetShielded() throws { try check("mainnet-shielded.json") }
    func testMainnetDust() throws { try check("mainnet-dust.json") }

    func testTheRecordedChain() throws {
        let shielded = try Vectors.json("date-map/mainnet-shielded.json")
        let dust = try Vectors.json("date-map/mainnet-dust.json")
        XCTAssertEqual(shielded["source"]?["query"]?.string, "recorded-chain.sql")
        XCTAssertFalse(try Vectors.text("date-map/recorded-chain.sql").isEmpty)
        assertSameJSON(try XCTUnwrap(shielded["source"]?["parameters"]),
                       j(["first": j(0), "last": j(3_610_536), "k0": j("zswap-output"), "k1": j("zswap-input")]), "the shielded source")
        assertSameJSON(try XCTUnwrap(dust["source"]?["parameters"]),
                       j(["first": j(3_346_139), "last": j(3_610_536), "k0": j("dust-spend-processed"), "k1": j("dust-initial-utxo")]), "the Dust source")
        XCTAssertEqual([shielded["pointers"]!.array!.count, dust["pointers"]!.array!.count], [254, 19])
        // Pointer 252 of mod-shielded holds the 38,053 outputs of the design's example manifest.
        XCTAssertEqual(ints(shielded["pointers"]![252]), [38_053, 18_900])
        // Mainnet's genesis is a day and a half before block 1: day 1's first block is block 1.
        XCTAssertEqual(blocks(shielded).prefix(2).map(\.height), [0, 1])
        XCTAssertGreaterThan(blocks(shielded)[1].time - shielded["t0"]!.int!, 86_400)
    }

    func testAStepBackGoesBackDaysNeverBelowDayZero() throws {
        let map = try decodeDateMap(try Bytes.fromHex(try Vectors.json("date-map/small.json")["bytes"]!.string!))
        XCTAssertEqual(try dateMapPointer(map, date: 260_200, stepBackDays: 1), DateMapCounters(12, 300))
        XCTAssertEqual(try dateMapPointer(map, date: 260_200, stepBackDays: 2), DateMapCounters(5, 2))
        XCTAssertEqual(try dateMapPointer(map, date: 260_200, stepBackDays: 30), DateMapCounters(0, 0))
    }

    func testTheFolderHoldsTheVectorsTested() throws {
        XCTAssertEqual(try Vectors.files("date-map"), ["generated.json", "mainnet-dust.json", "mainnet-shielded.json", "recorded-chain.sql", "small.json"])
    }
}
