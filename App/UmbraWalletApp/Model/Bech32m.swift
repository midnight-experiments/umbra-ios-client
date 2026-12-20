// Reading a Midnight address: bech32m (BIP-350) with no length limit, its prefix and its bytes. The Send form checks
// with it that an address is a shielded address of the wallet's network holding two 32-byte keys, or an unshielded
// address of that network holding 32 bytes, as the web wallet's page does with `@scure/base` (`shieldedAddressProblem`
// and `unshieldedAddressProblem` in `src/ui/main.ts`).

import Foundation

enum Bech32m {
    private static let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
    private static let constant: UInt32 = 0x2bc8_30a3

    private static func polymod(_ values: [UInt8]) -> UInt32 {
        let generator: [UInt32] = [0x3b6a_57b2, 0x2650_8e6d, 0x1ea1_19fa, 0x3d42_33dd, 0x2a14_62b3]
        var chk: UInt32 = 1
        for v in values {
            let top = chk >> 25
            chk = (chk & 0x1ff_ffff) << 5 ^ UInt32(v)
            for i in 0..<5 where (top >> UInt32(i)) & 1 == 1 { chk ^= generator[i] }
        }
        return chk
    }

    private static func expanded(_ prefix: String) -> [UInt8] {
        let bytes = Array(prefix.utf8)
        return bytes.map { $0 >> 5 } + [0] + bytes.map { $0 & 31 }
    }

    /// The prefix and the bytes of a bech32m string; nil for one that is not bech32m (mixed case, a character outside
    /// the alphabet, a wrong checksum, padding bits set).
    static func decode(_ text: String) -> (prefix: String, bytes: [UInt8])? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased() != t && t.uppercased() != t { return nil }
        let lower = t.lowercased()
        guard let separator = lower.lastIndex(of: "1") else { return nil }
        let prefix = String(lower[..<separator])
        let data = lower[lower.index(after: separator)...]
        guard !prefix.isEmpty, data.count >= 6, prefix.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        var values: [UInt8] = []
        for c in data {
            guard let i = charset.firstIndex(of: c) else { return nil }
            values.append(UInt8(i))
        }
        guard polymod(expanded(prefix) + values) == constant else { return nil }
        // Five-bit groups to bytes; the bits left over must be fewer than 5 and zero.
        var accumulator: UInt32 = 0, bits = 0
        var out: [UInt8] = []
        for v in values.dropLast(6) {
            accumulator = accumulator << 5 | UInt32(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((accumulator >> UInt32(bits)) & 0xff))
            }
        }
        if bits >= 5 || (accumulator & ((1 << UInt32(bits)) - 1)) != 0 { return nil }
        return (prefix, out)
    }
}

/// The prefix of a shielded address of `network`.
func shieldedAddressPrefix(_ network: String) -> String {
    network == "mainnet" ? "mn_shield-addr" : "mn_shield-addr_\(network)"
}

/// What is wrong with `text` as a shielded address of `network`; nil when nothing is.
func shieldedAddressProblem(_ text: String, network: String) -> String? {
    guard let decoded = Bech32m.decode(text) else { return "The address is not a Midnight address." }
    if decoded.prefix != shieldedAddressPrefix(network) {
        return "The address is not a shielded address of \(networkLabel(network)) (it starts with \(decoded.prefix))."
    }
    if decoded.bytes.count != 64 { return "The address does not hold a shielded address's two keys." }
    return nil
}

/// The prefix of an unshielded address of `network`.
func unshieldedAddressPrefix(_ network: String) -> String {
    network == "mainnet" ? "mn_addr" : "mn_addr_\(network)"
}

/// What is wrong with `text` as an unshielded address of `network`; nil when nothing is. The web wallet's
/// `unshieldedAddressProblem`.
func unshieldedAddressProblem(_ text: String, network: String) -> String? {
    guard let decoded = Bech32m.decode(text) else { return "The address is not a Midnight address." }
    if decoded.prefix != unshieldedAddressPrefix(network) {
        return "The address is not an unshielded address of \(networkLabel(network)) (it starts with \(decoded.prefix))."
    }
    if decoded.bytes.count != 32 { return "The address does not hold an unshielded address's 32 bytes." }
    return nil
}
