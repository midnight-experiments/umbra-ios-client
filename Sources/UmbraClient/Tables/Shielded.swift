// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The formats of `mod-shielded`'s files and records that a wallet and the server both read: pure functions of bytes.
// Ported from UmbraDB's `src/private-sync/tables/shielded.ts`, and the nullifier entry and record of `derive.ts`.
//
// An entry of `file/commitments` is 36 bytes per shielded output, in tree order: the first 36 bytes of the output's
// 224-byte ciphertext, the sender's point (32 bytes) and the first 4 bytes of element 0, which equals the first pad
// `Poseidon(k, 0)`. A wallet computes the pad from the point with its encryption secret and compares 4 bytes: a match
// is a candidate, settled by the output's record. An output with no ciphertext has an entry of 36 zero bytes.
//
// A read record is 98 bytes per shielded output, record p for tree position p, read by PIR from the table of
// `commitments`: the commitment's first 16 bytes, then elements 1 to 5 of the ciphertext shortened to 82 bytes
// (element 1's low byte, element 2 whole, element 3's low byte, element 4 whole, element 5's low 16 bytes). A wallet
// rebuilds the five elements from its pads (`rebuildElements`), decrypts the coin, recomputes its commitment and
// compares the 16 bytes.

/// Bytes of a shielded output's ciphertext: the point, then six elements of 32 bytes.
public let outputCiphertextBytes = 224
/// Bytes of the point at the start of a ciphertext and of an entry.
public let commitmentPointBytes = 32
/// Bytes of element 0 an entry keeps after the point.
public let commitmentTagBytes = 4
/// Bytes of one entry of `file/commitments`.
public let commitmentEntryBytes = commitmentPointBytes + commitmentTagBytes
/// Bytes of a shielded output's commitment.
public let outputCommitmentBytes = 32
/// Bytes of a ciphertext's element: a field element, little-endian.
public let ciphertextElementBytes = 32
/// The BLS12-381 scalar field's prime, as 32 little-endian bytes.
public let scalarFieldPrime: [UInt8] = try! Bytes.fromHex("01000000fffffffffe5bfeff02a4bd5305d8a10908d83933487d9d2953a7ed73")
/// Bytes of the commitment a read record keeps: its first 16.
public let readRecordCommitmentBytes = 16
/// Elements 1 to 5 as a read record keeps them, in order: the element and its low bytes kept.
public let readRecordElements: [(element: Int, kept: Int)] = [(1, 1), (2, 32), (3, 1), (4, 32), (5, 16)]
/// Bytes of the shortened elements 1 to 5.
public let readRecordElementBytes = readRecordElements.reduce(0) { $0 + $1.kept }
/// Bytes of one read record.
public let readRecordBytes = readRecordCommitmentBytes + readRecordElementBytes

/// The parts of an entry a wallet's scan takes.
public struct CommitmentEntryParts: Hashable, Sendable {
    /// The ciphertext's point, its 32-byte compressed encoding.
    public let point: [UInt8]
    /// The first 4 bytes of element 0 (little-endian, as the element is).
    public let tag: [UInt8]
}

/// The parts of a read record a wallet takes.
public struct ReadRecordParts: Hashable, Sendable {
    /// The output's commitment's first 16 bytes.
    public let commitment: [UInt8]
    /// Elements 1 to 5 shortened, 82 bytes; nil for an output with no ciphertext (82 zero bytes).
    public let elements: [UInt8]?
}

/// The entry of an output in `file/commitments`: its ciphertext's first 36 bytes, or 36 zero bytes for an output with
/// no ciphertext (nil). Throws for a ciphertext of another length than 224 bytes.
public func commitmentEntry(ciphertext: [UInt8]?) throws -> [UInt8] {
    guard let ciphertext else { return [UInt8](repeating: 0, count: commitmentEntryBytes) }
    if ciphertext.count != outputCiphertextBytes {
        throw RangeError("a shielded output's ciphertext is \(outputCiphertextBytes) bytes, got \(ciphertext.count)")
    }
    return Array(ciphertext[0..<commitmentEntryBytes])
}

