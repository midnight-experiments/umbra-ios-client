// The Rust library's free functions the wallet calls (the scan, the pads, the coin's commitment and nullifier, the tree
// hash), under names of their own: inside a type with a method of the same name, Swift's lookup would not reach the
// bindings' `scan` or `pads`, and the module `PsClient` cannot qualify them because it holds a class of the same name.
// Bytes cross as `Data`; field elements are 32 bytes little-endian; a coin's value is a decimal string.

import Foundation
import PsClient
import UmbraClient

enum RustLibrary {
    /// The indexes, relative to `entries`, of the entries whose pad 0 matches the wallet's key (one thread).
    static func scan(_ entries: Data, _ keys: WalletKeys) throws -> [UInt32] {
        try scanEntries(entries, keys)
    }

    /// The six pads of a ciphertext's point (6 × 32 bytes); nil for a point the ledger refuses.
    static func pads(_ point: [UInt8], _ keys: WalletKeys) throws -> [UInt8]? {
        try padsOf(Data(point), keys).map { [UInt8]($0) }
    }

    /// A shielded coin's commitment for a coin public key.
    static func coinCommitment(nonce: [UInt8], type: [UInt8], value: String, coinPublicKey: Data) throws -> [UInt8] {
        [UInt8](try commitmentOf(ShieldedCoin(nonce: Data(nonce), tokenType: Data(type), value: value), coinPublicKey))
    }

    /// A shielded coin's nullifier with the wallet's coin secret key.
    static func coinNullifier(nonce: [UInt8], type: [UInt8], value: String, keys: WalletKeys) throws -> [UInt8] {
        [UInt8](try nullifierOf(ShieldedCoin(nonce: Data(nonce), tokenType: Data(type), value: value), keys))
    }
}

/// The ledger's tree hash: a leaf as the ledger makes it from a stored value, a node as Poseidon of two.
public struct RustTreeHash: TreeHash {
    public init() {}
    public func leaf(_ value: [UInt8]) throws -> [UInt8] { [UInt8](try leafOf(Data(value))) }
    public func node(_ left: [UInt8], _ right: [UInt8]) throws -> [UInt8] { [UInt8](try nodeOf(Data(left), Data(right))) }
}

// The bindings' free functions, reached from file scope, where none of their names is declared.
private func scanEntries(_ entries: Data, _ keys: WalletKeys) throws -> [UInt32] { try scan(entries: entries, keys: keys) }
private func padsOf(_ point: Data, _ keys: WalletKeys) throws -> Data? { try pads(point: point, keys: keys) }
private func commitmentOf(_ coin: ShieldedCoin, _ key: Data) throws -> Data { try coinCommitment(coin: coin, coinPublicKey: key) }
private func nullifierOf(_ coin: ShieldedCoin, _ keys: WalletKeys) throws -> Data { try coinNullifier(coin: coin, keys: keys) }
private func leafOf(_ value: Data) throws -> Data { try treeLeaf(value: value) }
private func nodeOf(_ left: Data, _ right: Data) throws -> Data { try treeNode(left: left, right: right) }
