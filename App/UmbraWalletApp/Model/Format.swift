// How the screens write numbers, amounts, sizes and times, as the web wallet's page writes them (`src/ui/main.ts`,
// "formatting"): thousands with commas, a token's amount from its base units with at most 8 decimals, bytes in B, kB
// or MB (and in kilobytes alone, for the status), milliseconds or seconds. Amounts are decimal strings, because a Dust
// balance in specks passes 2^64; the arithmetic on them (sum, compare, difference) is done on their digits.

import Foundation
import UmbraWallet

/// The shielded test tokens of Preprod the screens name; any other token type is shown by its first bytes, in base units.
let knownTokens: [String: (symbol: String, decimals: Int)] = [
    "087d1d5d35316e7e25a1b069ac302742547d784f46410deb4d20266fd3ea9f1f": ("twETH", 18),
    "a5c902be8fff1a0c3f10a926b24c3eaa8a93215535915b5af47d2c6a59febab5": ("twUSDC", 6),
    "ccfdc19774aea0e419bc53a6e65e0d13792e858dde64c7383ca4586aebb96975": ("pssUSD", 6),
]

/// A shielded token's symbol and decimals.
func tokenOf(_ type: String) -> (symbol: String, decimals: Int) {
    knownTokens[type] ?? ("\(type.prefix(8))…", 0)
}

/// The unshielded tokens the screens name: Night, the ledger's native token, whose type is 32 zero bytes. A shielded
/// and an unshielded type can have the same 64 digits and be two tokens, so each kind has its own list.
let knownUnshieldedTokens: [String: (symbol: String, decimals: Int)] = [
    nightTokenType: ("NIGHT", 6),
]

/// An unshielded token's symbol and decimals.
func unshieldedTokenOf(_ type: String) -> (symbol: String, decimals: Int) {
    knownUnshieldedTokens[type] ?? ("\(type.prefix(8))…", 0)
}

/// Digits with a comma every three, from the right: `1234567` → `1,234,567`.
func grouped(_ digits: String) -> String {
    var out: [Character] = []
    for (i, c) in digits.reversed().enumerated() {
        if i > 0 && i % 3 == 0 { out.append(",") }
        out.append(c)
    }
    return String(out.reversed())
}

/// An integer with commas.
func int(_ n: Int) -> String {
    n < 0 ? "-" + grouped(String(-n)) : grouped(String(n))
}

/// A decimal string without its leading zeros (`0` stays).
func trimmedDigits(_ value: String) -> String {
    let t = value.drop { $0 == "0" }
    return t.isEmpty ? "0" : String(t)
}

/// A balance in base units as an amount: the whole part with commas, and the fraction without its trailing zeros,
/// at most 8 of its digits.
func units(_ value: String, _ decimals: Int) -> String {
    let digits = trimmedDigits(value)
    if decimals == 0 { return grouped(digits) }
    let padded = String(repeating: "0", count: max(0, decimals + 1 - digits.count)) + digits
    let whole = grouped(trimmedDigits(String(padded.dropLast(decimals))))
    var fraction = String(padded.suffix(decimals))
    while fraction.hasSuffix("0") { fraction.removeLast() }
    return fraction.isEmpty ? whole : "\(whole).\(fraction.prefix(8))"
}

/// A balance in base units as a decimal amount, every digit kept and no separators: what a form field takes.
func exactUnits(_ value: String, _ decimals: Int) -> String {
    let digits = trimmedDigits(value)
    if decimals == 0 { return digits }
    let padded = String(repeating: "0", count: max(0, decimals + 1 - digits.count)) + digits
    var fraction = String(padded.suffix(decimals))
    while fraction.hasSuffix("0") { fraction.removeLast() }
    return trimmedDigits(String(padded.dropLast(decimals))) + (fraction.isEmpty ? "" : ".\(fraction)")
}

/// A decimal amount as a token's base units; nil for text that is no amount of that many decimals. A dot or a comma is
/// its decimal separator, and no separator of thousands is read (`amountUnits`).
func parseUnits(_ text: String, _ decimals: Int) -> String? {
    amountUnits(text, decimals: decimals)
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

/// The sum of two non-negative decimal integers.
func addDecimal(_ a: String, _ b: String) -> String {
    let x = Array(a.reversed()), y = Array(b.reversed())
    var out: [Character] = []
    var carry = 0
    for i in 0..<max(x.count, y.count) {
        let s = (i < x.count ? Int(String(x[i]))! : 0) + (i < y.count ? Int(String(y[i]))! : 0) + carry
        out.append(Character(String(s % 10)))
        carry = s / 10
    }
    if carry > 0 { out.append(Character(String(carry))) }
    return trimmedDigits(String(out.reversed()))
}

/// `a - b` for non-negative decimal integers with `a >= b`.
func subtractDecimal(_ a: String, _ b: String) -> String {
    let x = Array(a.reversed()), y = Array(b.reversed())
    var out: [Character] = []
    var borrow = 0
    for i in 0..<x.count {
        var d = Int(String(x[i]))! - borrow - (i < y.count ? Int(String(y[i]))! : 0)
        borrow = d < 0 ? 1 : 0
        if d < 0 { d += 10 }
        out.append(Character(String(d)))
    }
    return trimmedDigits(String(out.reversed()))
}

/// Compares two non-negative decimal integers: negative, zero or positive.
func compareDecimal(_ a: String, _ b: String) -> Int {
    let x = trimmedDigits(a), y = trimmedDigits(b)
    if x.count != y.count { return x.count < y.count ? -1 : 1 }
    return x == y ? 0 : (x < y ? -1 : 1)
}

/// Bytes in the unit that reads best: `512 B`, `44.5 kB`, `3.17 MB`.
func bytes(_ n: Int) -> String {
    n >= 1_000_000 ? String(format: "%.2f MB", Double(n) / 1e6) : n >= 1000 ? String(format: "%.1f kB", Double(n) / 1e3) : "\(n) B"
}

/// Bytes in kilobytes of 1,000 bytes, with one decimal and commas: `482.7`, `3,218.7`; the status's "KB up" and "KB
/// down".
func kilobytes(_ n: Int) -> String {
    let tenths = (max(0, n) + 50) / 100
    return "\(int(tenths / 10)).\(tenths % 10)"
}

/// Bytes sent and received as one figure in the unit of the larger: `0.42/1.34 MB U/D`.
func upDown(_ up: Int, _ down: Int) -> String {
    let most = max(up, down)
    let (unit, per, places): (String, Double, Int) = most >= 1_000_000 ? ("MB", 1e6, 2) : most >= 1000 ? ("kB", 1e3, 1) : ("B", 1, 0)
    func figure(_ n: Int) -> String { n == 0 ? "0" : String(format: "%.\(places)f", Double(n) / per) }
    return "\(figure(up))/\(figure(down)) \(unit) U/D"
}

/// Milliseconds, or seconds from one second up.
func ms(_ n: Double) -> String {
    n >= 1000 ? String(format: "%.2f s", n / 1000) : String(format: "%.0f ms", n)
}

/// A count and its noun: `1 coin`, `3 coins`.
func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
    "\(int(n)) \(n == 1 ? one : many ?? one + "s")"
}

/// An address cut for a line: its first 26 characters, an ellipsis and its last 8.
func shortAddress(_ address: String) -> String {
    address.count > 40 ? "\(address.prefix(26))…\(address.suffix(8))" : address
}

/// The `HH:MM:SS` of a time as `toISOString` writes it.
func clockOf(_ iso: String) -> String {
    let chars = Array(iso)
    return chars.count >= 19 ? String(chars[11..<19]) : iso
}
