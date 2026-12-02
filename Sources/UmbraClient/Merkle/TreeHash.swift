// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The shape of a ledger Merkle tree and the hash it is built with. The library takes the hash from its caller (a
// `TreeHash`) and computes none itself, so the same code runs in the wallet with the Rust library's hash and in tests
// with a stand-in. Ported from UmbraDB's `src/private-sync/merkle/hash.ts`.
//
// What the ledger does, for the Zswap commitment tree, the Dust commitment tree and the Dust generation tree alike:
// - the tree has height 32, and leaves fill its positions in order from 0;
// - a position holds a 32-byte value; its leaf is that value's bytes 0 to 30 read as a field element: `TreeHash.leaf`;
// - an inner node is Poseidon of its two children (`transient_hash(&[left, right])`): `TreeHash.node`;
// - a subtree that holds no filled position is 0 at every height and is never hashed; a node with one such child is
//   hashed with 0 in its place; so a blank tree's root is 0.
//
// Every node, leaf and root is a field element as 32 bytes, little-endian.

/// Bytes of a node, a leaf, a root and a stored value.
public let nodeBytes = 32
/// The height of every ledger tree: 2^32 positions.
public let treeDepth = 32
/// The levels inside a group: a group holds 2^8 positions.
public let groupDepth = 8
/// Positions in a group.
public let groupSize = 1 << groupDepth
/// The levels above a group's root, up to the tree's root.
public let upperDepth = treeDepth - groupDepth
/// Bytes of a group record: the 256 stored values of a group, zero where a position is not filled yet.
public let merkleGroupRecordBytes = groupSize * nodeBytes
/// The positions a tree can hold.
public let treeCapacity = 1 << treeDepth

/// The hash a tree is built with. Both functions take and give 32-byte little-endian field elements.
public protocol TreeHash {
    /// The leaf of a stored 32-byte value: in every ledger tree, its bytes 0 to 30 as a field element.
    func leaf(_ value: [UInt8]) throws -> [UInt8]
    /// Poseidon of two field elements, `transient_hash(&[left, right])`.
    func node(_ left: [UInt8], _ right: [UInt8]) throws -> [UInt8]
}

/// A new zero node: the value of an empty subtree at every height.
public func zeroNode() -> [UInt8] {
    [UInt8](repeating: 0, count: nodeBytes)
}

/// The ledger's leaf rule without the ledger: a copy of `value` with its byte 31 cleared.
public func degrade(_ value: [UInt8]) throws -> [UInt8] {
    if value.count != nodeBytes { throw RangeError("a stored value has \(nodeBytes) bytes, not \(value.count)") }
    var leaf = value
    leaf[nodeBytes - 1] = 0
    return leaf
}

func checkIndex(_ what: String, _ index: Int, _ limit: Int) throws {
    if index < 0 || index >= limit { throw RangeError("\(what) \(index) is outside 0 to \(limit - 1)") }
}

func checkNode(_ what: String, _ bytes: [UInt8]) throws {
    if bytes.count != nodeBytes { throw RangeError("\(what) has \(nodeBytes) bytes, not \(bytes.count)") }
}