/// The point and 4 bytes of an entry; nil for an entry of 36 zero bytes (an output with no ciphertext, which a scan
/// skips). Throws for an entry of another length than 36 bytes.
public func commitmentEntryParts<C: RandomAccessCollection>(_ entry: C) throws -> CommitmentEntryParts? where C.Element == UInt8, C.Index == Int {
    if entry.count != commitmentEntryBytes { throw RangeError("an entry of file/commitments is \(commitmentEntryBytes) bytes, got \(entry.count)") }
    if entry.allSatisfy({ $0 == 0 }) { return nil }
    let bytes = Array(entry)
    return CommitmentEntryParts(point: Array(bytes[0..<commitmentPointBytes]), tag: Array(bytes[commitmentPointBytes...]))
}

/// The read record of an output: its commitment's first 16 bytes, then elements 1 to 5 of its ciphertext shortened, or
/// 82 zero bytes for an output with no ciphertext (nil).
public func readRecord(commitment: [UInt8], ciphertext: [UInt8]?) throws -> [UInt8] {
    if commitment.count != outputCommitmentBytes {
        throw RangeError("a shielded output's commitment is \(outputCommitmentBytes) bytes, got \(commitment.count)")
    }
    var record = [UInt8](repeating: 0, count: readRecordBytes)
    record.replaceSubrange(0..<readRecordCommitmentBytes, with: commitment[0..<readRecordCommitmentBytes])
    guard let ciphertext else { return record }
    if ciphertext.count != outputCiphertextBytes {
        throw RangeError("a shielded output's ciphertext is \(outputCiphertextBytes) bytes, got \(ciphertext.count)")
    }
    var at = readRecordCommitmentBytes
    for (element, kept) in readRecordElements {
        let from = commitmentPointBytes + element * ciphertextElementBytes
        record.replaceSubrange(at..<at + kept, with: ciphertext[from..<from + kept])
        at += kept
    }
    return record
}

/// The commitment's 16 bytes and the shortened elements of a read record; no elements when they are 82 zero bytes.
/// Throws for a record of another length than 98 bytes.
public func readRecordParts(_ record: [UInt8]) throws -> ReadRecordParts {
    if record.count != readRecordBytes { throw RangeError("a read record is \(readRecordBytes) bytes, got \(record.count)") }
    let commitment = Array(record[0..<readRecordCommitmentBytes])
    let elements = Array(record[readRecordCommitmentBytes...])
    return ReadRecordParts(commitment: commitment, elements: elements.allSatisfy { $0 == 0 } ? nil : elements)
}

/// Elements 1 to 5 whole, 5 × 32 bytes little-endian, from a read record's shortened elements and the ciphertext's six
/// pads (6 × 32 bytes, pad i = `Poseidon(k, i)` little-endian). An element kept whole is copied; one kept to its low b
/// bytes is `pad + m` in the field, where `m = (low − pad) mod 2^(8b)`. Pads that are not the ciphertext's give other
/// elements, not an error. Throws for inputs of other lengths.
public func rebuildElements(shortened: [UInt8], pads: [UInt8]) throws -> [UInt8] {
    if shortened.count != readRecordElementBytes { throw RangeError("a read record's elements are \(readRecordElementBytes) bytes, got \(shortened.count)") }
    if pads.count != 6 * ciphertextElementBytes { throw RangeError("a ciphertext's pads are \(6 * ciphertextElementBytes) bytes, got \(pads.count)") }
    var out = [UInt8](repeating: 0, count: 5 * ciphertextElementBytes)
    var at = 0
    for (element, kept) in readRecordElements {
        let low = Array(shortened[at..<at + kept])
        at += kept
        let to = (element - 1) * ciphertextElementBytes
        if kept == ciphertextElementBytes {
            out.replaceSubrange(to..<to + kept, with: low)
            continue
        }
        let pad = Array(pads[element * ciphertextElementBytes..<(element + 1) * ciphertextElementBytes])
        // m = (low − pad) mod 2^(8 kept), byte by byte with a borrow.
        var message = [UInt8](repeating: 0, count: ciphertextElementBytes)
        var borrow = 0
        for i in 0..<kept {
            let d = Int(low[i]) - Int(pad[i]) - borrow
            message[i] = UInt8((d + 256) & 0xff)
            borrow = d < 0 ? 1 : 0
        }
        out.replaceSubrange(to..<to + ciphertextElementBytes, with: FieldElement.addModPrime(pad, message))
    }
    return out
}

