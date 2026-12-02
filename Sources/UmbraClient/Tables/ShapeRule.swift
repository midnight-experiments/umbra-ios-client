// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The shape rule: the rows and columns of a table that holds a number of records, column block first. Ported from
// UmbraDB's `src/private-sync/tables/shape.ts`.
//
// - Records. A record of B bytes takes E = ⌈B / `cellBytes`⌉ cells side by side in one row, and spans S = ⌈E / `ring`⌉
//   column blocks. A row of a block holds ⌊`ring` / E⌋ records when S = 1, and one record per S blocks otherwise. With
//   `rows` rows a block (a unit of S blocks) holds P = `rows` × that many.
// - Column block first. Records fill one block, row by row, before the next block starts, so a table of n records has
//   ⌈n / P⌉ units of S blocks, at least one.
// - The rule. Among the row counts the profile allows (multiples of `ring` up to `maxRows`), the shape whose columns
//   hold the records and whose request plus answer is fewest bytes, at most `maxCells` cells. Ties go to fewer cells,
//   then to fewer rows.
// - Group tables (`paths`, `generation-paths`), whose records span two blocks, are at most `groupTableMaxBlocks` column
//   blocks wide: 4 groups a row.

/// How a record of some size lies in a table.
public struct RecordGeometry: Hashable, Sendable {
    public let recordBytes: Int
    /// E: the cells of one record.
    public let cellsPerRecord: Int
    /// S: the column blocks one record spans.
    public let blocksPerRecord: Int
    /// Records side by side in a row of one block, or 1 per S blocks when S > 1.
    public let recordsPerRow: Int

    /// P: the records one block holds at `rows` rows (one unit of S blocks when a record spans several).
    public func recordsPerBlock(rows: Int) -> Int { rows * recordsPerRow }
}

/// The most column blocks a group table spans: 4 groups a row, each group's 8,192-byte record two blocks side by side.
public let groupTableMaxBlocks = 8

extension Profile {
    /// E, S and the records a row holds, for records of `recordBytes` bytes.
    public func recordGeometry(recordBytes: Int) throws -> RecordGeometry {
        try checkCount(recordBytes, "a record's size", min: 1)
        let cellsPerRecord = (recordBytes + cellBytes - 1) / cellBytes
        let blocksPerRecord = (cellsPerRecord + ring - 1) / ring
        if ring * blocksPerRecord * ring > maxCells {
            throw RangeError("a record of \(recordBytes) bytes is larger than one table of \(maxCells) cells")
        }
        let recordsPerRow = blocksPerRecord == 1 ? ring / cellsPerRecord : 1
        return RecordGeometry(recordBytes: recordBytes, cellsPerRecord: cellsPerRecord, blocksPerRecord: blocksPerRecord, recordsPerRow: recordsPerRow)
    }

    /// The most columns a table of these records may have: `groupTableMaxBlocks` blocks for records that span several
    /// blocks (one record wide for a record wider than that), and every width `maxCells` allows for records one block
    /// wide.
    public func maxCols(for geometry: RecordGeometry) -> Int {
        if geometry.blocksPerRecord == 1 { return maxCells / ring }
        return Swift.max(groupTableMaxBlocks, geometry.blocksPerRecord) * ring
    }

    /// The columns of `records` records at `rows` rows, column block first: whole units of S blocks, at least one.
    public func colsFor(_ geometry: RecordGeometry, rows: Int, records: Int) throws -> Int {
        try checkCount(records, "records")
        let perBlock = geometry.recordsPerBlock(rows: rows)
        return Swift.max(1, (records + perBlock - 1) / perBlock) * geometry.blocksPerRecord * ring
    }

    /// The whole units of S blocks in `cols` columns.
    public func unitsOf(_ geometry: RecordGeometry, cols: Int) -> Int {
        cols / (geometry.blocksPerRecord * ring)
    }

    /// The records a table of `shape` holds, column block first.
    public func capacityOf(_ geometry: RecordGeometry, shape: Shape) -> Int {
        unitsOf(geometry, cols: shape.cols) * geometry.recordsPerBlock(rows: shape.rows)
    }

    /// The smallest table of records of `recordBytes` bytes: `ring` rows, one unit of S blocks.
    public func smallestShape(recordBytes: Int) throws -> Shape {
        let geometry = try recordGeometry(recordBytes: recordBytes)
        return Shape(rows: ring, cols: geometry.blocksPerRecord * ring)
    }

    /// The shape of one table of `records` records of `recordBytes` bytes, by the rule; nil when no shape within
    /// `maxCells`, and for group records within `groupTableMaxBlocks` blocks, holds them.
    public func shapeFor(recordBytes: Int, records: Int) throws -> Shape? {
        try checkCount(records, "records")
        let geometry = try recordGeometry(recordBytes: recordBytes)
        let widest = maxCols(for: geometry)
        var best: Shape?
        var bestCost = Int.max
        var rows = ring
        while rows <= maxRows {
            let cols = try colsFor(geometry, rows: rows, records: records)
            if rows * cols <= maxCells && cols <= widest {
                let candidate = Shape(rows: rows, cols: cols)
                let cost = try exchangeBytes(candidate)
                if best == nil || cost < bestCost || (cost == bestCost && candidate.rows * candidate.cols < best!.rows * best!.cols) {
                    best = candidate
                    bestCost = cost
                }
            }
            rows += ring
        }
        return best
    }
}
