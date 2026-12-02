// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// A record's bytes as a table's cells, and back: a wallet reads a record from the cells of its answer's row. Ported
// from UmbraDB's `src/private-sync/tables/cells.ts`, the wallet's half (the runs a server writes are not ported).
//
// A record of B bytes is E = ⌈B / 2⌉ cells of 16 bits: cell j is byte 2j (its low 8 bits) and byte 2j + 1 (its high 8
// bits), little-endian; the last cell of an odd-length record has a zero high byte. Its E cells lie side by side in
// one row, from its first column (`placeRecord`).

/// The cells of `bytes`, little-endian (cell j is bytes 2j and 2j + 1), `cells` of them (zeros after the bytes).
public func recordCells(_ bytes: [UInt8], cells: Int? = nil) throws -> [UInt16] {
    let count = cells ?? (bytes.count + 1) / 2
    try checkCount(count, "a record's cells")
    if bytes.count > 2 * count { throw RangeError("\(bytes.count) bytes do not fit \(count) cells") }
    var out = [UInt16](repeating: 0, count: count)
    let whole = bytes.count >> 1
    for j in 0..<whole { out[j] = UInt16(bytes[2 * j]) | UInt16(bytes[2 * j + 1]) << 8 }
    if bytes.count & 1 == 1 { out[whole] = UInt16(bytes[bytes.count - 1]) }
    return out
}

/// The first `length` bytes the cells hold, little-endian: the inverse of `recordCells`.
public func bytesOfCells<C: RandomAccessCollection>(_ cells: C, length: Int? = nil) throws -> [UInt8] where C.Element == UInt16, C.Index == Int {
    let count = length ?? cells.count * 2
    try checkCount(count, "a length")
    if count > cells.count * 2 { throw RangeError("\(cells.count) cells hold no \(count) bytes") }
    var out = [UInt8](repeating: 0, count: count)
    let start = cells.startIndex
    for b in 0..<count {
        let cell = cells[start + (b >> 1)]
        out[b] = b & 1 == 0 ? UInt8(cell & 0xff) : UInt8(cell >> 8)
    }
    return out
}

extension Profile {
    /// The record of `key` from the cells of its row as an answer gives them (`rowCells[c]` the cell at column c of
    /// the table): its E cells from its first column, as bytes.
    public func recordOfRow<C: RandomAccessCollection>(recordBytes: Int, layout: Layout, key: Int, rowCells: C) throws -> [UInt8]
    where C.Element == UInt16, C.Index == Int {
        let g = try recordGeometry(recordBytes: recordBytes)
        let place = try placeRecord(recordBytes: recordBytes, layout: layout, key: key)
        if place.lastColumn >= rowCells.count {
            throw RangeError("the record of key \(key) lies past the \(rowCells.count) columns of the row given")
        }
        let first = rowCells.startIndex + place.firstColumn
        return try bytesOfCells(rowCells[first..<first + g.cellsPerRecord], length: recordBytes)
    }
}