/// Arithmetic on 32-byte little-endian field elements of the BLS12-381 scalar field, as far as the record formats need.
enum FieldElement {
    /// (a + b) mod p, for a and b each below p (or b below 2^128): their sum is below 2p, so one subtraction at most.
    static func addModPrime(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var sum = [UInt8](repeating: 0, count: 33)
        var carry = 0
        for i in 0..<32 {
            let s = Int(a[i]) + Int(b[i]) + carry
            sum[i] = UInt8(s & 0xff)
            carry = s >> 8
        }
        sum[32] = UInt8(carry)
        let prime = scalarFieldPrime + [0]
        if !less(sum, prime) {
            var borrow = 0
            for i in 0..<33 {
                let d = Int(sum[i]) - Int(prime[i]) - borrow
                sum[i] = UInt8((d + 256) & 0xff)
                borrow = d < 0 ? 1 : 0
            }
        }
        return Array(sum[0..<32])
    }

    /// Whether the little-endian number `a` is below `b`, both of one length.
    static func less(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        for i in stride(from: a.count - 1, through: 0, by: -1) where a[i] != b[i] { return a[i] < b[i] }
        return false
    }
}

// MARK: - The nullifier file and table

/// Bytes of a nullifier.
public let nullifierBytes = 32
/// Bytes of an entry of `file/nullifiers`: a nullifier's first 7.
public let nullifierEntryBytes = 7

/// Where a nullifier record's fields lie, as byte ranges of its 33 bytes.
public enum NullifierRecordLayout {
    /// Bytes 7 to 31 of the nullifier: its first 7 are its entry of `file/nullifiers`.
    public static let nullifier = 0..<25
    /// The height it was spent at, u32 little-endian.
    public static let height = 25..<29
    /// The transaction's index in that block, u32 little-endian.
    public static let transactionIndex = 29..<33
    public static let bytes = 33
    /// The bytes its cells hold under `ipir-sp-1`: 17 cells of 2 bytes, the 33 then a zero.
    public static let cellsBytes = 34
}

/// Where a nullifier was spent, from its record.
public struct NullifierSpend: Hashable, Sendable {
    public let height: UInt32
    public let transactionIndex: UInt32
    public init(height: UInt32, transactionIndex: UInt32) {
        self.height = height
        self.transactionIndex = transactionIndex
    }
}

/// The record a wallet read at a position whose entry matched its nullifier: its 33 bytes, or the 34 of its cells.
public struct NullifierRecordAt: Hashable, Sendable {
    public let position: Int
    public let record: [UInt8]
    public init(position: Int, record: [UInt8]) {
        self.position = position
        self.record = record
    }
}

/// Where a coin was spent: the position of its nullifier's entry, and its record's height and transaction.
public struct NullifierSpendAt: Hashable, Sendable {
    public let position: Int
    public let height: UInt32
    public let transactionIndex: UInt32
    public init(position: Int, height: UInt32, transactionIndex: UInt32) {
        self.position = position
        self.height = height
        self.transactionIndex = transactionIndex
    }
}

private func checkNullifier(_ nullifier: [UInt8]) throws {
    if nullifier.count != nullifierBytes { throw RangeError("a nullifier is \(nullifierBytes) bytes, got \(nullifier.count)") }
}

/// The entry of `file/nullifiers` of a nullifier: its first 7 bytes, which a wallet compares with its coins'.
public func nullifierEntry(_ nullifier: [UInt8]) throws -> [UInt8] {
    try checkNullifier(nullifier)
    return Array(nullifier[0..<nullifierEntryBytes])
}

/// The 33-byte record of a nullifier spent at `height`, in transaction `transactionIndex` of that block.
public func nullifierRecord(_ nullifier: [UInt8], height: UInt32, transactionIndex: UInt32) throws -> [UInt8] {
    try checkNullifier(nullifier)
    return Array(nullifier[nullifierEntryBytes..<nullifierBytes]) + Bytes.littleEndian(UInt64(height), count: 4)
        + Bytes.littleEndian(UInt64(transactionIndex), count: 4)
}

