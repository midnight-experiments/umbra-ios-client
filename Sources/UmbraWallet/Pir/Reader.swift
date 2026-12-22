// Reading records by PIR: the masks a wallet downloads of a module's tables, the padding policies, the plan of a call
// (the wallet's rows first, then dummies), and a call to a name at the height of a manifest, decoded through the Rust
// library's `PsClient`. Ported from the web wallet's `src/pir/reader.ts`.
//
// Nothing in a request, in the route or in the list of masks downloaded depends on which records the wallet reads; a
// dummy is built as a request for a row is, so the server sees the count of each table's requests and never which are
// the wallet's.

import Foundation
import PsClient
import UmbraClient

/// How many requests a call sends to each table, for the n rows of it the wallet reads (R is the most a call sends to
/// one table, 32 with one table).
///
/// - `full`: always R. Every call is the size of every other; the server learns nothing from sizes.
/// - `pad8`: 8 when n is 8 or fewer, R otherwise. The server learns only "8 or fewer".
/// - `pad4`: 4, 16 or R, the first that holds n. The server learns only which of the three.
/// - `pow2`: the next power of two, at least 1. The server learns n to within a power of two (1 for none or one row, 2
///   for two, 4 for three or four, …), and cannot tell a table with nothing to read from one with a single row.
/// - `none`: n itself, and no call to a name with nothing to read. The server learns the exact counts, and which names
///   had nothing.
public enum Padding: String, CaseIterable, Sendable {
    case full, pad8, pad4, pow2, none
}

/// The requests a call sends to a table of which the wallet reads `n` rows, under `padding`; never above `r`.
public func paddedCount(_ padding: Padding, _ n: Int, _ r: Int) -> Int {
    switch padding {
    case .full: return r
    case .pad8: return n <= 8 ? Swift.min(8, r) : r
    case .pad4: return n <= 4 ? Swift.min(4, r) : n <= 16 ? Swift.min(16, r) : r
    case .pow2:
        var count = 1
        while count < n { count *= 2 }
        return Swift.min(count, r)
    case .none: return n
    }
}

/// The calls that read `reads` under `padding`: each table and row once, at most R rows of a table a call, each table's
/// share the wallet's rows first, then dummies up to the policy's count, each a row drawn uniformly by `random` (the
/// system's cryptographic source). Every policy but `none` sends at least one call, also with nothing to read.
public func planPadded(_ manifest: Manifest, _ name: String, reads: [RowRead], padding: Padding, random: RandomSource = cryptoRandom) throws -> [PlannedCall] {
    let full = try manifest.callLayout(name)
    let (tables, r, rows) = (full.tables, full.requestsPerTable, full.rows)
    var wanted = Array(repeating: [Int](), count: tables)
    var seen = Set<Int>()
    for read in reads {
        let key = read.table * rows + read.row
        if seen.contains(key) { continue }
        seen.insert(key)
        wanted[read.table].append(read.row)
    }
    let setups = try (0..<tables).map { try manifest.setupInputs(name, table: $0) }
    let needed = Swift.max(0, wanted.map { ($0.count + r - 1) / r }.max() ?? 0)
    let calls = padding == .none ? needed : Swift.max(1, needed)
    var planned: [PlannedCall] = []
    for c in 0..<calls {
        let shares = wanted.map { Array($0.dropFirst(c * r).prefix(r)) }
        let counts = shares.map { paddedCount(padding, $0.count, r) }
        if counts.allSatisfy({ $0 == 0 }) { continue }
        var requests: [PlannedRequest] = []
        for (k, own) in shares.enumerated() {
            for row in own { requests.append(PlannedRequest(table: k, row: row, real: true)) }
            if own.count < counts[k] {
                for _ in own.count..<counts[k] { requests.append(PlannedRequest(table: k, row: try random(rows), real: false)) }
            }
        }
        // R requests to every table is the full call, which the route takes without `counts`.
        let layout = counts.allSatisfy({ $0 == r }) ? full : try manifest.callLayout(name, counts: counts)
        planned.append(PlannedCall(layout: layout, setups: setups, requests: requests))
    }
    return planned
}

/// Runs `tasks` with at most `limit` running at once, keeping their order.
func pooled<T: Sendable>(_ tasks: [@Sendable () async throws -> T], limit: Int = 6) async throws -> [T] {
    try await withThrowingTaskGroup(of: (Int, T).self) { group in
        var out = [T?](repeating: nil, count: tasks.count)
        var next = 0
        while next < Swift.min(limit, tasks.count) {
            let i = next
            group.addTask { (i, try await tasks[i]()) }
            next += 1
        }
        while let (i, value) = try await group.next() {
            out[i] = value
            if next < tasks.count {
                let j = next
                group.addTask { (j, try await tasks[j]()) }
                next += 1
            }
        }
        return out.map { $0! }
    }
}

/// Downloads the masks of `parts` at the manifest's height into `store`.
public func downloadMasks(_ client: ModuleClient, _ manifest: Manifest, _ parts: [MaskPart], into store: inout MaskStore) async throws {
    let height = manifest.height, genesis = manifest.genesis
    let blocks = try await pooled(parts.map { p in
        { @Sendable in try await client.masks(height: height, name: p.name, table: p.table, block: p.block, genesis: genesis) }
    })
    for (i, p) in parts.enumerated() {
        let bytes = blocks[i]
        if bytes.count != blockMasksBytes { throw WalletError("the masks of \(p.name) \(p.table)/\(p.block) are \(bytes.count) bytes") }
        store[maskKey(p.name, p.table, p.block)] = bytes
    }
}

