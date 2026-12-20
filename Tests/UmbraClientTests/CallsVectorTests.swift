// The calls vectors (`vectors/calls/`): the layouts of full and short calls, the plans of read sets, the masks a wallet
// downloads, every refusal as JSON, and the HTTP exchanges of the calls, the masks route and every refusal. The JSON
// vectors are computed again here from the Swift library and compared whole, then checked against the profile's
// formulas written out in the test, as UmbraDB's `test/private-sync/call-vectors.test.ts` does. Each refusal is
// answered again by a stand-in of the server's route handlers built from the library's refusal functions (the order of
// `resolveHeight`, the name, table and block checks, the body's length), and the answer's status, headers and body are
// compared with the vector's; the wallet's reading of each refusal is checked too.

import UmbraClient
import XCTest

/// mulberry32 as `plans.json`'s description states it.
struct Mulberry32 {
    private var a: UInt32
    init(seed: Int) { a = UInt32(truncatingIfNeeded: seed) }
    mutating func next() -> Double {
        a = a &+ 0x6d2b_79f5
        var t = (a ^ (a >> 15)) &* (a | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}

/// A seeded source in the planner's form: a row ⌊next() × rows⌋.
func seededSource(_ seed: Int) -> RandomSource {
    var generator = Mulberry32(seed: seed)
    return { bound in Int((generator.next() * Double(bound)).rounded(.down)) }
}

/// The figures of `ipir-sp-1` as its formulas give them, written here and not taken from the library.
enum ByHand {
    static func request(_ rows: Int) -> Int { 36 + 27_648 + (49 * rows + 7) / 8 }
    static func answer(_ cols: Int) -> Int { 36 + 32 + (22 * cols + 7) / 8 }
    static func perTable(_ tables: Int) -> Int { (32 + tables - 1) / tables }
    /// [start, end) of each of `counts` requests (or answers) of `size` bytes, end to end in table order.
    static func ranges(_ counts: [Int], _ size: Int) -> [[Int]] { (0..<counts.reduce(0, +)).map { [$0 * size, ($0 + 1) * size] } }
}

/// The vector manifests the calls vectors are computed from (`vectors/manifest/`).
func vectorManifest(_ module: SyncModule, _ file: String) throws -> Manifest {
    try parseManifest(module, try Vectors.text("manifest/\(file)"))
}

let callManifests: [(file: String, module: SyncModule)] = [
    ("shielded-mainnet.json", .shielded), ("dust-mainnet.json", .dust), ("shielded-50-million.json", .shielded),
]

/// The small test profile `tiny` (ring 16, 8 requests a call) of the HTTP exchanges.
let tiny = Profile(name: "tiny", ring: 16, cellBytes: 2, maxRows: 64, maxCells: 1 << 12, callRequests: 8, headerBytes: 4, keyBytes: 64,
                   queryBits: 9, answerBits: 5, answerDigestBytes: 4, maskBits: 10, packingBytes: 1000)
let tinyGenesis = String(repeating: "9a", count: 32)

/// A `tiny` manifest, as UmbraDB's `test/private-sync/tables/tiny.ts` writes it, read by the parser.
func tinyManifest(_ module: SyncModule, height: Int, oldest: Int, names: String) throws -> Manifest {
    let dust = module == .dust
        ? #","eraFirstHeight":50,"parameters":{"nightDustRatio":"5000000000","generationDecayRate":"8267","dustGracePeriodSeconds":"10800"}"#
        : ""
    let text = #"{"format":1,"genesis":"\#(tinyGenesis)","height":\#(height),"blockHash":"\#(String(repeating: "b1", count: 32))","#
        + #""blockTime":"2026-11-24T12:00:00Z","oldestHeight":\#(oldest),"globalTtl":3600\#(dust),"#
        + #""profile":{"name":"tiny","ring":16,"cellBytes":2,"maxRows":64,"maxCells":4096,"callRequests":8},\#(names)}"#
    return try parseManifest(module, text, profiles: [tiny])
}

func tinyShielded(height: Int = 100, oldest: Int = 81, entries: Int = 10, tables: Int = 1) throws -> Manifest {
    try tinyManifest(.shielded, height: height, oldest: oldest, names: #""commitments":{"fileBytes":36,"tableBytes":98,"entries":\#(entries),"#
        + #""tables":\#(tables),"rows":16,"cols":64,"etag":"\#(String(repeating: "c0", count: 32))"}"#)
}

func tinyDust(height: Int = 100, oldest: Int = 81) throws -> Manifest {
    try tinyManifest(.dust, height: height, oldest: oldest, names: #""first-coins":{"fileBytes":4,"tableBytes":64,"entries":10,"tables":1,"#
        + #""rows":16,"cols":32,"changed":[[\#(height),\#(height)]],"etag":"\#(String(repeating: "d0", count: 32))"}"#)
}

/// `manifest` at another height of a window from `oldest`, as UmbraDB's test `windowOf` makes it.
func atHeight(_ manifest: Manifest, _ height: Int, oldest: Int) -> Manifest {
    var names = manifest.names
    for (name, entry) in names where entry.changed != nil {
        names[name]!.changed = entry.changed!.map { $0.map { Swift.min($0, height) } }
    }
    return Manifest(module: manifest.module, format: manifest.format, genesis: manifest.genesis, height: height, blockHash: manifest.blockHash,
                    blockTime: manifest.blockTime, oldestHeight: oldest, globalTtl: manifest.globalTtl, eraFirstHeight: manifest.eraFirstHeight,
                    parameters: manifest.parameters, profile: manifest.profile, names: names)
}

/// A stand-in of the server's query and masks route handlers, from the library's refusal functions, for a body of zero
/// bytes or of the stand-in scheme's requests (magic `STNQ`); it answers only what a refusal or the lengths decide.
struct RouteStandIn {
    let state: ServedState

    struct Answer {
        let status: Int
        let headers: [String: String]
        let body: JSONValue?
    }

    private func refused(_ r: RouteRefusal) -> Answer {
        var headers = ["content-type": "application/json; charset=utf-8"]
        headers.merge(r.headers) { $1 }
        let body = r.body?.json ?? j(["error": j(["code": j(r.code.rawValue), "message": j(r.message)])])
        return Answer(status: r.status, headers: headers, body: body)
    }

    /// The answer to `method path` with `body`.
    func answer(method: String, path: String, body: [UInt8]) throws -> Answer {
        let (route, query) = path.firstIndex(of: "?").map { (String(path[..<$0]), String(path[path.index(after: $0)...])) } ?? (path, "")
        var parameters: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            parameters[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
        }
        let parts = route.split(separator: "/").map(String.init)
        guard "/\(parts[0])" == state.prefix else { throw Failure("\(path) is not under \(state.prefix)") }
        guard let height = Int(parts[1]) else { throw Failure("no height in \(path)") }
        guard let genesis = parameters["genesis"] else {
            // The core refuses a request without its required parameter before the route runs.
            return Answer(status: 400, headers: ["content-type": "application/json; charset=utf-8"],
                          body: j(["error": j(["code": j("invalid-request"), "message": j("input/genesis: Invalid input: expected string, received undefined")])]))
        }
        let manifest: Manifest
        do {
            manifest = try resolveHeight(state, height: height, genesis: genesis)
        } catch let error as RouteRefused {
            return refused(error.refusal)
        }
        let name = parts[3]
        if !manifest.queryNames.contains(name) { return refused(notFound(state, .name)) }
        if parts[2] == "masks" {
            let t = try manifest.tablesOf(name)
            if Int(parts[4])! >= t.tables { return refused(notFound(state, .table)) }
            if Int(parts[5])! >= t.cols / manifest.profile.ring { return refused(notFound(state, .block)) }
            return Answer(status: 200, headers: ["content-type": octetStream], body: nil)
        }
        let counts = try parameters["counts"].map { text in try XCTUnwrap(RouteInput.counts(text)) }
        let split: SplitCall
        do {
            split = try manifest.splitCall(name, body: body, counts: counts)
        } catch is CallLengthError {
            return refused(try badCall(state, layout: manifest.callLayout(name)))
        } catch is CallCountsError {
            return refused(try badCall(state, layout: manifest.callLayout(name)))
        }
        // The stand-in scheme answers only its own requests.
        for (k, requests) in split.tables.enumerated() where split.layout.counts[k] > 0 {
            for i in 0..<split.layout.counts[k] where Array(requests[(i * split.layout.requestBytes)..<(i * split.layout.requestBytes + 4)]) != Bytes.ascii("STNQ") {
                return refused(try badCall(state))
            }
        }
        return Answer(status: 200, headers: ["content-type": octetStream], body: nil)
    }
}

final class CallsVectorTests: XCTestCase {
    func testLayouts() throws {
        let committed = try Vectors.json("calls/layouts.json")
        let layouts = try XCTUnwrap(committed["layouts"]?.array)
        XCTAssertEqual(layouts.count, callManifests.count)
        for (entry, (file, module)) in zip(layouts, callManifests) {
            let m = try vectorManifest(module, file)
            XCTAssertEqual(entry["module"]?.string, module.rawValue)
            XCTAssertEqual(entry["manifest"]?.string, file)
            XCTAssertEqual(entry["height"]?.int, m.height)
            let names = try XCTUnwrap(entry["names"]?.array)
            XCTAssertEqual(names.compactMap { $0["name"]?.string }, m.queryNames)
            for (v, name) in zip(names, m.queryNames) {
                let l = try m.callLayout(name)
                func ranges(_ layout: CallLayout, answers: Bool) throws -> JSONValue {
                    .array(try layout.counts.enumerated().flatMap { k, count in
                        try (0..<count).map { j(answers ? try layout.answerRange(table: k, $0) : try layout.requestRange(table: k, $0)) }
                    })
                }
                let last = (0..<l.tables).map { $0 == l.tables - 1 ? 1 : 0 }
                let half = (l.requestsPerTable + 1) / 2
                let firstAndLast = l.tables == 1 ? [half] : last.enumerated().map { $0.offset == 0 ? half : $0.element }
                let shortCalls = try [last, firstAndLast].map { counts -> JSONValue in
                    let s = try m.callLayout(name, counts: counts)
                    return j(["counts": j(s.countsParameter!), "requests": j(s.requests), "bodyBytes": j(s.bodyBytes),
                              "answerBodyBytes": j(s.answerBodyBytes), "requestRanges": try ranges(s, answers: false),
                              "answerRanges": try ranges(s, answers: true)])
                }
                let computed = j([
                    "name": j(name), "tables": j(l.tables), "requestsPerTable": j(l.requestsPerTable), "requests": j(l.requests), "rows": j(l.rows),
                    "cols": j(l.cols), "requestBytes": j(l.requestBytes), "answerBytes": j(l.answerBytes), "bodyBytes": j(l.bodyBytes),
                    "answerBodyBytes": j(l.answerBodyBytes), "requestRanges": try ranges(l, answers: false), "answerRanges": try ranges(l, answers: true),
                    "shortCalls": .array(shortCalls),
                ])
                assertSameJSON(computed, v, "\(file) \(name)")

                // Read as a client: every figure is the formulas'.
                let entry = m.names[name]!
                let (tables, rows, cols) = (entry.tables!, entry.rows!, entry.cols!)
                let r = ByHand.perTable(tables)
                let (request, answer) = (ByHand.request(rows), ByHand.answer(cols))
                let full = Array(repeating: r, count: tables)
                XCTAssertEqual([v["tables"], v["requestsPerTable"], v["requests"], v["rows"], v["cols"]].map { $0?.int }, [tables, r, tables * r, rows, cols])
                XCTAssertEqual([v["requestBytes"], v["answerBytes"], v["bodyBytes"], v["answerBodyBytes"]].map { $0?.int },
                               [request, answer, tables * r * request, tables * r * answer])
                XCTAssertEqual(v["requestRanges"]?.array?.map(ints), ByHand.ranges(full, request))
                XCTAssertEqual(v["answerRanges"]?.array?.map(ints), ByHand.ranges(full, answer))
                for short in try XCTUnwrap(v["shortCalls"]?.array) {
                    let counts = try XCTUnwrap(RouteInput.counts(short["counts"]!.string!))
                    let sum = counts.reduce(0, +)
                    XCTAssertTrue(counts.count == tables && counts.allSatisfy { $0 >= 0 && $0 <= r } && sum > 0)
                    XCTAssertEqual([short["requests"], short["bodyBytes"], short["answerBodyBytes"]].map { $0?.int }, [sum, sum * request, sum * answer])
                    XCTAssertEqual(short["requestRanges"]?.array?.map(ints), ByHand.ranges(counts, request))
                    XCTAssertEqual(short["answerRanges"]?.array?.map(ints), ByHand.ranges(counts, answer))
                }
            }
        }
    }

    func testPlans() throws {
        let committed = try Vectors.json("calls/plans.json")
        let cases = try XCTUnwrap(committed["cases"]?.array)
        // The cases as UmbraDB's test makes them: per call kind, manifest and name, four read sets; full calls seeded 1, 2, ….
        var expected: [(SyncModule, String, String, CallChoice, Int?, [RowRead])] = []
        var seed = 1
        for call in [CallChoice.full, .short] {
            for (file, module) in callManifests {
                let m = try vectorManifest(module, file)
                for name in m.queryNames {
                    let l = try m.callLayout(name)
                    let readSets: [[RowRead]] = [
                        [], [RowRead(table: l.tables - 1, row: l.rows - 1)],
                        (0...l.requestsPerTable).map { RowRead(table: 0, row: 2 * $0) },
                        (0..<(2 * l.tables)).map { RowRead(table: $0 % l.tables, row: 100 + $0) },
                    ]
                    for reads in readSets {
                        expected.append((module, file, name, call, call == .full ? seed : nil, reads))
                        if call == .full { seed += 1 }
                    }
                }
            }
        }
        XCTAssertEqual(cases.count, expected.count)
        for (c, (module, file, name, call, seed, reads)) in zip(cases, expected) {
            let what = "\(file) \(name) \(call.rawValue) \(c["reads"]!.compactText)"
            XCTAssertEqual(c["module"]?.string, module.rawValue)
            XCTAssertEqual(c["manifest"]?.string, file)
            XCTAssertEqual(c["name"]?.string, name)
            XCTAssertEqual(c["call"]?.string, call.rawValue)
            XCTAssertEqual(c["seed"]?.int, seed)
            XCTAssertEqual(c["reads"]?.array?.map(ints), reads.map { [$0.table, $0.row] })
            let m = try vectorManifest(module, file)
            let plans = try m.planCalls(name, reads: reads, call: call, random: seededSource(seed ?? 0))
            let computed = JSONValue.array(plans.map { plan in
                let share = { (k: Int) in plan.requests.filter { $0.table == k } }
                var members: [(String, JSONValue)] = []
                if let counts = plan.layout.countsParameter { members.append(("counts", j(counts))) }
                members.append(("rows", .array((0..<plan.layout.tables).map { j(share($0).map(\.row)) })))
                members.append(("real", j((0..<plan.layout.tables).map { share($0).filter(\.real).count })))
                return .object(members)
            })
            assertSameJSON(computed, c["calls"]!, what)

            // The calls planned again from the description's rules alone, without the library's planner.
            let l = try m.callLayout(name)
            let calls = try XCTUnwrap(c["calls"]?.array)
            if call == .short && reads.isEmpty { XCTAssertTrue(calls.isEmpty) }
            for planned in calls {
                let lengths = planned["rows"]!.array!.map { $0.array!.count }
                if call == .full {
                    XCTAssertEqual(lengths, Array(repeating: l.requestsPerTable, count: l.tables))
                } else {
                    XCTAssertEqual(ints(planned["real"]), lengths)
                    XCTAssertTrue(lengths.allSatisfy { $0 <= l.requestsPerTable } && lengths.contains { $0 > 0 })
                    XCTAssertEqual(planned["counts"]?.string, lengths.allSatisfy { $0 == l.requestsPerTable } ? nil : lengths.map(String.init).joined(separator: ","))
                }
                XCTAssertTrue(planned["rows"]!.array!.flatMap(ints).allSatisfy { $0 >= 0 && $0 < l.rows })
            }
            let entry = m.names[name]!
            let (tables, rows, r) = (entry.tables!, entry.rows!, ByHand.perTable(entry.tables!))
            var wanted = Array(repeating: [Int](), count: tables)
            for read in reads where !wanted[read.table].contains(read.row) { wanted[read.table].append(read.row) }
            let needed = wanted.map { ($0.count + r - 1) / r }.max() ?? 0
            var next = Mulberry32(seed: seed ?? 0)
            let again = JSONValue.array((0..<(call == .full ? Swift.max(1, needed) : needed)).map { index in
                let own = wanted.map { Array($0.dropFirst(index * r).prefix(r)) }
                let byTable = own.map { list in call == .full ? list + (0..<(r - list.count)).map { _ in Int((next.next() * Double(rows)).rounded(.down)) } : list }
                let counts = own.map(\.count)
                var members: [(String, JSONValue)] = []
                if call == .short && !counts.allSatisfy({ $0 == r }) { members.append(("counts", j(counts.map(String.init).joined(separator: ",")))) }
                members.append(("rows", .array(byTable.map(j))))
                members.append(("real", j(counts)))
                return .object(members)
            })
            assertSameJSON(again, c["calls"]!, "\(what), planned by hand")
        }
    }

    func testMasks() throws {
        let committed = try Vectors.json("calls/masks.json")
        let masks = try XCTUnwrap(committed["masks"]?.array)
        XCTAssertEqual(masks.count, callManifests.count)
        for (v, (file, module)) in zip(masks, callManifests) {
            let m = try vectorManifest(module, file)
            let computed = j([
                "module": j(module.rawValue), "manifest": j(file), "height": j(m.height), "blockBytes": j(m.profile.blockMasksBytes),
                "sync": .array(try m.masksToDownload().map { j($0.route) }),
                "history": .array(m.names["nullifiers"] == nil ? [] : try m.nullifierReadMasks().map { j($0.route) }),
            ])
            assertSameJSON(computed, v, file)
            let sync = v["sync"]!.array!.map { $0.string! }
            let history = v["history"]!.array!.map { $0.string! }
            for route in sync + history {
                let parts = route.split(separator: "/").map(String.init)
                XCTAssertEqual(Int(parts[0]), m.height)
                XCTAssertEqual(parts[1], "masks")
                let entry = try XCTUnwrap(m.names[parts[2]])
                XCTAssertLessThan(Int(parts[3])!, entry.tables!)
                XCTAssertLessThan(Int(parts[4])!, entry.cols! / m.profile.ring)
            }
            XCTAssertEqual(Set(sync).count, sync.count)
            XCTAssertTrue(history.allSatisfy { $0.split(separator: "/")[2] == "nullifiers" })
        }
        XCTAssertEqual(masks.map { [$0["sync"]!.array!.count, $0["history"]!.array!.count] }, [[3, 1], [5, 0], [76, 23]])
    }

    func testRefusals() throws {
        let committed = try Vectors.json("calls/refusals.json")
        let cases = try XCTUnwrap(committed["cases"]?.array)
        let shielded = try vectorManifest(.shielded, "shielded-mainnet.json")
        let dust = try vectorManifest(.dust, "dust-mainnet.json")
        let genesis = shielded.genesis
        XCTAssertEqual(cases.map { [$0["status"]!.int!.description, $0["body"]!["code"]?.string ?? $0["body"]!["error"]!["code"]!.string!] }, [
            ["503", "not-ready"], ["503", "not-ready"], ["410", "chain-changed"], ["400", "invalid-request"], ["410", "era-changed"],
            ["410", "height-gone"], ["410", "height-gone"], ["409", "height-ahead"], ["400", "bad-call"], ["400", "bad-call"], ["400", "bad-call"],
            ["400", "bad-call"], ["400", "bad-call"], ["400", "bad-call"], ["404", "not-found"], ["404", "not-found"], ["404", "not-found"],
        ])
        for c in cases {
            let what = c["why"]!.string!
            let module = try XCTUnwrap(SyncModule(rawValue: c["module"]!.string!))
            let window = c["window"]!
            let manifests: [Manifest]
            if window.isNull {
                manifests = []
            } else {
                let (oldest, latest) = (window["oldest"]!.int!, window["latest"]!.int!)
                manifests = (oldest...latest).map { atHeight(module == .shielded ? shielded : dust, $0, oldest: oldest) }
            }
            let state = try servedState(module: module, genesis: genesis, prefix: module == .dust ? "/dust" : "/shielded", manifests: manifests,
                                        eraFirstHeight: c["eraFirstHeight"]?.int)
            let request = c["request"]!
            let answer = try RouteStandIn(state: state).answer(method: request["method"]!.string!, path: request["path"]!.string!,
                                                               body: [UInt8](repeating: 0, count: request["bodyBytes"]!.int!))
            XCTAssertEqual(answer.status, c["status"]!.int, what)
            assertSameJSON(.object(answer.headers.map { ($0.key, j($0.value)) }), c["headers"]!, "\(what): headers")
            assertSameJSON(try XCTUnwrap(answer.body), c["body"]!, "\(what): body")

            // Each body from the case's window, written here: latest the window's newest (null before the first), manifest
            // that height's route, Retry-After 5 and 2 by default.
            let body = c["body"]!
            guard let code = body["code"]?.string else {
                XCTAssertEqual(body.keys, ["error"])
                continue
            }
            let latest = window.isNull ? nil : window["latest"]!.int
            XCTAssertEqual(body.keys, ["code", "message", "latest", "manifest"])
            XCTAssertEqual(body["latest"]?.int, latest)
            XCTAssertEqual(body["manifest"]?.string, latest.map { "/\(module == .dust ? "dust" : "shielded")/\($0)/manifest" } ?? "/\(module == .dust ? "dust" : "shielded")/manifest")
            let retry = ["not-ready": "5", "height-ahead": "2"][code]
            XCTAssertEqual(c["headers"]!["retry-after"]?.string, retry)
            let rule = refusalRule(try XCTUnwrap(RouteRefusalCode(rawValue: code)))
            XCTAssertEqual(rule.status, c["status"]!.int)
            XCTAssertEqual(rule.header, retry == nil ? nil : "retry-after")

            // The wallet's reading of the answer.
            let read = RouteAnswerError.read(status: c["status"]!.int!, retryAfter: retry, body: Bytes.ascii(body.compactText), what: what)
            XCTAssertEqual(read, .refusal(status: rule.status, code: code, message: body["message"]!.string!, latest: latest,
                                          manifest: body["manifest"]!.string!, retryAfterSeconds: retry.flatMap(Double.init)))
        }
    }

    /// The tiny windows of the exchanges, as UmbraDB's test makes them.
    private func tinyState(_ which: String) throws -> ServedState {
        switch which {
        case "shielded":
            return try servedState(module: .shielded, genesis: tinyGenesis, prefix: "/shielded",
                                   manifests: (0..<20).map { try tinyShielded(height: 81 + $0, oldest: 81) })
        case "split":
            return try servedState(module: .shielded, genesis: tinyGenesis, prefix: "/shielded",
                                   manifests: (0..<20).map { try tinyShielded(height: 81 + $0, oldest: 81, entries: 10, tables: 2) })
        case "dust":
            return try servedState(module: .dust, genesis: tinyGenesis, prefix: "/dust", manifests: (0..<20).map { try tinyDust(height: 81 + $0, oldest: 81) },
                                   eraFirstHeight: 95)
        default:
            return try servedState(module: .shielded, genesis: tinyGenesis, prefix: "/shielded", manifests: [])
        }
    }

    /// The refusal exchanges: each one's state, and what it shows.
    private let refusalExchanges: [(file: String, state: String, status: Int, code: String)] = [
        ("not-ready.txt", "none", 503, "not-ready"), ("height-gone.txt", "shielded", 410, "height-gone"),
        ("height-ahead.txt", "shielded", 409, "height-ahead"), ("era-changed.txt", "dust", 410, "era-changed"),
        ("chain-changed.txt", "shielded", 410, "chain-changed"), ("bad-call.txt", "shielded", 400, "bad-call"),
        ("not-found.txt", "shielded", 404, "not-found"),
    ]

    func testRefusalExchanges() throws {
        for (file, which, status, code) in refusalExchanges {
            let exchange = try Exchange.read(try Vectors.text("calls/\(file)"))
            XCTAssertTrue(exchange.about.hasPrefix("TEST PROFILE tiny"), file)
            let line = exchange.request.head[0].split(separator: " ").map(String.init)
            XCTAssertEqual(line.count, 3)
            XCTAssertEqual(line[2], "HTTP/1.1")
            if line[0] == "POST" { XCTAssertEqual(exchange.request.header("content-length").flatMap(Int.init), exchange.request.body.count, file) }
            let answer = try RouteStandIn(state: try tinyState(which)).answer(method: line[0], path: line[1], body: exchange.request.body)
            XCTAssertEqual(exchange.response.status, status, file)
            XCTAssertEqual(answer.status, status, file)
            XCTAssertEqual(exchange.response.header("content-type"), "application/json; charset=utf-8", file)
            XCTAssertEqual(exchange.response.header("retry-after"), answer.headers["retry-after"], file)
            let body = try JSON.value(String(decoding: exchange.response.body, as: UTF8.self))
            assertSameJSON(try XCTUnwrap(answer.body), body, file)
            XCTAssertEqual(body.compactText, String(decoding: exchange.response.body, as: UTF8.self), "\(file): the body's text is its compact JSON")
            let read = RouteAnswerError.read(status: status, retryAfter: exchange.response.header("retry-after"), body: exchange.response.body, what: file)
            if code == "not-found" {
                XCTAssertEqual(read, .server(status: 404, code: "not-found", message: "\(file): this module serves no table of that name at this height"))
            } else {
                XCTAssertEqual(read.refusalCode?.rawValue, code, file)
                if case let .refusal(_, _, _, latest, manifest, retry) = read {
                    XCTAssertEqual(latest, code == "not-ready" ? nil : 100, file)
                    XCTAssertEqual(manifest, code == "not-ready" ? "/shielded/manifest" : "/\(which == "dust" ? "dust" : "shielded")/100/manifest", file)
                    XCTAssertEqual(retry, ["not-ready": 5, "height-ahead": 2][code], file)
                }
            }
        }
    }

    func testCallExchanges() throws {
        let manifest = try tinyShielded()
        // call.txt: the full call to commitments at 100, row 3 then 7 dummies drawn with mulberry32 seed 1.
        let call = try Exchange.read(try Vectors.text("calls/call.txt"))
        let l = try manifest.callLayout("commitments")
        XCTAssertEqual([l.requests, l.requestBytes, l.answerBytes, call.request.body.count, call.response.body.count], [8, 86, 48, 688, 384])
        XCTAssertEqual(call.request.head[0], "POST /shielded/100/query/commitments?genesis=\(tinyGenesis) HTTP/1.1")
        XCTAssertEqual(call.request.head[0], "POST /" + ModuleRoutes.query(.shielded, height: 100, name: "commitments", genesis: tinyGenesis) + " HTTP/1.1")
        XCTAssertEqual(call.response.status, 200)
        XCTAssertEqual(call.response.header("content-type"), octetStream)
        let plan = try XCTUnwrap(try manifest.planCalls("commitments", reads: [RowRead(table: 0, row: 3)], call: .full, random: seededSource(1)).first)
        XCTAssertEqual(plan.requests.map(\.row).first, 3)
        for i in 0..<8 {
            let request = Array(call.request.body[try l.requestRange(table: 0, i)])
            let answer = Array(call.response.body[try l.answerRange(table: 0, i)])
            XCTAssertEqual(Array(request[0..<4]), Bytes.ascii("STNQ"))
            XCTAssertEqual(Int(request[4]), plan.requests[i].row, "request \(i)'s row")
            XCTAssertEqual(Array(answer[0..<4]), Bytes.ascii("STNA"))
            XCTAssertEqual(Array(answer[4..<8]), Array(Bytes.sha256(request)[0..<4]))
        }
        let split = try splitAnswers(plan, answer: call.response.body)
        XCTAssertEqual(split.filter(\.real).map(\.row), [3])

        // short-call.txt and short-call-tables.txt: only their requests, in table order, each answered in turn.
        for (file, m, counts, rows) in [("short-call.txt", manifest, [1], [(0, 3)]),
                                        ("short-call-tables.txt", try tinyShielded(entries: 10, tables: 2), [0, 2], [(1, 5), (1, 2)])] {
            let exchange = try Exchange.read(try Vectors.text("calls/\(file)"))
            let s = try m.callLayout("commitments", counts: counts)
            XCTAssertTrue(exchange.request.head[0].contains("&counts=\(counts.map(String.init).joined(separator: ",")) HTTP/1.1"), file)
            XCTAssertEqual(exchange.request.head[0], "POST /" + ModuleRoutes.query(.shielded, height: 100, name: "commitments", genesis: tinyGenesis,
                                                                                  counts: s.countsParameter) + " HTTP/1.1")
            XCTAssertEqual([exchange.request.body.count, exchange.response.body.count], [s.requests * 86, s.requests * 48], file)
            let planned = try XCTUnwrap(try m.planCalls("commitments", reads: rows.map { RowRead(table: $0.0, row: $0.1) }, call: .short).first)
            XCTAssertEqual(planned.layout.counts, counts)
            for (i, (table, row)) in rows.enumerated() {
                let request = Array(exchange.request.body[(i * 86)..<((i + 1) * 86)])
                XCTAssertEqual(Array(request[0..<4]), Bytes.ascii("STNQ"))
                XCTAssertEqual(Int(request[4]), row)
                XCTAssertEqual(try s.requestRange(table: table, i - (table == 0 ? 0 : s.counts[0])), (i * 86)..<((i + 1) * 86))
                let answer = Array(exchange.response.body[(i * 48)..<((i + 1) * 48)])
                XCTAssertEqual(Array(answer[4..<8]), Array(Bytes.sha256(request)[0..<4]))
            }
            XCTAssertEqual(try assembleCall(planned, scheme: StandInScheme()).body, exchange.request.body, "\(file): the body the stand-in scheme builds")
        }
    }

    func testMasksExchanges() throws {
        let whole = try Exchange.read(try Vectors.text("calls/masks.txt"))
        XCTAssertEqual(whole.request.head[0], "GET /" + ModuleRoutes.masks(.shielded, height: 100, name: "commitments", table: 0, block: 2, genesis: tinyGenesis)
                       + " HTTP/1.1")
        let answer = try RouteStandIn(state: try tinyState("shielded")).answer(method: "GET", path: String(whole.request.head[0].split(separator: " ")[1]), body: [])
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(whole.response.status, 200)
        XCTAssertEqual(whole.response.body.count, tiny.blockMasksBytes)
        XCTAssertEqual(whole.response.body.count, 20)
        XCTAssertNil(whole.response.header("etag"))
        XCTAssertEqual(whole.response.header("content-type"), octetStream)
        let range = try Exchange.read(try Vectors.text("calls/masks-range.txt"))
        XCTAssertEqual(range.request.header("range"), ModuleRoutes.range(4..<12))
        XCTAssertEqual(range.response.status, 206)
        XCTAssertEqual(range.response.body, Array(whole.response.body[4..<12]))
    }

    func testTheFolderHoldsTheVectorsTested() throws {
        XCTAssertEqual(try Vectors.files("calls"), [
            "bad-call.txt", "call.txt", "chain-changed.txt", "era-changed.txt", "height-ahead.txt", "height-gone.txt", "layouts.json", "masks-range.txt",
            "masks.json", "masks.txt", "not-found.txt", "not-ready.txt", "plans.json", "refusals.json", "short-call-tables.txt", "short-call.txt",
        ])
    }
}

/// The stand-in scheme of UmbraDB's tests: a request is the magic `STNQ`, the row as a u32 little-endian, then zeros.
struct StandInScheme: RequestScheme {
    struct Request: BuiltRequest {
        let bytes: [UInt8]
    }

    func request(setup: SetupInputs, row: Int) throws -> Request {
        let length = try setup.profile.requestBytes(rows: setup.rows)
        let head = Bytes.ascii("STNQ") + Bytes.littleEndian(UInt64(row), count: 4)
        return Request(bytes: head + [UInt8](repeating: 0, count: length - head.count))
    }
}
