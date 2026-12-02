// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// Unsigned LEB128: seven bits a byte, low bits first, the high bit set on every byte but the last. Values up to
// 2^64 − 1, read only in their shortest form, so every value has one encoding. Ported from UmbraDB's
// `src/private-sync/tables/files/leb128.ts`.

/// The most bytes a value up to 2^64 − 1 takes.
private let leb128MaxBytes = 10

/// `value` as unsigned LEB128.
public func encodeLEB128(_ value: UInt64) -> [UInt8] {
    var bytes: [UInt8] = []
    var rest = value
    repeat {
        let low = UInt8(rest & 0x7f)
        rest >>= 7
        bytes.append(rest > 0 ? low | 0x80 : low)
    } while rest > 0
    return bytes
}

/// The value at `at` in `bytes` and where the next one starts. Refuses an encoding that ends with the bytes, one longer
/// than its value's shortest (a last byte of 0 after others), and a value past 2^64 − 1.
public func decodeLEB128<C: RandomAccessCollection>(_ bytes: C, at: Int) throws -> (value: UInt64, next: Int) where C.Element == UInt8, C.Index == Int {
    var value: UInt64 = 0
    var index = 0
    while true {
        if at + index >= bytes.count { throw RangeError("an unsigned LEB128 value at byte \(at) ends with the bytes") }
        if index == leb128MaxBytes { throw RangeError("an unsigned LEB128 value at byte \(at) is longer than \(leb128MaxBytes) bytes") }
        let byte = bytes[bytes.startIndex + at + index]
        let part = UInt64(byte & 0x7f)
        let shift = UInt64(7 * index)
        // Bits that would fall past bit 63 make a value past 2^64 − 1.
        let past = index == 9 ? part >> 1 != 0 : false
        value |= part << shift
        if byte & 0x80 == 0 {
            if byte == 0 && index > 0 { throw RangeError("an unsigned LEB128 value at byte \(at) is longer than its shortest form") }
            if past { throw RangeError("an unsigned LEB128 value at byte \(at) is past 2^64 − 1") }
            return (value, at + index + 1)
        }
        if past { value = .max }
        index += 1
    }
}
