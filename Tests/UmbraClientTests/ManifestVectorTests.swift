// The manifest vectors (`vectors/manifest/`), beyond the plan's list and read by the port all the same (the calls
// vectors are computed from these manifests): each manifest's derived values, single entries, where the spend file is
// read from, the date map's starts, a group's halves, the nullifier records, what a wallet reads again since its copy,
// and the manifests a client refuses. The same assertions as UmbraDB's
// `test/private-sync/tables/manifest-vectors.test.ts`, case by case.

import UmbraClient
import XCTest

final class ManifestVectorTests: XCTestCase {
    private let modules: [String: SyncModule] = [
        "shielded-mainnet.json": .shielded, "shielded-50-million.json": .shielded, "shielded-table-0-ahead.json": .shielded, "dust-mainnet.json": .dust,
    ]

    func testTheManifestsReadAndWrittenAgain() throws {
        for (file, module) in modules {
            let text = try Vectors.text("manifest/\(file)")
            let m = try parseManifest(module, text)
            // The vector files are written indented; the canonical text is the same value, compact.
            XCTAssertEqual(try JSON.value(try writeManifest(m)), try JSON.value(text), file)
            XCTAssertEqual(try parseManifest(module, try writeManifest(m)), m, file)
        }
    }

    func testDerivedEachManifestsFilesTablesGroupsAndMasks() throws {
        let v = try Vectors.json("manifest/derived.json")
        let manifests = try XCTUnwrap(v["manifests"]?.array)
        XCTAssertEqual(manifests.count, 4)
        for entry in manifests {
            let file = entry["manifest"]!.string!
            let m = try vectorManifest(SyncModule(rawValue: entry["module"]!.string!)!, file)
            let names = entry["names"]!.array!
            XCTAssertEqual(names.map { $0["name"]!.string! }, m.presentNames, file)
            for n in names {
                let name = n["name"]!.string!
                let what = "\(file) \(name)"
                let d = try describeName(m.module, name)
                if d.fileBytes != nil {
                    assertSameJSON(j(["entries": j(try m.fileEntries(name)), "bytes": j(try m.fileLength(name))]), n["file"]!, what)
                } else if d.chunkEntries != nil {
                    let s = try m.spendChunks()
                    assertSameJSON(j(["entries": j(s.entries), "chunks": j(s.chunks), "fullChunks": j(s.fullChunks), "openEntries": j(s.openEntries),
                                      "indexBytes": j(s.indexBytes)]), n["file"]!, what)
                } else {
                    assertSameJSON(j(["entries": j(try m.fileEntries(name))]), n["file"]!, what)
                }
                if d.tree != nil {
                    let g = try m.groupsOf(name)
                    assertSameJSON(j(["treeSize": j(g.treeSize), "groups": j(g.groups), "fullGroups": j(g.fullGroups), "openGroup": g.openGroup.map(j) ?? .null]),
                                   n["groups"]!, what)
                } else {
                    XCTAssertNil(n["groups"], what)
                }
                if try tableOfName(d) == nil {
                    XCTAssertNil(n["table"], what)
                    continue
                }
                let t = try m.tablesOf(name)
                let ks = Array(0..<t.tables)
                let s = try m.setupInputs(name, table: 0)
                let call = try m.callOf(name)
                assertSameJSON(j([
                    "tables": j(t.tables), "rows": j(t.rows), "cols": j(t.cols), "records": j(t.records), "cellsPerRecord": j(t.geometry.cellsPerRecord),
                    "blocksPerRecord": j(t.geometry.blocksPerRecord), "recordsPerRow": j(t.geometry.recordsPerRow), "recordsPerBlock": j(t.recordsPerBlock),
                    "recordsPerTable": j(try ks.map { try m.recordsIn(name, table: $0) }),
                    "blocksHoldingRecords": j(try ks.map { try m.blocksHolding(name, table: $0) }),
                    "call": j(["tables": j(call.tables), "requestsPerTable": j(call.requestsPerTable), "requests": j(call.requests)]),
                    "setup": j(["profile": j(s.profile.name), "rows": j(s.rows), "seedHex": j(Bytes.hex(s.seed)), "snapshotHex": j(Bytes.hex(s.snapshot))]),
                ]), n["table"]!, what)
            }
            XCTAssertEqual(try m.masksToDownload().map(\.route), entry["masks"]!.array!.map { $0.string! }, file)
            if m.module == .shielded {
                XCTAssertEqual(try m.nullifierReadMasks().map(\.route), entry["nullifierReadMasks"]!.array!.map { $0.string! }, file)
            } else {
                XCTAssertNil(entry["nullifierReadMasks"], file)
            }
            // Every table of a name lists every block the route serves, 0 to cols / ring − 1.
            let routes = (entry["masks"]!.array! + (entry["nullifierReadMasks"]?.array ?? [])).map { $0.string! }
            for n in names where n["table"] != nil {
                let table = n["table"]!
                for k in 0..<table["tables"]!.int! where table["records"]!.int! > 0 {
                    let blocks = routes.filter { $0.split(separator: "/")[2] == n["name"]!.string! && Int($0.split(separator: "/")[3]) == k }
                        .map { Int($0.split(separator: "/")[4])! }
                    XCTAssertEqual(blocks, Array(0..<(table["cols"]!.int! / m.profile.ring)), "\(file) \(n["name"]!.string!) table \(k)")
                }
            }
        }
        let ahead = try XCTUnwrap(manifests.first { $0["manifest"]?.string == "shielded-table-0-ahead.json" })
        XCTAssertEqual(ints(ahead["names"]![0]!["table"]!["blocksHoldingRecords"]), [20, 19, 19])
        XCTAssertEqual(ahead["masks"]!.array!.filter { $0.string!.contains("/commitments/") }.count, 60)
    }

