// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The ledger's Merkle tree hash, from the ledger's own functions, for the Merkle library, which takes its hash as a
// `TreeHash`. Ported from UmbraDB's `src/ledger/merkle-hash.ts`. The functions come from the Rust library (phase 3 of
// the iOS plan joins them); this file only shapes their inputs and outputs.
//
// - `node`: `transientHash` over two field atoms, the ledger's `transient_hash(&[left, right])`. A field atom is the
//   element's little-endian bytes without their trailing zero bytes, and so is the hash it returns.
// - `leaf`: `degradeToTransient` of the stored 32-byte value, its bytes 0 to 30 as a field element.
//
// What a position of each tree stores: the Zswap commitment tree the coin commitment; the Dust commitment tree the
// Dust commitment as 32 little-endian bytes; the Dust generation tree the generation record's hash, `generationValue`,
// rewritten in place when the record's Night is spent.

/// What the hash takes from the ledger.
public protocol LedgerHashFunctions {
    /// The ledger's `transient_hash` over field atoms (each an element's little-endian bytes without trailing zeros);
    /// returns one field atom.
    func transientHash(_ atoms: [[UInt8]]) throws -> [UInt8]
    /// The ledger's `degrade_to_transient` of a stored 32-byte value: its bytes 0 to 30 as one field atom.
    func degradeToTransient(_ value: [UInt8]) throws -> [UInt8]
}

/// A Dust generation record, as the ledger's `DustGenerationInfo` gives it.
public struct GenerationRecord: Hashable, Sendable {
    /// The Night's value, in stars (a u128).
    public let value: Unsigned128
    /// The owner's Dust public key, a field element as 32 little-endian bytes.
    public let owner: [UInt8]
    /// The Night output's initial nonce: 32 bytes.
    public let nonce: [UInt8]
    /// The time the Night was spent, in seconds; nil while it is unspent (the ledger's `Timestamp::MAX`).
    public let dtime: UInt64?

    public init(value: Unsigned128, owner: [UInt8], nonce: [UInt8], dtime: UInt64?) {
        self.value = value
        self.owner = owner
        self.nonce = nonce
        self.dtime = dtime
    }
}

/// `bytes` without its trailing zero bytes: a field atom.
func fieldAtom<C: BidirectionalCollection>(_ bytes: C) -> [UInt8] where C.Element == UInt8 {
    var trimmed = Array(bytes)
    while let last = trimmed.last, last == 0 { trimmed.removeLast() }
    return trimmed
}

/// A field atom as 32 little-endian bytes.
func fieldElement(_ atom: [UInt8]) throws -> [UInt8] {
    if atom.count > nodeBytes { throw Failure("the ledger returned something other than one field element") }
    return atom + [UInt8](repeating: 0, count: nodeBytes - atom.count)
}

/// The tree hash of the ledger's functions.
public struct LedgerTreeHash: TreeHash {
    public let ledger: LedgerHashFunctions

    public init(ledger: LedgerHashFunctions) { self.ledger = ledger }

    public func leaf(_ value: [UInt8]) throws -> [UInt8] {
        if value.count != nodeBytes { throw RangeError("a stored value has \(nodeBytes) bytes, not \(value.count)") }
        return try fieldElement(ledger.degradeToTransient(value))
    }

    public func node(_ left: [UInt8], _ right: [UInt8]) throws -> [UInt8] {
        try fieldElement(ledger.transientHash([fieldAtom(left), fieldAtom(right)]))
    }
}

/// The value a generation record's position stores: the ledger's `merkle_hash`, `upgrade_from_transient` of
/// `transient_hash` over the record's field representation (value, owner, the nonce's byte 31 then its bytes 0 to 30,
/// dtime in seconds), so 32 bytes whose byte 31 is zero.
public func generationValue(_ ledger: LedgerHashFunctions, record: GenerationRecord) throws -> [UInt8] {
    if record.nonce.count != nodeBytes { throw RangeError("a generation record's nonce has \(nodeBytes) bytes, not \(record.nonce.count)") }
    if record.owner.count != nodeBytes || !FieldElement.less(record.owner, scalarFieldPrime) {
        throw RangeError("a generation record's owner is not a field element")
    }
    let atoms = [
        fieldAtom(record.value.littleEndianBytes(count: 16)!),
        fieldAtom(record.owner),
        fieldAtom(record.nonce[(nodeBytes - 1)...]),
        fieldAtom(record.nonce[0..<(nodeBytes - 1)]),
        fieldAtom(Bytes.littleEndian(record.dtime ?? .max, count: 8)),
    ]
    var hash = try fieldElement(ledger.transientHash(atoms))
    hash[nodeBytes - 1] = 0
    return hash
}
