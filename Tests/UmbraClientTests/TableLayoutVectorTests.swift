// The table-layout vectors (`vectors/table-layout/`), read as a client developer reads them: the profile's sizes, the
// shape rule and balanced tables, where records lie, and the four worked examples. The same assertions as UmbraDB's
// `test/private-sync/tables/vectors.test.ts`, case by case.

import UmbraClient
import XCTest

final class TableLayoutVectorTests: XCTestCase {
    let p = Profile.ipirSp1

    func testSizes() throws {
        let v = try Vectors.json("table-layout/sizes.json")
        let profile = try XCTUnwrap(v["profile"])
        assertSameJSON(j([
            "name": j(p.name), "ring": j(p.ring), "cellBytes": j(p.cellBytes), "maxRows": j(p.maxRows), "maxCells": j(p.maxCells),
            "callRequests": j(p.callRequests), "headerBytes": j(p.headerBytes), "keyBytes": j(p.keyBytes), "queryBits": j(p.queryBits),
            "answerBits": j(p.answerBits), "answerDigestBytes": j(p.answerDigestBytes), "maskBits": j(p.maskBits), "packingBytes": j(p.packingBytes),
        ]), profile, "the profile")
        let shapes = try XCTUnwrap(v["shapes"]?.array)
        XCTAssertGreaterThan(shapes.count, 10)
        for s in shapes {
            let shape = Shape(rows: s["rows"]!.int!, cols: s["cols"]!.int!)
            assertSameJSON(j([
                "rows": j(shape.rows), "cols": j(shape.cols), "requestBytes": j(try p.requestBytes(rows: shape.rows)),
                "answerBytes": j(try p.answerBytes(cols: shape.cols)), "columnBlocks": j(try p.columnBlocks(cols: shape.cols)),
                "masksBytes": j(try p.masksBytes(cols: shape.cols)), "cellsBytes": j(try p.cellsBytes(shape)), "memoryBytes": j(try p.memoryBytes(shape)),
            ]), s, "shape \(shape.rows) × \(shape.cols)")
        }
        let calls = try XCTUnwrap(v["calls"]?.array)
        XCTAssertFalse(calls.isEmpty)
        for c in calls {
            let size = try p.callSize(Shape(rows: c["rows"]!.int!, cols: c["cols"]!.int!), tables: c["tables"]!.int!)
            assertSameJSON(j(["rows": c["rows"]!, "cols": c["cols"]!, "tables": c["tables"]!, "requests": j(size.requests), "up": j(size.up),
                              "down": j(size.down)]), c, "call \(c.compactText)")
        }
    }

    func testShapes() throws {
        let v = try Vectors.json("table-layout/shapes.json")
        let records = try XCTUnwrap(v["records"]?.array)
        XCTAssertFalse(records.isEmpty)
        for r in records {
            let a = try p.tablesFor(recordBytes: r["recordBytes"]!.int!, records: r["records"]!.int!)
            assertSameJSON(j(["recordBytes": r["recordBytes"]!, "records": r["records"]!, "tables": j(a.tables), "rows": j(a.rows), "cols": j(a.cols)]),
                           r, "records \(r.compactText)")
        }
        let nullifierBytes = try namedTable(module: .shielded, name: "nullifiers").recordBytes
        XCTAssertTrue(records.contains { $0["recordBytes"]?.int == nullifierBytes })
        let builds = try XCTUnwrap(v["builds"]?.array)
        XCTAssertFalse(builds.isEmpty)
        for b in builds {
            let module = try XCTUnwrap(SyncModule(rawValue: b["module"]!.string!))
            let t = try namedTable(module: module, name: b["name"]!.string!)
            XCTAssertEqual(t.recordBytes, b["recordBytes"]!.int)
            XCTAssertEqual(t.defaultChunk, b["chunk"]!.int)
            let build = try p.planBuild(recordBytes: t.recordBytes, entries: b["entries"]!.int!, chunk: b["chunk"]!.int!)
            assertSameJSON(j(["module": b["module"]!, "name": b["name"]!, "recordBytes": b["recordBytes"]!, "entries": b["entries"]!, "chunk": b["chunk"]!,
                              "tables": j(build.tables), "rows": j(build.rows), "cols": j(build.cols), "capacity": j(build.capacity)]),
                           b, "build \(b.compactText)")
        }
    }