/// Where `nullifier` was spent, from `record` (its 33 bytes, or the 34 bytes its 17 cells decode to, whose last byte is
/// zero); nil when the record's first 25 bytes are not bytes 7 to 31 of the nullifier. Throws for a record of another
/// length, or whose 34th byte is not zero.
public func readNullifierRecord(_ record: [UInt8], nullifier: [UInt8]) throws -> NullifierSpend? {
    try checkNullifier(nullifier)
    let size = NullifierRecordLayout.bytes
    if record.count != size && record.count != NullifierRecordLayout.cellsBytes {
        throw RangeError("a nullifier record is \(size) bytes, or the \(NullifierRecordLayout.cellsBytes) of its cells, got \(record.count)")
    }
    if record[size...].contains(where: { $0 != 0 }) { throw RangeError("the bytes of a nullifier record's last cell past its \(size) are zero") }
    if !record[NullifierRecordLayout.nullifier].elementsEqual(nullifier[nullifierEntryBytes..<nullifierBytes]) { return nil }
    return NullifierSpend(height: UInt32(Bytes.readLittleEndian(record, at: NullifierRecordLayout.height.lowerBound, count: 4)),
                          transactionIndex: UInt32(Bytes.readLittleEndian(record, at: NullifierRecordLayout.transactionIndex.lowerBound, count: 4)))
}

/// Every entry of a range of `file/nullifiers` equal to `nullifier`'s first 7 bytes: their positions, in order.
/// `entries` is the range's bytes, whole entries, its first being entry `first` of the file.
public func nullifierMatches(_ entries: [UInt8], nullifier: [UInt8], first: Int = 0) throws -> [Int] {
    try checkNullifier(nullifier)
    try checkCount(first, "an entry")
    if entries.count % nullifierEntryBytes != 0 {
        throw RangeError("a range of file/nullifiers is whole entries of \(nullifierEntryBytes) bytes, got \(entries.count) bytes")
    }
    var matches: [Int] = []
    entries.withUnsafeBufferPointer { e in
        var at = 0, i = first
        while at < e.count {
            var equal = true
            var b = 0
            while b < nullifierEntryBytes && equal {
                equal = e[at + b] == nullifier[b]
                b += 1
            }
            if equal { matches.append(i) }
            at += nullifierEntryBytes
            i += 1
        }
    }
    return matches
}

/// A coin settled from the records at every position its nullifier's 7 bytes matched: the one record whose 25 bytes
/// complete the nullifier gives where it was spent. nil when none does: this read places no spend. Cells that are no
/// record (the 34th byte not zero) count as a record that does not complete the nullifier, and their position is given
/// to `unread`. A read in which nothing completes the nullifier and no position was given is clean; the wallet shows
/// the coin unspent only after two clean reads at different heights. Throws when two records complete the nullifier,
/// for a position given twice, and for a record of another length.
public func settleNullifier(_ nullifier: [UInt8], records: [NullifierRecordAt], unread: ((Int) -> Void)? = nil) throws -> NullifierSpendAt? {
    try checkNullifier(nullifier)
    var seen = Set<Int>()
    var spent: NullifierSpendAt?
    for at in records {
        try checkCount(at.position, "a position")
        if seen.contains(at.position) { throw RangeError("the record at position \(at.position) is given twice") }
        seen.insert(at.position)
        if at.record.count == NullifierRecordLayout.cellsBytes && at.record[NullifierRecordLayout.bytes...].contains(where: { $0 != 0 }) {
            unread?(at.position)
            continue
        }
        guard let spend = try readNullifierRecord(at.record, nullifier: nullifier) else { continue }
        if let spent {
            throw RangeError("the records at positions \(spent.position) and \(at.position) both complete the nullifier, which is spent once")
        }
        spent = NullifierSpendAt(position: at.position, height: spend.height, transactionIndex: spend.transactionIndex)
    }
    return spent
}
