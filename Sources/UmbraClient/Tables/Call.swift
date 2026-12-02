// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// A call: the body a wallet sends to `POST …/<height>/query/<name>` and the answer it gets, as byte layouts fixed by the
// manifest of the height asked. Ported from UmbraDB's `src/private-sync/tables/call.ts`.
//
// - A call is full or short, the wallet's choice at each call. A full call is N × R requests, N being the name's
//   `tables` and R = ⌈`callRequests` / N⌉, padded with dummies. A short call holds only the requests the wallet needs,
//   from 0 to R to each table and one at least, and names them in the route's `counts` parameter (`2,0,1`).
// - The body is the requests and nothing else, table by table: table 0's, then table 1's, up to table N − 1's, each
//   `requestBytes(rows)` bytes.
// - The answer is one answer of `answerBytes(cols)` bytes for each request, in the order of the requests.
// - The wallet's half plans its reads into calls, each table and row once. In a full call each table's R requests are
//   the wallet's rows of that table, then dummies, each asking a row drawn uniformly from the table's rows by a
//   cryptographic source. A short call holds the wallet's rows alone.

import Security

/// The most tables of one name a query route's limits are declared for; a sync module publishes no more.
public let maxCallTables = 8

/// How a wallet calls a name: the full call, padded with dummies, or a short call of only the requests it needs.
public enum CallChoice: String, Hashable, Sendable {
    case full, short
}

/// The byte layout of a call to `name` at a manifest's height, full or short, and of its answer.
public struct CallLayout: Hashable, Sendable {
    public let name: String
    /// The manifest's height: the height the route names.
    public let height: Int
    /// N: the name's tables.
    public let tables: Int
    /// R: requests to each table in a full call; the most a short call sends to one.
    public let requestsPerTable: Int
    /// The requests to each table k, in table order.
    public let counts: [Int]
    /// Whether this is the full call: R requests to every table.
    public let full: Bool
    /// The requests in all.
    public let requests: Int
    /// The rows and the served columns of every table of the name.
    public let rows: Int
    public let cols: Int
    /// Bytes of one request.
    public let requestBytes: Int
    /// Bytes of one answer.
    public let answerBytes: Int
    /// Bytes of the call's body.
    public let bodyBytes: Int
    /// Bytes of the answer's body.
    public let answerBodyBytes: Int
}

/// A short call's counts that do not fit the name at the height: the route's `bad-call`.
public struct CallCountsError: Error, CustomStringConvertible, Equatable, Sendable {
    public let message: String
    public var description: String { message }
}

/// A body that is not the call its route names: the route's `bad-call`.
public struct CallLengthError: Error, CustomStringConvertible, Equatable, Sendable {
    public let message: String
    /// The length that call has.
    public let expected: Int
    init(_ layout: CallLayout) {
        message = "\(layout.full ? "a call" : "this short call") to \(layout.name) at height \(layout.height) is \(layout.bodyBytes) bytes: \(layout.requests) requests of \(layout.requestBytes)"
        expected = layout.bodyBytes
    }
    public var description: String { message }
}

/// The limits a query route declares once for every shape a profile admits.
public struct CallLimits: Hashable, Sendable {
    /// The most requests one call holds for up to `maxTables` tables.
    public let requests: Int
    /// That many requests to a table of `maxRows` rows: the route's `maxRequestBytes`.
    public let maxRequestBytes: Int
    /// That many answers from the widest table: the route's `maxAnswerBytes`.
    public let maxAnswerBytes: Int
}

extension Manifest {
    /// The layout of a call to `name` at the manifest's height: the full call, or with `counts` (one a table, in table
    /// order) the short call. Throws a `RangeError` for a name with no table, and a `CallCountsError` for counts that are
    /// not one a table, each from 0 to R, one at least in all.
    public func callLayout(_ name: String, counts: [Int]? = nil) throws -> CallLayout {
        let t = try tablesOf(name)
        let perTable = try profile.requestsPerTable(tables: t.tables)
        let each = counts ?? Array(repeating: perTable, count: t.tables)
        let fits = each.count == t.tables && each.allSatisfy { $0 >= 0 && $0 <= perTable } && each.contains { $0 > 0 }
        if !fits {
            throw CallCountsError(message: "a short call to \(name) at height \(height) names the requests of its \(t.tables) tables, from 0 to \(perTable) each and one at least")
        }
        let requests = each.reduce(0, +)
        let request = try profile.requestBytes(rows: t.rows)
        let answer = try profile.answerBytes(cols: t.cols)
        return CallLayout(name: name, height: height, tables: t.tables, requestsPerTable: perTable, counts: each,
                          full: each.allSatisfy { $0 == perTable }, requests: requests, rows: t.rows, cols: t.cols, requestBytes: request,
                          answerBytes: answer, bodyBytes: requests * request, answerBodyBytes: requests * answer)
    }
}

extension CallLayout {
    /// The requests before table k's in the call's order.
    private func before(_ table: Int) -> Int { counts[0..<table].reduce(0, +) }