    func testPlacement() throws {
        let v = try Vectors.json("table-layout/placement.json")
        for r in try XCTUnwrap(v["records"]?.array) {
            let place = try p.placeRecord(recordBytes: r["recordBytes"]!.int!, layout: Layout(rows: r["rows"]!.int!, tables: r["tables"]!.int!),
                                          key: r["key"]!.int!)
            assertSameJSON(j([
                "recordBytes": r["recordBytes"]!, "rows": r["rows"]!, "tables": r["tables"]!, "key": j(place.key), "table": j(place.table),
                "index": j(place.index), "unit": j(place.unit), "row": j(place.row), "slot": j(place.slot), "firstBlock": j(place.firstBlock),
                "lastBlock": j(place.lastBlock), "firstColumn": j(place.firstColumn), "lastColumn": j(place.lastColumn),
            ]), r, "record \(r.compactText)")
        }
        for r in try XCTUnwrap(v["recordsInTable"]?.array) {
            let tables = r["tables"]!.int!
            XCTAssertEqual(try (0..<tables).map { try recordsInTable(entries: r["entries"]!.int!, tables: tables, table: $0) }, ints(r["records"]))
        }
        for b in try XCTUnwrap(v["blocksHoldingRecords"]?.array) {
            XCTAssertEqual(try p.blocksHoldingRecords(recordBytes: b["recordBytes"]!.int!, shape: Shape(rows: b["rows"]!.int!, cols: b["cols"]!.int!),
                                                      records: b["records"]!.int!), b["blocks"]!.int, b.compactText)
        }
        for r in try XCTUnwrap(v["requestsPerTable"]?.array) {
            XCTAssertEqual(try p.requestsPerTable(tables: r["tables"]!.int!), r["requests"]!.int)
        }
        for g in try XCTUnwrap(v["groups"]?.array) {
            let place = try groupOf(position: g["position"]!.int!)
            assertSameJSON(j(["position": j(place.position), "group": j(place.group), "offset": j(place.offset), "firstByte": j(place.firstByte),
                              "lastByte": j(place.lastByte)]), g, "group of \(place.position)")
        }
        for t in try XCTUnwrap(v["trees"]?.array) {
            let size = t["treeSize"]!.int!
            assertSameJSON(j(["treeSize": j(size), "groups": j(try groupCount(treeSize: size)), "fullGroups": j(try fullGroups(treeSize: size))]), t,
                           "tree of \(size)")
        }
    }

    func testExample1MainnetOneTable() throws {
        let example = try XCTUnwrap(try Vectors.json("table-layout/examples.json")["examples"]?[0])
        let c = example["commitments"]!
        let g = try p.recordGeometry(recordBytes: c["recordBytes"]!.int!)
        let a = try p.tablesFor(recordBytes: c["recordBytes"]!.int!, records: c["entries"]!.int!)
        let at = try p.placeRecord(recordBytes: c["recordBytes"]!.int!, layout: a.layout, key: c["key"]!.int!)
        assertSameJSON(j([
            "tables": j(a.tables), "rows": j(a.rows), "cols": j(a.cols), "cellsPerRecord": j(g.cellsPerRecord), "blocksPerRecord": j(g.blocksPerRecord),
            "recordsPerRow": j(g.recordsPerRow), "recordsPerBlock": j(g.recordsPerBlock(rows: a.rows)), "table": j(at.table), "index": j(at.index),
            "unit": j(at.unit), "row": j(at.row), "slot": j(at.slot), "columns": j([at.firstColumn, at.lastColumn]),
            "blocks": j([at.firstBlock, at.lastBlock]), "requestsPerTable": j(try p.requestsPerTable(tables: a.tables)),
        ]), c["expect"]!, "example 1, commitments")

        let paths = example["paths"]!
        let group = try groupOf(position: paths["position"]!.int!)
        let pg = try p.recordGeometry(recordBytes: paths["recordBytes"]!.int!)
        let treeSize = paths["treeSize"]!.int!
        let pa = try p.tablesFor(recordBytes: paths["recordBytes"]!.int!, records: groupCount(treeSize: treeSize))
        let pat = try p.placeRecord(recordBytes: paths["recordBytes"]!.int!, layout: pa.layout, key: group.group)
        let expect = paths["expect"]!
        assertSameJSON(j([
            "group": j(group.group), "offset": j(group.offset), "groups": j(try groupCount(treeSize: treeSize)),
            "fullGroups": j(try fullGroups(treeSize: treeSize)), "openGroup": j(try groupCount(treeSize: treeSize) - 1), "tables": j(pa.tables),
            "rows": j(pa.rows), "cols": j(pa.cols), "cellsPerRecord": j(pg.cellsPerRecord), "blocksPerRecord": j(pg.blocksPerRecord),
            "unit": j(pat.unit), "row": j(pat.row), "blocks": j([pat.firstBlock, pat.lastBlock]),
        ]), expect, "example 1, paths")
        XCTAssertTrue(try isOpenGroup(expect["openGroup"]!.int!, treeSize: treeSize))
    }

