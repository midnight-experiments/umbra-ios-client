// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// A 128-bit unsigned integer for the values that pass 2^64: a Dust spend's fee (below 2^128 specks) and a first coin's
// initial value (below 2^96 specks). The TypeScript holds them as `bigint`. Swift's own `UInt128` needs iOS 18 and
// macOS 15; the package supports iOS 16, so the library has its own.

/// An unsigned integer below 2^128, as two 64-bit halves.
public struct Unsigned128: Hashable, Comparable, Sendable, CustomStringConvertible, ExpressibleByIntegerLiteral {
    public let high: UInt64
    public let low: UInt64

    public static let zero = Unsigned128(high: 0, low: 0)
    public static let max = Unsigned128(high: .max, low: .max)

    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    public init(_ value: UInt64) {
        self.init(high: 0, low: value)
    }

    public init(integerLiteral value: UInt64) {
        self.init(value)
    }

    /// The value of a decimal text (digits only, no sign); nil past 2^128 − 1 or for anything but digits.
    public init?(decimal text: String) {
        guard !text.isEmpty, text.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        var value = Unsigned128.zero
        for digit in text.utf8 {
            guard let next = value.multipliedReportingNil(by: 10)?.addingReportingNil(UInt64(digit - UInt8(ascii: "0"))) else { return nil }
            value = next
        }
        self = value
    }

    /// The value of `bytes` little-endian bytes from `at` (at most 16).
    public init<C: RandomAccessCollection>(littleEndian bytes: C, at: Int = 0, count: Int) where C.Element == UInt8, C.Index == Int {
        precondition(count <= 16, "at most 16 bytes")
        let low = Bytes.readLittleEndian(bytes, at: at, count: Swift.min(count, 8))
        let high = count > 8 ? Bytes.readLittleEndian(bytes, at: at + 8, count: count - 8) : 0
        self.init(high: high, low: low)
    }

    /// The value as `count` little-endian bytes; nil when it does not fit.
    public func littleEndianBytes(count: Int) -> [UInt8]? {
        precondition(count <= 16, "at most 16 bytes")
        if count < 16 && self >= Unsigned128(1).shiftedLeft(by: 8 * count) { return nil }
        return (0..<count).map { i in i < 8 ? UInt8(truncatingIfNeeded: low >> (8 * UInt64(i))) : UInt8(truncatingIfNeeded: high >> (8 * UInt64(i - 8))) }
    }

    /// The value as a UInt64, when it fits.
    public var uint64: UInt64? { high == 0 ? low : nil }

    public static func < (a: Unsigned128, b: Unsigned128) -> Bool {
        a.high != b.high ? a.high < b.high : a.low < b.low
    }

    /// `self << bits`, the bits past 128 dropped.
    public func shiftedLeft(by bits: Int) -> Unsigned128 {
        if bits == 0 { return self }
        if bits >= 128 { return .zero }
        if bits >= 64 { return Unsigned128(high: low << UInt64(bits - 64), low: 0) }
        return Unsigned128(high: high << UInt64(bits) | low >> UInt64(64 - bits), low: low << UInt64(bits))
    }

    /// `self >> bits`.
    public func shiftedRight(by bits: Int) -> Unsigned128 {
        if bits == 0 { return self }
        if bits >= 128 { return .zero }
        if bits >= 64 { return Unsigned128(high: 0, low: high >> UInt64(bits - 64)) }
        return Unsigned128(high: high >> UInt64(bits), low: low >> UInt64(bits) | high << UInt64(64 - bits))
    }

    /// `self + other`, nil past 2^128 − 1.
    public func addingReportingNil(_ other: UInt64) -> Unsigned128? {
        let (low, carry) = self.low.addingReportingOverflow(other)
        if !carry { return Unsigned128(high: high, low: low) }
        let (high, over) = self.high.addingReportingOverflow(1)
        return over ? nil : Unsigned128(high: high, low: low)
    }

    /// `self × factor`, nil past 2^128 − 1.
    public func multipliedReportingNil(by factor: UInt64) -> Unsigned128? {
        let lowProduct = low.multipliedFullWidth(by: factor)
        let highProduct = high.multipliedFullWidth(by: factor)
        if highProduct.high != 0 { return nil }
        let (high, over) = highProduct.low.addingReportingOverflow(lowProduct.high)
        return over ? nil : Unsigned128(high: high, low: lowProduct.low)
    }

    /// The quotient and remainder of a division by a value below 2^64.
    public func quotientAndRemainder(dividingBy divisor: UInt64) -> (quotient: Unsigned128, remainder: UInt64) {
        let highQuotient = high / divisor
        let highRemainder = high % divisor
        let (lowQuotient, remainder) = divisor.dividingFullWidth((high: highRemainder, low: low))
        return (Unsigned128(high: highQuotient, low: lowQuotient), remainder)
    }

    /// The value in decimal.
    public var description: String {
        if high == 0 { return String(low) }
        var digits: [UInt8] = []
        var value = self
        while value != .zero {
            let (quotient, remainder) = value.quotientAndRemainder(dividingBy: 10)
            digits.append(UInt8(ascii: "0") + UInt8(remainder))
            value = quotient
        }
        return String(decoding: digits.reversed(), as: UTF8.self)
    }
}
