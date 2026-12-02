// An amount as a person types it in the Send form, and its base units.
//
// A phone's decimal pad shows the decimal separator of the device's region: a comma in many of them, and no dot. The
// form therefore writes a typed comma as a dot (`amountTyped`), and an amount is read with either as its decimal
// separator (`amountUnits`). No separator of thousands is read: "1,5" is one and a half, never fifteen, and text with
// more than one separator is no amount.

import Foundation

/// What the amount field shows for what was typed or pasted: every comma written as a dot.
public func amountTyped(_ text: String) -> String {
    text.replacingOccurrences(of: ",", with: ".")
}

/// A decimal amount as a token's base units, a decimal integer with no leading zero; nil for text that is no amount of
/// that many decimals. The decimal separator is one dot or one comma; digits stand on both sides of it; no other
/// character is read, a separator of thousands included.
public func amountUnits(_ text: String, decimals: Int) -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let isDigit: (Character) -> Bool = { ("0"..."9").contains($0) }
    let parts = t.split(omittingEmptySubsequences: false) { $0 == "." || $0 == "," }
    guard (1...2).contains(parts.count), let whole = parts.first, !whole.isEmpty, whole.allSatisfy(isDigit) else { return nil }
    let fraction = parts.count == 2 ? String(parts[1]) : ""
    if parts.count == 2 && (fraction.isEmpty || !fraction.allSatisfy(isDigit)) { return nil }
    if fraction.count > decimals { return nil }
    let digits = (String(whole) + fraction + String(repeating: "0", count: decimals - fraction.count)).drop { $0 == "0" }
    return digits.isEmpty ? "0" : String(digits)
}