    func testExample2FiftyMillionThreeTables() throws {
        let example = try XCTUnwrap(try Vectors.json("table-layout/examples.json")["examples"]?[1])
        let c = example["commitments"]!
        let (recordBytes, entries) = (c["recordBytes"]!.int!, c["entries"]!.int!)
        let g = try p.recordGeometry(recordBytes: recordBytes)
        let a = try p.tablesFor(recordBytes: recordBytes, records: entries)
        let at = try p.placeRecord(recordBytes: recordBytes, layout: a.layout, key: c["key"]!.int!)
        let perTable = try (0..<a.tables).map {
            try p.blocksHoldingRecords(recordBytes: recordBytes, shape: a.shape, records: recordsInTable(entries: entries, tables: a.tables, table: $0))
        }
        assertSameJSON(j([
            "cellsOneTable": j(entries * g.cellsPerRecord), "tables": j(a.tables), "rows": j(a.rows), "cols": j(a.cols),
            "blocksPerTable": j(a.cols / p.ring), "recordsPerBlock": j(g.recordsPerBlock(rows: a.rows)), "table": j(at.table), "index": j(at.index),
            "unit": j(at.unit), "indexInBlock": j(at.row * g.recordsPerRow + at.slot), "row": j(at.row), "slot": j(at.slot),
            "columns": j([at.firstColumn, at.lastColumn]), "requestsPerTable": j(try p.requestsPerTable(tables: a.tables)),
            "requests": j(try p.callSize(a.shape, tables: a.tables).requests), "maskBlocks": j(perTable.reduce(0, +)),
        ]), c["expect"]!, "example 2, commitments")

        let paths = example["paths"]!
        let group = try groupOf(position: paths["position"]!.int!)
        let treeSize = paths["treeSize"]!.int!
        let pa = try p.tablesFor(recordBytes: paths["recordBytes"]!.int!, records: groupCount(treeSize: treeSize))
        let pat = try p.placeRecord(recordBytes: paths["recordBytes"]!.int!, layout: pa.layout, key: group.group)
        assertSameJSON(j([
            "group": j(group.group), "open": j(try isOpenGroup(group.group, treeSize: treeSize)), "tables": j(pa.tables), "rows": j(pa.rows),
            "cols": j(pa.cols), "table": j(pat.table), "index": j(pat.index), "unit": j(pat.unit), "row": j(pat.row),
            "blocks": j([pat.firstBlock, pat.lastBlock]),
        ]), paths["expect"]!, "example 2, paths")
    }

