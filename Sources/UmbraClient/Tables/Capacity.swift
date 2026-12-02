// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// Balanced tables and capacity: how many tables a name has and the shape each allocates at a build. Ported from
// UmbraDB's `src/private-sync/tables/capacity.ts`, without `nextRecord` (the server's step at each record).
//
// - Balanced tables. A name is one table while one shape within `maxCells` (and, for a group table,
//   `groupTableMaxBlocks` blocks) holds its records. Past that it gains tables: N is the fewest whose shape holds
//   ⌈records / N⌉, and a record's table is key mod N.
// - Capacity. At a build a name's capacity is its records at that moment plus one chunk (about 6 months of growth).

/// A name's tables: N, and the shape each table allocates (`cols` is the allocation, not the served columns).
public struct Allocation: Hashable, Sendable {
    public let tables: Int
    public let rows: Int
    public let cols: Int
    public var shape: Shape { Shape(rows: rows, cols: cols) }
    public var layout: Layout { Layout(rows: rows, tables: tables) }
}

/// An allocation made at a build for `capacity` records: the records then plus one chunk.
public struct Build: Hashable, Sendable {
    public let tables: Int
    public let rows: Int
    public let cols: Int
    public let capacity: Int
    public var allocation: Allocation { Allocation(tables: tables, rows: rows, cols: cols) }
}

/// The tables of a name, by module and name, with the record size and the default chunk the design gives them.
public struct NamedTable: Hashable, Sendable {
    public let module: SyncModule
    public let name: String
    public let recordBytes: Int
    /// Records by key or groups of 256 leaves.
    public let layout: TableLayout
    /// About 6 months of growth, in records (groups for a group table), from Mainnet's rates.
    public let defaultChunk: Int
}

/// How a name's records are keyed: by key, or by groups of 256 leaves.
public enum TableLayout: String, Hashable, Sendable {
    case records
    case groups
}

/// The six tables of the two sync modules. A nullifier record is 33 bytes: bytes 7 to 31 of the nullifier, the height
/// it was spent at and the transaction's index there.
public let namedTables: [NamedTable] = [
    NamedTable(module: .shielded, name: "commitments", recordBytes: 98, layout: .records, defaultChunk: 28_000),
    NamedTable(module: .shielded, name: "nullifiers", recordBytes: 33, layout: .records, defaultChunk: 28_000),
    NamedTable(module: .shielded, name: "paths", recordBytes: 8192, layout: .groups, defaultChunk: 110),
    NamedTable(module: .dust, name: "paths", recordBytes: 8192, layout: .groups, defaultChunk: 38_000),
    NamedTable(module: .dust, name: "first-coins", recordBytes: 64, layout: .records, defaultChunk: 110_000),
    NamedTable(module: .dust, name: "generation-paths", recordBytes: 8192, layout: .groups, defaultChunk: 420),
]

/// The named table of a module; throws for a name the module does not have.
public func namedTable(module: SyncModule, name: String) throws -> NamedTable {
    guard let found = namedTables.first(where: { $0.module == module && $0.name == name }) else {
        throw RangeError("\(module.rawValue) has no table \(name)")
    }
    return found
}

extension Profile {
    /// No table holds more records of `recordBytes` bytes than this, whatever its shape.
    public func mostRecordsPerTable(recordBytes: Int) throws -> Int {
        let g = try recordGeometry(recordBytes: recordBytes)
        let unitCols = g.blocksPerRecord * ring
        // ⌊(maxCells / unitCols) × recordsPerRow⌋, as the TypeScript computes it in doubles.
        let byCells = Int((Double(maxCells) / Double(unitCols) * Double(g.recordsPerRow)).rounded(.down))
        let byWidth = maxRows * (maxCols(for: g) / unitCols) * g.recordsPerRow
        return Swift.min(byCells, byWidth)
    }

    /// The fewest tables, at least `atLeast`, whose shape holds ⌈records / N⌉ records, and that shape.
    public func tablesFor(recordBytes: Int, records: Int, atLeast: Int = 1) throws -> Allocation {
        try checkCount(records, "records")
        try checkCount(atLeast, "tables", min: 1)
        let most = try mostRecordsPerTable(recordBytes: recordBytes)
        var tables = Swift.max(atLeast, (records + most - 1) / most)
        while true {
            if let shape = try shapeFor(recordBytes: recordBytes, records: (records + tables - 1) / tables) {
                return Allocation(tables: tables, rows: shape.rows, cols: shape.cols)
            }
            tables += 1
        }
    }

    /// The allocation at a build: capacity = `entries` + `chunk`, at least the `tables` the name has.
    public func planBuild(recordBytes: Int, entries: Int, chunk: Int, tables: Int? = nil) throws -> Build {
        try checkCount(entries, "entries")
        try checkCount(chunk, "a chunk", min: 1)
        let capacity = entries + chunk
        let a = try tablesFor(recordBytes: recordBytes, records: capacity, atLeast: tables ?? 1)
        return Build(tables: a.tables, rows: a.rows, cols: a.cols, capacity: capacity)
    }

    /// The columns a name of `entries` records serves: the blocks holding records in its fullest table (table 0), at
    /// least one unit. Throws when the allocation does not hold them, or is wider than a table of these records may be.
    public func servedCols(recordBytes: Int, allocation: Allocation, entries: Int) throws -> Int {
        try checkShape(allocation.shape)
        try checkCount(allocation.tables, "tables", min: 1)
        let g = try recordGeometry(recordBytes: recordBytes)
        let widest = maxCols(for: g)
        if allocation.cols > widest {
            throw RangeError("a table of \(recordBytes)-byte records is at most \(widest) columns wide, got \(allocation.rows) × \(allocation.cols)")
        }
        let records = try recordsInTable(entries: entries, tables: allocation.tables, table: 0)
        let cols = try colsFor(g, rows: allocation.rows, records: records)
        if cols > allocation.cols {
            throw RangeError("\(entries) records do not fit \(allocation.tables) tables of \(allocation.rows) × \(allocation.cols)")
        }
        return cols
    }
}
