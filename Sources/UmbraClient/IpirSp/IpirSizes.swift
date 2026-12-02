// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The IPIR+SP profile `ipir-sp-1` as the wallet sees it: its constants, the shapes it allows, and every byte length as
// a function of a table's shape. The same numbers as the Rust client crate's `profile` module. Ported from UmbraDB's
// `src/private-sync/ipir-sp/client/sizes.ts`.
//
// | Bytes | Formula | 2,048 × 2,048 |
// |---|---|---|
// | one request | 36 + 27,648 + ⌈49 × rows / 8⌉ | 40,228 |
// | one answer | 36 + 32 + ⌈22 × cols / 8⌉ | 5,700 |
// | a table's published masks | 36 + ⌈58 × cols / 8⌉ | 14,884 |
// | one decoded row | 2 × cols | 4,096 |
//
// A request does not depend on the column count: the setup is the one without the column count.

/// The client's view of `ipir-sp-1`.
public enum IpirSp1 {
    /// The profile's name in the manifest.
    public static let profileName = "ipir-sp-1"
    /// Ring dimension: a column block is this many columns, and rows and columns are multiples of it.
    public static let ring = 2048
    /// The most rows of a table.
    public static let maxRows = 32_768
    /// The most cells of a table.
    public static let maxCells = 1 << 30
    /// The most columns of a table: `maxCells / ring`, at 2,048 rows.
    public static let maxCols = maxCells / ring
    /// Every request, answer and mask file starts with a 4-byte magic and the 32-byte setup identifier.
    public static let headerBytes = 36
    /// Bytes of the evaluation key in each request: 2 × 2,048 coefficients of 54 bits.
    public static let keyBytes = 27_648
    /// Bits of each query coefficient, one a row.
    public static let queryBits = 49
    /// Bits of each answer coefficient, one a column.
    public static let responseBits = 22
    /// Bits of each published mask coefficient, two a column.
    public static let maskBits = 29
    /// Bytes of randomness a request draws.
    public static let randomnessBytes = 32

    /// The row counts the profile allows: 2,048, 4,096, …, 32,768.
    public static let rowCounts: [Int] = (1...(maxRows / ring)).map { $0 * ring }

    private static func isCount(_ count: Int, _ max: Int) -> Bool {
        count >= ring && count <= max && count % ring == 0
    }

    /// Why a row count is refused, or nil when the profile allows it.
    public static func rowsProblem(_ rows: Int) -> String? {
        isCount(rows, maxRows) ? nil : "a table's rows must be a multiple of \(ring) from \(ring) to \(maxRows), got \(rows)"
    }

    /// Why a column count is refused, or nil when the profile allows it.
    public static func colsProblem(_ cols: Int) -> String? {
        isCount(cols, maxCols) ? nil : "a table's columns must be a multiple of \(ring) from \(ring) to \(maxCols), got \(cols)"
    }

    /// Why a shape is refused, or nil when the profile allows it.
    public static func shapeProblem(rows: Int, cols: Int) -> String? {
        if let problem = rowsProblem(rows) ?? colsProblem(cols) { return problem }
        return rows * cols > maxCells ? "a table holds at most 2^30 cells, \(rows) × \(cols) is more" : nil
    }

    /// Bytes of one request to a table of `rows` rows.
    public static func requestBytes(rows: Int) -> Int {
        headerBytes + keyBytes + (queryBits * rows + 7) / 8
    }

    /// Bytes of one answer from a table of `cols` columns: header, the request's SHA-256, one coefficient a column.
    public static func responseBytes(cols: Int) -> Int {
        headerBytes + 32 + (responseBits * cols + 7) / 8
    }

    /// Bytes of the published masks of a table of `cols` columns.
    public static func masksBytes(cols: Int) -> Int {
        headerBytes + (2 * maskBits * cols + 7) / 8
    }

    /// Bytes of one decoded row of a table of `cols` columns: one 16-bit cell a column.
    public static func rowBytes(cols: Int) -> Int {
        2 * cols
    }
}
