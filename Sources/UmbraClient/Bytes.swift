// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// Byte helpers shared by the client library and the wallet: hex, concatenation, little-endian integers and SHA-256.
// Ported from the web wallet's `src/lib/bytes.ts`.

import CryptoKit
import Foundation

/// Byte helpers: hex, comparison, concatenation, little-endian integers and SHA-256.
public enum Bytes {
    private static let hexDigits = Array("0123456789abcdef".utf8)

    /// The bytes as lower-case hex.
    public static func hex<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        var out = [UInt8]()
        out.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            out.append(hexDigits[Int(byte >> 4)])
            out.append(hexDigits[Int(byte & 0x0f)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The bytes of `hex` (upper or lower case), `length` of them when given. Throws for text that is not hex.
    public static func fromHex(_ hex: String, length: Int? = nil) throws -> [UInt8] {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { throw RangeError("not hex: an odd number of digits") }
        var out = [UInt8](repeating: 0, count: digits.count / 2)
        for i in 0..<out.count {
            guard let high = nibble(digits[2 * i]), let low = nibble(digits[2 * i + 1]) else { throw RangeError("not hex") }
            out[i] = high << 4 | low
        }
        if let length, out.count != length { throw RangeError("expected \(length) bytes of hex, got \(out.count)") }
        return out
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return c - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    /// Whether `hex` is lower-case hex of `bytes` bytes (64 digits for 32 bytes).
    public static func isLowerHex(_ hex: String, bytes: Int) -> Bool {
        let digits = Array(hex.utf8)
        return digits.count == 2 * bytes
            && digits.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
    }

    /// The parts laid end to end.
    public static func concat(_ parts: [[UInt8]]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(parts.reduce(0) { $0 + $1.count })
        for part in parts { out.append(contentsOf: part) }
        return out
    }

    /// `count` bytes of `value`, little-endian.
    public static func littleEndian(_ value: UInt64, count: Int = 8) -> [UInt8] {
        (0..<count).map { i in i < 8 ? UInt8(truncatingIfNeeded: value >> (8 * UInt64(i))) : 0 }
    }

    /// The unsigned integer of `count` little-endian bytes from `at` (at most 8).
    public static func readLittleEndian<C: RandomAccessCollection>(_ bytes: C, at: Int, count: Int) -> UInt64 where C.Element == UInt8, C.Index == Int {
        precondition(count <= 8, "at most 8 bytes")
        var value: UInt64 = 0
        let start = bytes.startIndex + at
        for i in stride(from: count - 1, through: 0, by: -1) { value = value << 8 | UInt64(bytes[start + i]) }
        return value
    }

    /// The SHA-256 of the bytes.
    public static func sha256<D: DataProtocol>(_ bytes: D) -> [UInt8] {
        Array(SHA256.hash(data: bytes))
    }

    /// The SHA-256 of the bytes, as lower-case hex.
    public static func sha256Hex<D: DataProtocol>(_ bytes: D) -> String {
        hex(sha256(bytes))
    }

    /// Whether `hex` is 64 zero digits.
    public static func isZeroHex(_ hex: String) -> Bool {
        hex.utf8.count == 64 && hex.utf8.allSatisfy { $0 == UInt8(ascii: "0") }
    }

    /// The bytes of an ASCII text.
    public static func ascii(_ text: String) -> [UInt8] {
        Array(text.utf8)
    }
}