    func testDerivedEntriesTheSpendFileAndTheDateMapsStarts() throws {
        let v = try Vectors.json("manifest/derived.json")
        for r in try XCTUnwrap(v["entryRanges"]?.array) {
            let file = r["manifest"]!.string!
            let m = try vectorManifest(modules[file]!, file)
            XCTAssertEqual(j(try m.entryRange(r["name"]!.string!, entry: r["entry"]!.int!)), r["bytes"]!, r.compactText)
        }
        let spend = try XCTUnwrap(v["spendEntries"])
        let dust = try vectorManifest(.dust, spend["manifest"]!.string!)
        for e in try XCTUnwrap(spend["entries"]?.array) {
            let s = try dust.spendEntry(e["entry"]!.int!)
            assertSameJSON(j(["entry": j(s.entry), "chunk": j(s.chunk), "indexBytes": j(s.indexBytes), "skip": j(s.skip)]), e, e.compactText)
        }
        let dates = try XCTUnwrap(v["datePointers"])
        let t0 = dates["t0"]!.int!
        let pairs = dates["pairs"]!.array!.map(ints)
        for c in try XCTUnwrap(dates["cases"]?.array) {
            let start = try dateStart(t0: t0, pairs: pairs, date: c["date"]!.int!, stepBackDays: c["stepBackDays"]!.int!)
            assertSameJSON(j(["date": c["date"]!, "stepBackDays": c["stepBackDays"]!, "day": j(start.day), "positions": j(start.positions)]), c, c.compactText)
        }
        let empty = dates["empty"]!
        let start = try dateStart(t0: t0, pairs: [], date: empty["date"]!.int!, stepBackDays: empty["stepBackDays"]!.int!)
        assertSameJSON(j(["date": empty["date"]!, "stepBackDays": empty["stepBackDays"]!, "day": j(start.day), "positions": j(start.positions)]), empty, "no pair")
    }

    func testDerivedAGroupsHalves() throws {
        let halves = try XCTUnwrap(try Vectors.json("manifest/derived.json")["groupHalves"])
        let leafBlocks = try XCTUnwrap(halves["leafBlocks"]?.array)
        XCTAssertGreaterThanOrEqual(leafBlocks.count, 5)
        for v in leafBlocks {
            let file = v["manifest"]!.string!
            let p = try vectorManifest(modules[file]!, file).pathOf(v["name"]!.string!, position: v["position"]!.int!)
            assertSameJSON(j(["manifest": v["manifest"]!, "name": v["name"]!, "position": v["position"]!, "group": j(p.group), "offset": j(p.offset),
                              "table": j(p.place.table), "blocks": j([p.place.firstBlock, p.place.lastBlock]), "leafBlock": j(p.leafBlock)]), v, v.compactText)
        }
        let newLeaves = try XCTUnwrap(halves["newLeaves"]?.array)
        XCTAssertGreaterThanOrEqual(newLeaves.count, 8)
        for v in newLeaves {
            let file = v["manifest"]!.string!
            let leaves = ints(v["leaves"])
            XCTAssertEqual(try vectorManifest(modules[file]!, file).blocksOfLeaves(v["name"]!.string!, leaves[0]..<leaves[1]).map(\.route),
                           v["masks"]!.array!.map { $0.string! }, v.compactText)
        }
    }