/// Records read: the cells of their rows decoded, and each record cut from them.
public struct ReadResult: Sendable {
    /// The records, by key. A key whose row was not read (left for a later call) is absent.
    public let records: [Int: [UInt8]]
    /// Calls sent.
    public let calls: Int
    /// Requests sent in them, the dummies included.
    public let requests: Int
    /// The wallet's own rows among the requests sent.
    public let rows: Int
}

/// How a read pads its calls, and how many it sends.
public struct ReadOptions: Sendable {
    public let padding: Padding
    /// The most calls to send; rows beyond them are left out. One call by default.
    public let maxCalls: Int
    public init(padding: Padding, maxCalls: Int = 1) {
        self.padding = padding
        self.maxCalls = maxCalls
    }
}

/// "1 call of 32 requests", for a phase's note.
public func describeCalls(calls: Int, requests: Int) -> String {
    "\(calls) call\(calls == 1 ? "" : "s") of \(requests) request\(requests == 1 ? "" : "s")"
}

/// The PIR client of one table, as `readRecords` uses it: the Rust library's `PsClient`, or a test's stand-in.
protocol PirTable {
    /// A request for `row`: its bytes, and what `decode` takes back with the request's answer.
    func request(row: Int) throws -> (bytes: Data, state: AnyObject)
    /// The row's cells, `u16` little-endian, from the answer to the request whose state is `state`.
    func decode(_ state: AnyObject, answer: Data) throws -> Data
}

/// Makes the client of a table of `rows` rows and `cols` columns from its masks file.
typealias PirTables = @Sendable (_ rows: Int, _ cols: Int, _ masks: Data) throws -> PirTable

/// The Rust library's `PsClient`.
private struct RustPirTable: PirTable {
    let client: PsClient

    func request(row: Int) throws -> (bytes: Data, state: AnyObject) {
        let built = try client.request(row: UInt32(row))
        return (built.bytes(), built)
    }

    func decode(_ state: AnyObject, answer: Data) throws -> Data {
        guard let request = state as? PsRequest else { throw WalletError("not a request of this table") }
        return try client.decode(request: request, answer: answer)
    }
}

/// The clients every read uses but a test's.
let rustPirTables: PirTables = { rows, cols, masks in
    RustPirTable(client: try PsClient(rows: UInt32(rows), cols: UInt32(cols), masks: masks))
}

/// Reads the records of `keys` of `name` at the manifest's height. Each record is `recordBytes` long and lies where
/// `placeKey` puts its key. Every padding but `none` sends at least one call, also with nothing to read.
public func readRecords(_ client: ModuleClient, _ manifest: Manifest, masks: MaskStore, name: String, keys: [Int], recordBytes: Int,
                        options: ReadOptions) async throws -> ReadResult {
    let t = try manifest.tablesOf(name)
    let layout = Layout(rows: t.rows, tables: t.tables)
    var places: [(key: Int, place: RecordPlace)] = []
    var placed = Set<Int>()
    for key in keys where !placed.contains(key) {
        placed.insert(key)
        places.append((key, try manifest.placeKey(name, key: key)))
    }
    let reads = places.map { RowRead(table: $0.place.table, row: $0.place.row) }
    let plans = Array(try planPadded(manifest, name, reads: reads, padding: options.padding).prefix(options.maxCalls))
    var records: [Int: [UInt8]] = [:]
    var clients: [Int: PirTable] = [:]
    let served = t.cols / manifest.profile.ring
    let held = try manifest.blocksToDownload(name)
    func tableClient(_ table: Int) throws -> PirTable {
        if let c = clients[table] { return c }
        // A name with no record lists no masks: its call is dummies alone, built against masks of zeros, never decoded.
        let blocks: [[UInt8]] = try (0..<served).map { b in
            if held == 0 { return [UInt8](repeating: 0, count: blockMasksBytes) }
            guard let bytes = masks[maskKey(name, table, b)] else { throw WalletError("no masks held of \(name) \(table)/\(b)") }
            return bytes
        }
        let c = try client.pirTables(t.rows, t.cols, Data(try MasksFile.file(rows: t.rows, blocks: blocks)))
        clients[table] = c
        return c
    }
    var rows = 0
    for plan in plans {
        var body = Data(count: plan.layout.bodyBytes)
        var states: [AnyObject] = []
        for (i, request) in plan.requests.enumerated() {
            let (bytes, state) = try tableClient(request.table).request(row: request.row)
            if bytes.count != plan.layout.requestBytes {
                throw WalletError("a request to \(name) is \(bytes.count) bytes, not \(plan.layout.requestBytes)")
            }
            body.replaceSubrange((i * plan.layout.requestBytes)..<((i + 1) * plan.layout.requestBytes), with: bytes)
            states.append(state)
        }
        let answer = try await client.query(height: manifest.height, name: name, genesis: manifest.genesis, body: body,
                                            counts: plan.layout.countsParameter)
        for (i, a) in try splitAnswers(plan, answer: answer).enumerated() where a.real {
            rows += 1
            let decoded = try tableClient(a.table).decode(states[i], answer: Data(a.answer))
            let cells = cellsOf(decoded)
            for (key, place) in places where place.table == a.table && place.row == a.row {
                records[key] = try manifest.profile.recordOfRow(recordBytes: recordBytes, layout: layout, key: key, rowCells: cells)
            }
        }
    }
    return ReadResult(records: records, calls: plans.count, requests: plans.reduce(0) { $0 + $1.requests.count }, rows: rows)
}

/// A decoded row's cells from its bytes, `u16` little-endian.
func cellsOf(_ row: Data) -> [UInt16] {
    var cells = [UInt16](repeating: 0, count: row.count / 2)
    row.withUnsafeBytes { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        for j in 0..<cells.count { cells[j] = UInt16(bytes[2 * j]) | UInt16(bytes[2 * j + 1]) << 8 }
    }
    return cells
}