    private func indexOf(table: Int, _ i: Int) throws -> Int {
        if table < 0 || table >= tables { throw RangeError("\(name) has no table \(table) of \(tables)") }
        let count = counts[table]
        if i < 0 || i >= count {
            throw RangeError(full ? "a call has \(requestsPerTable) requests to each table of \(name), no request \(i)"
                                  : "this call has \(count) requests to table \(table) of \(name), no request \(i)")
        }
        return before(table) + i
    }

    /// The `counts` parameter a short call's route carries (`2,0,1`); nil for the full call, which names none.
    public var countsParameter: String? {
        full ? nil : counts.map(String.init).joined(separator: ",")
    }

    /// The bytes of request i of table k in the call's body.
    public func requestRange(table: Int, _ i: Int) throws -> Range<Int> {
        let at = try indexOf(table: table, i) * requestBytes
        return at..<(at + requestBytes)
    }

    /// The bytes of answer i of table k in the answer's body.
    public func answerRange(table: Int, _ i: Int) throws -> Range<Int> {
        let at = try indexOf(table: table, i) * answerBytes
        return at..<(at + answerBytes)
    }

    /// The server's half: each table's answers joined in table order, `counts[k]` answers of table k.
    public func joinAnswers(_ answers: [[UInt8]]) throws -> [UInt8] {
        if answers.count != tables { throw Failure("a call to \(name) is answered by \(tables) tables, got \(answers.count) answers") }
        var out = [UInt8]()
        out.reserveCapacity(answerBodyBytes)
        for (k, answer) in answers.enumerated() {
            if answer.count != counts[k] * answerBytes {
                throw Failure("table \(k) of \(name) answered \(answer.count) bytes, not \(counts[k]) answers of \(answerBytes) bytes")
            }
            out += answer
        }
        return out
    }
}

extension Profile {
    /// The body and answer limits of a query route of this profile, for names of at most `maxTables` tables.
    public func callLimits(maxTables: Int = maxCallTables) throws -> CallLimits {
        try checkCount(maxTables, "the most tables", min: 1)
        var requests = 0
        for n in 1...maxTables { requests = Swift.max(requests, n * (try requestsPerTable(tables: n))) }
        let widest = maxCells / ring / ring * ring
        return CallLimits(requests: requests, maxRequestBytes: requests * (try requestBytes(rows: maxRows)),
                          maxAnswerBytes: requests * (try answerBytes(cols: widest)))
    }
}

/// A call's body split by table: each table's requests laid end to end.
public struct SplitCall: Hashable, Sendable {
    public let layout: CallLayout
    public let tables: [[UInt8]]
}

extension Manifest {
    /// The server's half: checks `body` is the call to `name` at the manifest's height, the full call or with `counts`
    /// the short one (a `CallCountsError` or `CallLengthError` otherwise), and gives each table its requests.
    public func splitCall(_ name: String, body: [UInt8], counts: [Int]? = nil) throws -> SplitCall {
        let layout = try callLayout(name, counts: counts)
        if body.count != layout.bodyBytes { throw CallLengthError(layout) }
        var at = 0
        var tables: [[UInt8]] = []
        for count in layout.counts {
            tables.append(Array(body[at..<at + count * layout.requestBytes]))
            at += count * layout.requestBytes
        }
        return SplitCall(layout: layout, tables: tables)
    }
}

/// A row a wallet reads: its table k and its row.
public struct RowRead: Hashable, Sendable {
    public let table: Int
    public let row: Int
    public init(table: Int, row: Int) {
        self.table = table
        self.row = row
    }
}

/// One request of a planned call: its table, the row it asks, and whether it is one of the wallet's reads.
public struct PlannedRequest: Hashable, Sendable {
    public let table: Int
    public let row: Int
    /// A row the wallet reads; a dummy otherwise.
    public let real: Bool
    public init(table: Int, row: Int, real: Bool) {
        self.table = table
        self.row = row
        self.real = real
    }
}

/// One call a wallet sends: its layout, each table's setup inputs, and its requests in the body's order.
public struct PlannedCall: Hashable, Sendable {
    public let layout: CallLayout
    /// Table k's setup inputs.
    public let setups: [SetupInputs]
    /// Table 0's requests, then table 1's, up to table N − 1's.
    public let requests: [PlannedRequest]
    public init(layout: CallLayout, setups: [SetupInputs], requests: [PlannedRequest]) {
        self.layout = layout
        self.setups = setups
        self.requests = requests
    }
}

/// A uniform integer in [0, `bound`).
public typealias RandomSource = (Int) throws -> Int

/// Uniform integers from the system's cryptographic source, by rejection: a draw at or above the largest multiple of
/// `bound` below 2^32 is drawn again.
public let cryptoRandom: RandomSource = { bound in
    if bound < 1 || bound > 1 << 32 { throw RangeError("a bound is an integer from 1 to 2^32, got \(bound)") }
    let limit = UInt64(1 << 32) - UInt64(1 << 32) % UInt64(bound)
    while true {
        var word: UInt32 = 0
        let status = withUnsafeMutableBytes(of: &word) { SecRandomCopyBytes(kSecRandomDefault, 4, $0.baseAddress!) }
        if status != errSecSuccess { throw Failure("the system's random source failed (\(status))") }
        if UInt64(word) < limit { return Int(UInt64(word) % UInt64(bound)) }
    }
}