    func testDerivedNullifierRecords() throws {
        let records = try XCTUnwrap(try Vectors.json("manifest/derived.json")["nullifierRecords"])
        for r in try XCTUnwrap(records["records"]?.array) {
            let nullifier = try Bytes.fromHex(r["nullifierHex"]!.string!)
            XCTAssertEqual(Bytes.hex(try nullifierEntry(nullifier)), r["entryHex"]?.string)
            XCTAssertEqual(Bytes.hex(try nullifierRecord(nullifier, height: UInt32(r["height"]!.int!), transactionIndex: UInt32(r["transactionIndex"]!.int!))),
                           r["recordHex"]?.string)
        }
        let reads = try XCTUnwrap(records["reads"]?.array)
        XCTAssertTrue(reads.contains { $0["found"]?.isNull == true })
        XCTAssertEqual(reads.filter { $0["recordHex"]!.string!.count == 2 * NullifierRecordLayout.cellsBytes }.map { $0["refused"]?.bool == true }, [false, true])
        for r in reads {
            let (record, nullifier) = (try Bytes.fromHex(r["recordHex"]!.string!), try Bytes.fromHex(r["nullifierHex"]!.string!))
            if r["refused"]?.bool == true {
                XCTAssertThrowsError(try readNullifierRecord(record, nullifier: nullifier), r.compactText)
            } else {
                let found = try readNullifierRecord(record, nullifier: nullifier)
                assertSameJSON(found.map { j(["height": j(Int($0.height)), "transactionIndex": j(Int($0.transactionIndex))]) } ?? .null, r["found"]!, r.compactText)
            }
        }
    }

    /// `changesSince`'s answer as `JSON.stringify` writes the TypeScript's.
    private func json(_ c: Changes) -> JSONValue {
        func part(_ p: MaskPart) -> JSONValue { j(["name": j(p.name), "table": j(p.table), "block": j(p.block), "route": j(p.route)]) }
        func file(_ f: FileRead) -> JSONValue {
            switch f {
            case let .entries(entries, bytes, ifMatch):
                return j(["kind": j("entries"), "entries": .array(entries.map(j)), "bytes": .array(bytes.map(j)), "ifMatch": j(ifMatch)])
            case let .chunks(from, chunk, indexBytes, skip, ifMatch):
                return j(["kind": j("chunks"), "from": j(from), "chunk": j(chunk), "indexBytes": j(indexBytes), "skip": j(skip), "ifMatch": j(ifMatch)])
            case let .whole(ifMatch):
                return j(["kind": j("whole"), "ifMatch": j(ifMatch)])
            }
        }
        var top: [(String, JSONValue)] = []
        if let restart = c.restart { top.append(("restart", j(restart.rawValue))) }
        top.append(("dropped", .array(c.dropped.map(j))))
        top.append(("names", .array(c.names.map { n in
            var members: [(String, JSONValue)] = [("name", j(n.name)), ("why", j(n.why.rawValue))]
            if let f = n.file { members.append(("file", file(f))) }
            members.append(("masks", .array(n.masks.map(part))))
            return .object(members)
        })))
        return .object(top)
    }

    /// The masks a wallet holds after it applies `changesSince(copy, now)` to those it downloaded at `copy`.
    private func heldAfter(_ copy: Manifest, _ now: Manifest) throws -> Set<String> {
        let c = try changesSince(copy: copy, now: now)
        var held: [String: Set<String>] = [:]
        let key = { (p: MaskPart) in "\(p.name)/\(p.table)/\(p.block)" }
        if c.restart == nil { for p in try copy.masksToDownload() { held[p.name, default: []].insert(key(p)) } }
        for name in c.dropped { held[name] = nil }
        for n in c.names {
            if n.why != .updated { held[n.name] = [] }
            for p in n.masks { held[n.name, default: []].insert(key(p)) }
        }
        return held.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    }

    func testChangesWhatAWalletReadsAgain() throws {
        let cases = try XCTUnwrap(try Vectors.json("manifest/changes.json")["cases"]?.array)
        XCTAssertGreaterThanOrEqual(cases.count, 15)
        for c in cases {
            let what = c["name"]!.string!
            let module = SyncModule(rawValue: c["module"]!.string!)!
            let copy = try parseManifest(module, c["copy"]!.string!)
            let now = try parseManifest(module, c["now"]!.string!)
            XCTAssertEqual(try writeManifest(copy), c["copy"]?.string, what)
            XCTAssertEqual(try writeManifest(now), c["now"]?.string, what)
            assertSameJSON(json(try changesSince(copy: copy, now: now)), c["expect"]!, what)
            // Whatever was recorded, a wallet that applies it ends with the masks a fresh wallet downloads.
            XCTAssertEqual(try heldAfter(copy, now), Set(try now.masksToDownload().map { "\($0.name)/\($0.table)/\($0.block)" }), what)
        }
    }

    func testRefusalsEachManifestIsRefusedTheProblemNamedInItsField() throws {
        let cases = try XCTUnwrap(try Vectors.json("manifest/refusals.json")["cases"]?.array)
        XCTAssertGreaterThanOrEqual(cases.count, 20)
        for c in cases {
            let why = c["why"]!.string!
            let field = c["field"]!.string!
            do {
                _ = try parseManifest(SyncModule(rawValue: c["module"]!.string!)!, c["manifest"]!.string!)
                XCTFail("\(why): accepted")
            } catch let error as ManifestError {
                XCTAssertTrue(error.issues.contains { $0.contains(field) }, "\(why): \(error)")
            }
        }
    }

