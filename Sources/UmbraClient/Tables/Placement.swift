// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// Where a record lies: from its key to its table, row and columns, and back. The wallet runs it to know which row to
// request and which columns of the answer to decode. Ported from UmbraDB's `src/private-sync/tables/placement.ts`.
//
// - Key. The tree position for a `commitments` record; the group, ⌊position / 256⌋, for a group record (`paths`,
//   `generation-paths`); the map index for a first coin; for a nullifier, its entry's position in the nullifier file.
// - Table and index. With N balanced tables of a name, a record's table is k = key mod N and its index there
//   l = ⌊key / N⌋.
// - Block, row and slot. With P records a unit of S blocks: unit b = ⌊l / P⌋, r = l mod P, row = ⌊r / records per
//   row⌋, slot = r mod records per row. Its first column is b × S × `ring` + slot × E.
// - Safe integers. A key whose columns would pass 2^53 − 1 is refused, as the TypeScript refuses it.

/// The leaves of a group, fixed by the manifest's format.
public let groupLeaves = 256
/// Bytes of one leaf (a commitment) in a group record.
public let leafBytes = 32
/// Bytes of a group record: its 256 commitments.
public let groupRecordBytes = groupLeaves * leafBytes

/// What a name's placement depends on: the tables' rows and N, the number of tables.
public struct Layout: Hashable, Sendable {
    public let rows: Int
    public let tables: Int
    public init(rows: Int, tables: Int) {
        self.rows = rows
        self.tables = tables
    }
}

/// Where a record lies.
public struct RecordPlace: Hashable, Sendable {
    public let key: Int
    /// k: its table, key mod N.
    public let table: Int
    /// l: its index in that table, ⌊key / N⌋.
    public let index: Int
    /// b: its unit of S column blocks (its column block when S = 1).
    public let unit: Int
    public let row: Int
    public let slot: Int
    /// The column blocks it spans, b × S to b × S + S − 1.
    public let firstBlock: Int
    public let lastBlock: Int
    /// The columns it spans, E of them.
    public let firstColumn: Int
    public let lastColumn: Int
}

/// A tree position's group: the key of its group record, and where its leaf lies in that record.
public struct GroupPlace: Hashable, Sendable {
    public let position: Int
    /// ⌊position / 256⌋.
    public let group: Int
    /// position mod 256: the leaf's slot in the group.
    public let offset: Int
    /// The leaf's bytes in the group record, [firstByte, lastByte].
    public let firstByte: Int
    public let lastByte: Int
}

extension Profile {
    private func checkLayout(_ layout: Layout) throws {
        if layout.rows <= 0 || layout.rows % ring != 0 || layout.rows > maxRows {
            throw RangeError("rows must be a multiple of \(ring) from \(ring) to \(maxRows), got \(layout.rows)")
        }
        try checkCount(layout.tables, "tables", min: 1)
    }

    /// Where the record of `key` lies, for records of `recordBytes` bytes in a name of `layout`.
    public func placeRecord(recordBytes: Int, layout: Layout, key: Int) throws -> RecordPlace {
        try checkLayout(layout)
        try checkCount(key, "a key")
        let g = try recordGeometry(recordBytes: recordBytes)
        let p = g.recordsPerBlock(rows: layout.rows)
        let table = key % layout.tables
        let index = key / layout.tables
        let unit = index / p
        let r = index % p
        let row = r / g.recordsPerRow
        let slot = r % g.recordsPerRow
        let firstBlock = unit * g.blocksPerRecord
        let firstColumn = firstBlock * ring + slot * g.cellsPerRecord
        let lastColumn = firstColumn + g.cellsPerRecord - 1
        if lastColumn > maxSafeInteger {
            throw RangeError("the record of key \(key) lies past column 2^53 − 1 in tables of \(layout.rows) rows")
        }
        return RecordPlace(key: key, table: table, index: index, unit: unit, row: row, slot: slot, firstBlock: firstBlock,
                           lastBlock: firstBlock + g.blocksPerRecord - 1, firstColumn: firstColumn, lastColumn: lastColumn)
    }

