// The wallet's half of a shielded output (`shielded/read-record.md`): the six pads of the entry's point, elements 1 to 5
// rebuilt from the read record, the coin decrypted as the ledger does, and its commitment recomputed with the wallet's
// own coin public key. A match of the commitments file is settled when the commitment's first 16 bytes are the
// record's. Ported from the web wallet's `src/sync/shielded-crypto.ts`; the pads and the commitment are the Rust
// library's.

import Foundation
import PsClient
import UmbraClient

/// A shielded coin as the ledger takes it: its nonce and token type, 32 bytes each, and its value (below 2^128).
public struct LedgerCoin: Hashable, Sendable {
    public let nonce: [UInt8]
    public let type: [UInt8]
    public let value: Unsigned128
}

/// The coin elements 1 to 5 (5 × 32 bytes) decrypt to under `pads` (6 × 32 bytes), or nil when a message is out of its
/// range: m1 and m3 below 2^8, m2 and m4 below 2^248, m5 below 2^128.
public func coinOf(elements: [UInt8], pads: [UInt8]) -> LedgerCoin? {
    var m: [[UInt8]] = []
    for i in 1...5 {
        let e = Array(elements[(32 * (i - 1))..<(32 * i)])
        let pad = Array(pads[(32 * i)..<(32 * i + 32)])
        m.append(Field.subtract(Field.reduce(e), Field.reduce(pad)))
    }
    func below(_ x: [UInt8], bytes: Int) -> Bool { x[bytes...].allSatisfy { $0 == 0 } }
    guard below(m[0], bytes: 1), below(m[1], bytes: 31), below(m[2], bytes: 1), below(m[3], bytes: 31), below(m[4], bytes: 16) else { return nil }
    // The ledger encodes 32 bytes as (the last byte, bytes 0 to 30).
    let nonce = Array(m[1][0..<31]) + [m[0][0]]
    let type = Array(m[3][0..<31]) + [m[2][0]]
    return LedgerCoin(nonce: nonce, type: type, value: Unsigned128(littleEndian: m[4], count: 16))
}

/// A match settled: the coin, and its whole commitment.
public struct SettledCoin: Sendable {
    public let coin: LedgerCoin
    public let commitment: [UInt8]
}

/// Settles a match of the commitments file with the record read at its position: the coin, or a reason when the record
/// is not the wallet's coin or the cells are not the record's (the caller cannot tell the two apart).
public func settleOutput(entry: [UInt8], record: [UInt8], keys: WalletKeys) throws -> Result<SettledCoin, SettleRefusal> {
    let parts = try readRecordParts(record)
    guard let elements = parts.elements else { return .failure(SettleRefusal("the record is of an output with no ciphertext")) }
    guard let pads = try RustLibrary.pads(Array(entry[0..<commitmentPointBytes]), keys) else {
        return .failure(SettleRefusal("the entry's point is not one the ledger accepts"))
    }
    guard let coin = coinOf(elements: try rebuildElements(shortened: elements, pads: pads), pads: pads) else {
        return .failure(SettleRefusal("the record does not decrypt to a coin"))
    }
    let commitment = try RustLibrary.coinCommitment(nonce: coin.nonce, type: coin.type, value: coin.value.description, coinPublicKey: keys.coinPublicKey())
    if Array(commitment[0..<parts.commitment.count]) != parts.commitment {
        return .failure(SettleRefusal("the coin's commitment is not the record's"))
    }
    return .success(SettledCoin(coin: coin, commitment: commitment))
}

/// Why a record does not settle a match.
public struct SettleRefusal: Error, Sendable {
    public let reason: String
    init(_ reason: String) { self.reason = reason }
}

/// Field elements of the BLS12-381 scalar field as 32 bytes little-endian: reduction and subtraction.
enum Field {
    /// x mod p for any 256-bit x (below 3p, since p is above 2^254: two subtractions at most).
    static func reduce(_ x: [UInt8]) -> [UInt8] {
        var v = x
        while !less(v, scalarFieldPrime) { v = sub(v, scalarFieldPrime) }
        return v
    }

    /// (a − b) mod p for a and b below p.
    static func subtract(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        less(a, b) ? add(sub(scalarFieldPrime, b), a) : sub(a, b)
    }

    /// a − b for a at least b.
    private static func sub(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        var borrow = 0
        for i in 0..<32 {
            let d = Int(a[i]) - Int(b[i]) - borrow
            out[i] = UInt8((d + 256) & 0xff)
            borrow = d < 0 ? 1 : 0
        }
        return out
    }

    /// a + b, for a sum below 2^256.
    private static func add(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        var carry = 0
        for i in 0..<32 {
            let s = Int(a[i]) + Int(b[i]) + carry
            out[i] = UInt8(s & 0xff)
            carry = s >> 8
        }
        return out
    }

    /// Whether a < b, both little-endian of 32 bytes.
    static func less(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        for i in stride(from: 31, through: 0, by: -1) where a[i] != b[i] { return a[i] < b[i] }
        return false
    }
}