    /// `vectors/dust-generations/era.json`: a test chain whose ledger changes from 8 to 9 at height 10; per height, not
    /// ready before the fork, then the Dust manifest of the era, which a wallet reads and writes again byte for byte.
    func testTheDustEraVector() throws {
        let v = try Vectors.json("dust-generations/era.json")
        XCTAssertEqual(v["profile"]?.string, small.name)
        let era = try XCTUnwrap(v["eraFirstHeight"]?.int)
        let heights = try XCTUnwrap(v["heights"]?.array)
        XCTAssertEqual(heights.map { $0["notReady"]?.bool == true ? "not-ready" : String($0["height"]!.int!) },
                       ["not-ready", "not-ready", "not-ready", "10", "11", "12", "13"])
        var before: Manifest?
        for h in heights {
            if h["notReady"]?.bool == true {
                XCTAssertLessThan(h["height"]!.int!, era)
                continue
            }
            let text = h["manifest"]!.string!
            let m = try parseManifest(.dust, text, profiles: [small])
            XCTAssertEqual([m.height, m.eraFirstHeight], [h["height"]!.int!, era])
            XCTAssertGreaterThanOrEqual(m.oldestHeight, era)
            XCTAssertEqual(try writeManifest(m, profiles: [small]), text)
            if let before { XCTAssertNil(try changesSince(copy: before, now: m).restart, "one era from \(era) on") }
            before = m
        }
    }

    func testTheWorkedExamples() throws {
        let v = try Vectors.json("manifest/examples.json")
        let examples = try XCTUnwrap(v["examples"]?.array)
        XCTAssertEqual(examples.count, 4)
        for example in examples {
            let file = example["manifest"]!.string!
            let m = try vectorManifest(SyncModule(rawValue: example["module"]!.string!)!, file)
            for (key, x) in example.members! where x.members != nil && x["expect"] != nil {
                let name = key
                let expect = x["expect"]!
                let t = try m.tablesOf(name)
                let isGroup = t.layout == .groups
                let at = x["position"]?.int ?? x["key"]?.int ?? x["index"]?.int ?? x["entry"]?.int
                let position = try XCTUnwrap(at, "\(file) \(key): \(x.compactText)")
                let recordKey = isGroup ? position / groupSize : position
                let place = try m.placeKey(name, key: recordKey)
                var computed: [String: JSONValue] = [
                    "tables": j(t.tables), "rows": j(t.rows), "table": j(place.table), "index": j(place.index), "unit": j(place.unit), "row": j(place.row),
                    "slot": j(place.slot), "columns": j([place.firstColumn, place.lastColumn]), "blocks": j([place.firstBlock, place.lastBlock]),
                    "blocksHoldingRecords": j(try m.blocksHolding(name, table: place.table)),
                    "requestsPerTable": j(try m.profile.requestsPerTable(tables: t.tables)),
                    "cellsOneTable": j(t.records * t.geometry.cellsPerRecord),
                ]
                if isGroup {
                    let p = try m.pathOf(name, position: position)
                    computed["group"] = j(p.group)
                    computed["offset"] = j(p.offset)
                    computed["fileEntries"] = j(p.fileEntries)
                    computed["open"] = j(p.open)
                    computed["openGroup"] = p.openGroup.map(j) ?? .null
                    computed["leafBlock"] = j(p.leafBlock)
                    computed["leafBytes"] = j(p.leafBytes)
                } else if try describeName(m.module, name).fileBytes != nil {
                    computed["entryBytes"] = j(try m.entryRange(name, entry: position))
                }
                // Each field the example records equals the derivation's.
                for (field, value) in expect.members! {
                    guard let mine = computed[field] else { XCTFail("\(file) \(key): no derivation of \(field)"); continue }
                    assertSameJSON(mine, value, "\(file) \(key) \(field)")
                }
            }
        }
        for s in try XCTUnwrap(v["mainnetShapes"]?["shapes"]?.array) {
            let module = SyncModule(rawValue: s["module"]!.string!)!
            let file = module == .shielded ? "shielded-mainnet.json" : "dust-mainnet.json"
            let m = try vectorManifest(module, file)
            let name = s["name"]!.string!
            let t = try m.tablesOf(name)
            let a = try m.profile.tablesFor(recordBytes: t.recordBytes, records: t.records)
            assertSameJSON(j(["module": s["module"]!, "name": s["name"]!, "tables": j(a.tables), "rows": j(a.rows), "cols": j(a.cols)]), s, s.compactText)
        }
    }
}