    /// The key of the record at a table's unit, row and slot: the inverse of `placeRecord`.
    public func keyOf(recordBytes: Int, layout: Layout, table: Int, unit: Int, row: Int, slot: Int) throws -> Int {
        try checkLayout(layout)
        let g = try recordGeometry(recordBytes: recordBytes)
        try checkCount(unit, "a unit")
        if table < 0 || table >= layout.tables { throw RangeError("no table \(table) of \(layout.tables)") }
        if row < 0 || row >= layout.rows { throw RangeError("no row \(row) of \(layout.rows)") }
        if slot < 0 || slot >= g.recordsPerRow { throw RangeError("no slot \(slot) of \(g.recordsPerRow)") }
        let index = unit * g.recordsPerBlock(rows: layout.rows) + row * g.recordsPerRow + slot
        let key = index * layout.tables + table
        if key > maxSafeInteger {
            throw RangeError("the record at unit \(unit), row \(row), slot \(slot) of table \(table) has a key past 2^53 − 1")
        }
        return key
    }

    /// The key of the record holding the cell at `row` and `column` of table `table`, or nil for a cell past the last
    /// whole record of its block's row, which holds zeros.
    public func keyAtCell(recordBytes: Int, layout: Layout, table: Int, row: Int, column: Int) throws -> Int? {
        try checkLayout(layout)
        try checkCount(column, "a column")
        let g = try recordGeometry(recordBytes: recordBytes)
        let unitWidth = g.blocksPerRecord * ring
        let unit = column / unitWidth
        let slot = (column - unit * unitWidth) / g.cellsPerRecord
        if slot >= g.recordsPerRow { return nil }
        return try keyOf(recordBytes: recordBytes, layout: layout, table: table, unit: unit, row: row, slot: slot)
    }

    /// The column blocks holding records in a table of `shape` with `records` records: ⌈records / P⌉ × S, at most the
    /// shape's.
    public func blocksHoldingRecords(recordBytes: Int, shape: Shape, records: Int) throws -> Int {
        try checkCount(records, "records")
        let g = try recordGeometry(recordBytes: recordBytes)
        let perBlock = g.recordsPerBlock(rows: shape.rows)
        let blocks = (records + perBlock - 1) / perBlock * g.blocksPerRecord
        return Swift.min(blocks, shape.cols / ring)
    }

    /// Requests to each table of a name in one call: ⌈`callRequests` / N⌉.
    public func requestsPerTable(tables: Int) throws -> Int {
        try checkCount(tables, "tables", min: 1)
        return (callRequests + tables - 1) / tables
    }
}

/// Records in table k of a name of `entries` records in `tables` tables: ⌈(entries − k) / N⌉.
public func recordsInTable(entries: Int, tables: Int, table: Int) throws -> Int {
    try checkCount(entries, "entries")
    try checkCount(tables, "tables", min: 1)
    if table < 0 || table >= tables { throw RangeError("no table \(table) of \(tables)") }
    return Swift.max(0, ceilDivide(entries - table, tables))
}

/// ⌈a / b⌉ for b > 0, also for a below 0 (as `Math.ceil`).
func ceilDivide(_ a: Int, _ b: Int) -> Int {
    a >= 0 ? (a + b - 1) / b : -((-a) / b)
}

/// The group of a tree position, and its leaf's bytes in the 8 KB group record.
public func groupOf(position: Int) throws -> GroupPlace {
    try checkCount(position, "a position")
    let group = position / groupLeaves
    let offset = position % groupLeaves
    return GroupPlace(position: position, group: group, offset: offset, firstByte: offset * leafBytes, lastByte: offset * leafBytes + leafBytes - 1)
}

/// The group records of a tree of `treeSize` leaves: ⌈treeSize / 256⌉, the last one still filling unless it is full.
public func groupCount(treeSize: Int) throws -> Int {
    try checkCount(treeSize, "a tree's size")
    return (treeSize + groupLeaves - 1) / groupLeaves
}

/// The full groups of a tree of `treeSize` leaves: ⌊treeSize / 256⌋.
public func fullGroups(treeSize: Int) throws -> Int {
    try checkCount(treeSize, "a tree's size")
    return treeSize / groupLeaves
}

/// Whether `group` is the one still filling in a tree of `treeSize` leaves (its root is the manifest's `openRoot`).
public func isOpenGroup(_ group: Int, treeSize: Int) throws -> Bool {
    try checkCount(group, "a group")
    return try group == fullGroups(treeSize: treeSize) && group < groupCount(treeSize: treeSize)
}