    func testExample3FiftyMillionNullifiers() throws {
        let example = try XCTUnwrap(try Vectors.json("table-layout/examples.json")["examples"]?[2])
        let n = example["nullifiers"]!
        XCTAssertEqual(n["recordBytes"]!.int, try namedTable(module: .shielded, name: "nullifiers").recordBytes)
        let (recordBytes, entries, key, fileBytes) = (n["recordBytes"]!.int!, n["entries"]!.int!, n["key"]!.int!, n["fileBytes"]!.int!)
        let g = try p.recordGeometry(recordBytes: recordBytes)
        let a = try p.tablesFor(recordBytes: recordBytes, records: entries)
        let at = try p.placeRecord(recordBytes: recordBytes, layout: a.layout, key: key)
        assertSameJSON(j([
            "entryBytes": j([key * fileBytes, (key + 1) * fileBytes]), "tables": j(a.tables), "rows": j(a.rows), "cols": j(a.cols),
            "mostPerTable": j(try p.mostRecordsPerTable(recordBytes: recordBytes)), "cellsPerRecord": j(g.cellsPerRecord),
            "recordsPerRow": j(g.recordsPerRow), "recordsPerBlock": j(g.recordsPerBlock(rows: a.rows)), "table": j(at.table), "index": j(at.index),
            "unit": j(at.unit), "indexInBlock": j(at.row * g.recordsPerRow + at.slot), "row": j(at.row), "slot": j(at.slot),
            "columns": j([at.firstColumn, at.lastColumn]), "requestsPerTable": j(try p.requestsPerTable(tables: a.tables)),
            "maskBlocks": j(try p.blocksHoldingRecords(recordBytes: recordBytes, shape: a.shape,
                                                         records: recordsInTable(entries: entries, tables: a.tables, table: 0))),
        ]), n["expect"]!, "example 3, nullifiers")
    }

    func testExample4DustOnMainnet() throws {
        let example = try XCTUnwrap(try Vectors.json("table-layout/examples.json")["examples"]?[3])
        let f = example["firstCoins"]!
        let g = try p.recordGeometry(recordBytes: f["recordBytes"]!.int!)
        let a = try p.tablesFor(recordBytes: f["recordBytes"]!.int!, records: f["entries"]!.int!)
        let at = try p.placeRecord(recordBytes: f["recordBytes"]!.int!, layout: a.layout, key: f["key"]!.int!)
        assertSameJSON(j([
            "tables": j(a.tables), "rows": j(a.rows), "cols": j(a.cols), "cellsPerRecord": j(g.cellsPerRecord), "recordsPerRow": j(g.recordsPerRow),
            "recordsPerBlock": j(g.recordsPerBlock(rows: a.rows)), "unit": j(at.unit), "row": j(at.row), "slot": j(at.slot),
            "columns": j([at.firstColumn, at.lastColumn]),
        ]), f["expect"]!, "example 4, first coins")

        // The Dust commitment groups at their starting shape: today's groups plus one chunk.
        let paths = example["paths"]!
        let build = try p.planBuild(recordBytes: paths["recordBytes"]!.int!, entries: paths["groupsToday"]!.int!, chunk: paths["chunk"]!.int!)
        let group = try groupOf(position: paths["position"]!.int!)
        let pat = try p.placeRecord(recordBytes: paths["recordBytes"]!.int!, layout: build.allocation.layout, key: group.group)
        assertSameJSON(j([
            "tables": j(build.tables), "rows": j(build.rows), "cols": j(build.cols), "group": j(group.group), "offset": j(group.offset),
            "bytes": j([group.firstByte, group.lastByte]), "unit": j(pat.unit), "row": j(pat.row), "blocks": j([pat.firstBlock, pat.lastBlock]),
        ]), paths["expect"]!, "example 4, paths")

        let gp = example["generationPaths"]!
        let gen = try groupOf(position: gp["position"]!.int!)
        let ga = try p.tablesFor(recordBytes: gp["recordBytes"]!.int!, records: groupCount(treeSize: gp["treeSize"]!.int!))
        let gat = try p.placeRecord(recordBytes: gp["recordBytes"]!.int!, layout: ga.layout, key: gen.group)
        assertSameJSON(j([
            "tables": j(ga.tables), "rows": j(ga.rows), "cols": j(ga.cols), "group": j(gen.group), "row": j(gat.row),
            "blocks": j([gat.firstBlock, gat.lastBlock]),
        ]), gp["expect"]!, "example 4, generation paths")
    }

    func testTheFolderHoldsTheFourFilesTested() throws {
        XCTAssertEqual(try Vectors.files("table-layout"), ["examples.json", "placement.json", "shapes.json", "sizes.json"])
        XCTAssertEqual(try Vectors.json("table-layout/examples.json")["examples"]?.array?.count, 4)
    }
}