extension Manifest {
    /// The calls a wallet sends to `name` at the manifest's height to read `reads`, each table and row once and at most R
    /// rows of a table a call: `full` calls (a wallet with nothing to read still sends one), each table's share its rows
    /// first then dummies drawn by `random`; or `short` calls of its rows alone (none for nothing to read).
    public func planCalls(_ name: String, reads: [RowRead], call: CallChoice, random: RandomSource = cryptoRandom) throws -> [PlannedCall] {
        let layout = try callLayout(name)
        let (tables, r, rows) = (layout.tables, layout.requestsPerTable, layout.rows)
        var wanted = Array(repeating: [Int](), count: tables)
        var seen = Set<Int>()
        for read in reads {
            if read.table < 0 || read.table >= tables { throw RangeError("\(name) has \(tables) tables at height \(height), no table \(read.table)") }
            if read.row < 0 || read.row >= rows { throw RangeError("\(name)'s tables have \(rows) rows at height \(height), no row \(read.row)") }
            let key = read.table * rows + read.row
            if seen.contains(key) { continue }
            seen.insert(key)
            wanted[read.table].append(read.row)
        }
        let setups = try (0..<tables).map { try setupInputs(name, table: $0) }
        let needed = wanted.map { ($0.count + r - 1) / r }.max() ?? 0
        let calls = call == .full ? Swift.max(1, needed) : needed
        var planned: [PlannedCall] = []
        for c in 0..<calls {
            var requests: [PlannedRequest] = []
            let shares = wanted.map { Array($0.dropFirst(c * r).prefix(r)) }
            for (k, own) in shares.enumerated() {
                for row in own { requests.append(PlannedRequest(table: k, row: row, real: true)) }
                if call == .short { continue }
                for _ in own.count..<r {
                    let row = try random(rows)
                    if row < 0 || row >= rows { throw RangeError("the random source gave \(row), not an integer in [0, \(rows))") }
                    requests.append(PlannedRequest(table: k, row: row, real: false))
                }
            }
            let shape = call == .full ? layout : try callLayout(name, counts: shares.map(\.count))
            planned.append(PlannedCall(layout: shape, setups: setups, requests: requests))
        }
        return planned
    }
}

/// A request the scheme built: its bytes, and whatever the scheme keeps to decode its answer.
public protocol BuiltRequest {
    var bytes: [UInt8] { get }
}

/// The wallet's seam to the IPIR+SP scheme: one request for `row` of a table whose setup inputs are `setup`. The same
/// function builds a wallet's request and a dummy.
public protocol RequestScheme {
    associatedtype Request: BuiltRequest
    func request(setup: SetupInputs, row: Int) throws -> Request
}

/// A call ready to send: its body, and the scheme's request for each planned request, in the same order.
public struct AssembledCall<Request: BuiltRequest> {
    public let plan: PlannedCall
    public let body: [UInt8]
    public let requests: [Request]
}

/// The body of `plan`: each planned request built by `scheme`, laid out in the body's order. A request of another length
/// than the layout's is a failure of the scheme.
public func assembleCall<S: RequestScheme>(_ plan: PlannedCall, scheme: S) throws -> AssembledCall<S.Request> {
    let layout = plan.layout
    var body = [UInt8]()
    body.reserveCapacity(layout.bodyBytes)
    var built: [S.Request] = []
    for request in plan.requests {
        let made = try scheme.request(setup: plan.setups[request.table], row: request.row)
        if made.bytes.count != layout.requestBytes {
            throw Failure("the scheme built a request of \(made.bytes.count) bytes for \(layout.name), not \(layout.requestBytes)")
        }
        body += made.bytes
        built.append(made)
    }
    return AssembledCall(plan: plan, body: body, requests: built)
}

/// The answer to one planned request.
public struct PlannedAnswer: Hashable, Sendable {
    public let table: Int
    public let row: Int
    public let real: Bool
    /// Its answer's bytes.
    public let answer: ArraySlice<UInt8>
}

/// The answer of each planned request of `plan`, in the plan's order, from the answer's body; a wallet keeps those
/// whose `real` is set. Throws a `RangeError` for an answer of another length than the layout's.
public func splitAnswers(_ plan: PlannedCall, answer: [UInt8]) throws -> [PlannedAnswer] {
    let layout = plan.layout
    if answer.count != layout.answerBodyBytes {
        throw RangeError("an answer to a call to \(layout.name) at height \(layout.height) is \(layout.answerBodyBytes) bytes, got \(answer.count)")
    }
    return plan.requests.enumerated().map { i, request in
        PlannedAnswer(table: request.table, row: request.row, real: request.real,
                      answer: answer[(i * layout.answerBytes)..<((i + 1) * layout.answerBytes)])
    }
}
