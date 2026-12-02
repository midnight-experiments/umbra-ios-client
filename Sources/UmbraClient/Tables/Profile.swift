// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The IPIR+SP profile a table layout is computed for, and every byte length that follows from a table's shape: the
// server and a wallet run the same functions. Ported from UmbraDB's `src/private-sync/tables/profile.ts`.
//
// A profile is named in the manifest (`profile.name`) with the five values the layout rules use: `ring`, `cellBytes`,
// `maxRows`, `maxCells` and `callRequests`. The name also fixes the wire sizes, which the manifest does not repeat.
//
// | Bytes | Formula | At 2,048 × 2,048 |
// |---|---|---|
// | one request | 36 + 27,648 + ⌈49 · rows / 8⌉ | 40,228 |
// | one answer | 36 + 32 + ⌈22 · cols / 8⌉ | 5,700 |
// | one column block's masks | 58 · 2,048 / 8 | 14,848 |
// | the cells | 2 · rows · cols | 8,388,608 |

/// An IPIR+SP profile: the manifest's values and the wire sizes its name fixes.
public struct Profile: Hashable, Sendable {
    /// The manifest's `profile.name`. A client built for another profile refuses it.
    public let name: String
    /// The ring dimension: rows and columns are multiples of it; a column block is `ring` columns.
    public let ring: Int
    /// Bytes of one cell.
    public let cellBytes: Int
    /// Most rows of one table.
    public let maxRows: Int
    /// Most cells of one table.
    public let maxCells: Int
    /// Requests in every call.
    public let callRequests: Int
    /// The magic and setup identifier every request, answer and mask file starts with.
    public let headerBytes: Int
    /// The evaluation key every request carries.
    public let keyBytes: Int
    /// Bits of a request's coefficient for each row.
    public let queryBits: Int
    /// Bits of an answer's coefficient for each column.
    public let answerBits: Int
    /// The digest of its request an answer carries.
    public let answerDigestBytes: Int
    /// Bits of one column's masks (two masks).
    public let maskBits: Int
    /// The server's compiled packing matrix of one column block.
    public let packingBytes: Int

    public init(name: String, ring: Int, cellBytes: Int, maxRows: Int, maxCells: Int, callRequests: Int, headerBytes: Int,
                keyBytes: Int, queryBits: Int, answerBits: Int, answerDigestBytes: Int, maskBits: Int, packingBytes: Int) {
        self.name = name
        self.ring = ring
        self.cellBytes = cellBytes
        self.maxRows = maxRows
        self.maxCells = maxCells
        self.callRequests = callRequests
        self.headerBytes = headerBytes
        self.keyBytes = keyBytes
        self.queryBits = queryBits
        self.answerBits = answerBits
        self.answerDigestBytes = answerDigestBytes
        self.maskBits = maskBits
        self.packingBytes = packingBytes
    }

    /// The profile every table of this design uses.
    public static let ipirSp1 = Profile(
        name: "ipir-sp-1", ring: 2048, cellBytes: 2, maxRows: 32768, maxCells: 1 << 30, callRequests: 32, headerBytes: 36,
        keyBytes: 27_648, queryBits: 49, answerBits: 22, answerDigestBytes: 32, maskBits: 58, packingBytes: 33_600_000)
}

/// A table's shape: `rows × cols` cells.
public struct Shape: Hashable, Sendable {
    public let rows: Int
    public let cols: Int
    public init(rows: Int, cols: Int) {
        self.rows = rows
        self.cols = cols
    }
}

extension Profile {
    private func multipleOfRing(_ n: Int) -> Bool { n > 0 && n <= maxSafeInteger && n % ring == 0 }

    private func shapeProblem(_ shape: Shape) -> String? {
        if !multipleOfRing(shape.rows) || !multipleOfRing(shape.cols) {
            return "rows and columns must be non-zero multiples of \(ring), got \(shape.rows) × \(shape.cols)"
        }
        if shape.rows > maxRows { return "a table has at most \(maxRows) rows, got \(shape.rows)" }
        if shape.rows.multipliedReportingOverflow(by: shape.cols).overflow || shape.rows * shape.cols > maxCells {
            return "a table has at most \(maxCells) cells, \(shape.rows) × \(shape.cols) is more"
        }
        return nil
    }

    /// Whether the profile admits a table of `shape`.
    public func isShape(_ shape: Shape) -> Bool { shapeProblem(shape) == nil }

    /// Throws a `RangeError` unless the profile admits a table of `shape`.
    public func checkShape(_ shape: Shape) throws {
        if let problem = shapeProblem(shape) { throw RangeError(problem) }
    }

    private func checkSide(_ n: Int, _ what: String) throws {
        if !multipleOfRing(n) { throw RangeError("\(what) must be a non-zero multiple of \(ring), got \(n)") }
    }

    /// Bytes of one request to a table of `rows` rows (it does not depend on the columns).
    public func requestBytes(rows: Int) throws -> Int {
        try checkSide(rows, "rows")
        if rows > maxRows { throw RangeError("a table has at most \(maxRows) rows, got \(rows)") }
        return headerBytes + keyBytes + (queryBits * rows + 7) / 8
    }

    /// Bytes of one answer from a table of `cols` columns.
    public func answerBytes(cols: Int) throws -> Int {
        try checkSide(cols, "columns")
        return headerBytes + answerDigestBytes + (answerBits * cols + 7) / 8
    }

    /// One request and its answer: what the shape rule makes fewest.
    public func exchangeBytes(_ shape: Shape) throws -> Int {
        try requestBytes(rows: shape.rows) + answerBytes(cols: shape.cols)
    }

    /// The column blocks of `cols` columns.
    public func columnBlocks(cols: Int) throws -> Int {
        try checkSide(cols, "columns")
        return cols / ring
    }

    /// Bytes of one column block's masks, which a wallet downloads per table state.
    public var blockMasksBytes: Int { maskBits * ring / 8 }

    /// Bytes of the masks of every column block of `cols` columns.
    public func masksBytes(cols: Int) throws -> Int {
        try columnBlocks(cols: cols) * blockMasksBytes
    }

    /// Bytes of a table's cells.
    public func cellsBytes(_ shape: Shape) throws -> Int {
        try checkShape(shape)
        return shape.rows * shape.cols * cellBytes
    }

    /// A server's memory for `tables` tables of `shape`: the cells and the packing of each column block.
    public func memoryBytes(_ shape: Shape, tables: Int = 1) throws -> Int {
        try checkCount(tables, "tables", min: 1)
        return tables * (try cellsBytes(shape) + columnBlocks(cols: shape.cols) * packingBytes)
    }

    /// The size of one padded call to a name of `tables` tables of `shape`: ⌈`callRequests` / N⌉ requests to each.
    public func callSize(_ shape: Shape, tables: Int = 1) throws -> CallSize {
        try checkCount(tables, "tables", min: 1)
        let requests = tables * ((callRequests + tables - 1) / tables)
        return CallSize(requests: requests, up: requests * (try requestBytes(rows: shape.rows)), down: requests * (try answerBytes(cols: shape.cols)))
    }
}

/// A call to a name of `tables` tables of a shape: its requests in all and its bytes each way.
public struct CallSize: Hashable, Sendable {
    /// Requests in all: N × ⌈`callRequests` / N⌉.
    public let requests: Int
    /// Bytes the wallet sends.
    public let up: Int
    /// Bytes the server answers.
    public let down: Int
}
