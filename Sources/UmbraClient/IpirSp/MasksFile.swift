// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// A table's masks as the IPIR+SP client loads them (`ipir-sp/request-and-answer.md`, "The masks"): the magic `RNP3`,
// the table's setup identifier, every served block's first mask in block order, then every block's second mask. The
// server publishes one block's masks at a time, with no header, so the wallet computes the identifier itself
// (`ipir-sp/setup-identifier.md`): the SHA-256 of 283 bytes that depend on the profile and the rows alone. Ported from
// the web wallet's `src/pir/masks.ts`.

/// The masks file of a table of `ipir-sp-1`, from its served column blocks' masks.
public enum MasksFile {
    /// The magic every masks file starts with.
    public static let magic = Bytes.ascii("RNP3")

    /// Bytes of one column block's masks under `ipir-sp-1`: two masks of 2,048 words of 29 bits.
    public static let blockMasksBytes = 14_848

    /// Bytes of one of a block's two masks.
    public static let halfBlockBytes = blockMasksBytes / 2

    /// The bytes the setup identifier of a table of `rows` rows hashes: 283 of them.
    public static func setupIdentifierInput(rows: Int) -> [UInt8] {
        let u64 = { (value: UInt64) in Bytes.littleEndian(value, count: 8) }
        // d, q, p, gadget bits, digits, dropped bits, sampler (Gaussian).
        let parameters: [UInt64] = [2048, 1 << 54, 1 << 16, 19, 2, 16, 0]
        return Bytes.concat(
            [Bytes.ascii("ipir-sp/native/v1/setup"), Bytes.ascii("/umbradb-without-columns-v1/"), Bytes.ascii("reinspiring-native-experimental-v1")]
                + parameters.map(u64)
                + [Bytes.ascii("/two-mask-one-key-v1/"), Bytes.ascii("/rounded-public-masks-v1/"), u64(29), u64(UInt64(rows)), u64(49), u64(22),
                   [UInt8](repeating: 0, count: 32), [UInt8](repeating: 0, count: 32)])
    }

    /// The setup identifier of an `ipir-sp-1` table of `rows` rows, without the column count: 32 bytes.
    public static func setupIdentifier(rows: Int) throws -> [UInt8] {
        let input = setupIdentifierInput(rows: rows)
        if input.count != 283 { throw Failure("the setup identifier hashes 283 bytes, built \(input.count)") }
        return Bytes.sha256(input)
    }

    /// The masks file of a table of `rows` rows from its served blocks' masks, block 0 first.
    public static func file(rows: Int, blocks: [[UInt8]]) throws -> [UInt8] {
        for (b, block) in blocks.enumerated() where block.count != blockMasksBytes {
            throw Failure("block \(b)'s masks are \(block.count) bytes, not \(blockMasksBytes)")
        }
        return Bytes.concat([magic, try setupIdentifier(rows: rows)] + blocks.map { Array($0[0..<halfBlockBytes]) }
                            + blocks.map { Array($0[halfBlockBytes...]) })
    }

    /// The served blocks' masks of a masks file: the inverse of `file`. Throws for a file of another magic, identifier or
    /// length than a table of `rows` rows and `cols` columns has.
    public static func blocks(of file: [UInt8], rows: Int, cols: Int) throws -> [[UInt8]] {
        if file.count != IpirSp1.masksBytes(cols: cols) {
            throw Failure("the masks file of \(cols) columns is \(IpirSp1.masksBytes(cols: cols)) bytes, got \(file.count)")
        }
        if Array(file[0..<4]) != magic { throw Failure("a masks file starts with RNP3") }
        if Array(file[4..<IpirSp1.headerBytes]) != (try setupIdentifier(rows: rows)) {
            throw Failure("the masks file is not of the setup of \(rows) rows")
        }
        let count = cols / IpirSp1.ring
        let body = Array(file[IpirSp1.headerBytes...])
        return (0..<count).map { b in
            Array(body[(b * halfBlockBytes)..<((b + 1) * halfBlockBytes)])
                + Array(body[((count + b) * halfBlockBytes)..<((count + b + 1) * halfBlockBytes)])
        }
    }
}
