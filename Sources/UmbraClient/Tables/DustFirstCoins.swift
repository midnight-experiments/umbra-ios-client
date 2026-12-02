// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The formats of `mod-dust`'s first coins that a wallet and the server both read: pure functions of bytes. Ported from
// UmbraDB's `src/private-sync/tables/dust-first-coins.ts`.
//
// First coins. Each Night output registered for Dust gives one first coin and one generation record. Index i is the
// i-th first coin of the ledger era, which is also generation index i.
//
// An entry of `file/first-coins`, the map: 4 bytes per first coin, bytes 0 to 3 of its owner's Dust public key as 32
// bytes little-endian. A wallet compares each entry with each of its keys and collects every match: a match is a
// candidate, settled by the record's commitment, which the wallet computes with its own key.
//
// A first-coin record, 64 bytes, read by PIR from the table `first-coins`:
//
// | Bytes | Field |
// |---|---|
// | 0 to 31 | The Night output's initial nonce |
// | 32 to 43 | The coin's initial value, u96 specks |
// | 44 to 47 | The coin's creation time, u32 seconds since 2000-01-01 |
// | 48 to 51 | The coin's position in the Dust commitment tree, u32 |
// | 52 to 59 | The Night's value, u64 stars |
// | 60 to 63 | The time the Night was spent, u32 seconds since 2000-01-01; all ones while unspent |
//
// An entry of `file/first-coins-changes`, the change log: 8 bytes per record changed in place, in chain order: the
// record's index (u32) and its new spent time (u32 seconds since 2000-01-01), little-endian.

/// Bytes of a Dust public key: a field element, little-endian.
public let dustKeyBytes = 32
/// Bytes of an entry of `file/first-coins`: the low 4 bytes of the owner's key.
public let firstCoinMapEntryBytes = 4
/// Bytes of a first-coin record.
public let firstCoinRecordBytes = 64
/// Where a record's spent time lies: bytes 60 to 63, rewritten in place when the Night is spent.
public let firstCoinSpentOffset = 60
/// Bytes of an entry of `file/first-coins-changes`.
public let firstCoinChangeBytes = 8
/// 2000-01-01T00:00:00Z in seconds since 1970-01-01: the epoch of the record's and the change log's times.
public let dustEpochUnixSeconds: UInt64 = 946_684_800
/// A record's spent time while its Night is unspent: all ones.
public let unspentTime: UInt32 = 0xffff_ffff
/// The largest time the record holds, in seconds since 2000-01-01.
public let maxDustTime: UInt32 = unspentTime - 1

/// A first coin's values, as the stored rows hold them (times in seconds since 1970).
public struct FirstCoinValues: Hashable, Sendable {
    /// The Night output's initial nonce, 32 bytes.
    public let initialNonce: [UInt8]
    /// The coin's initial value, in specks: below 2^96.
    public let initialValue: Unsigned128
    /// The coin's creation time, seconds since 1970.
    public let creationTime: UInt64
    /// The coin's position in the Dust commitment tree: below 2^32.
    public let position: UInt64
    /// The Night's value, in stars.
    public let nightValue: UInt64
    /// The time the Night was spent, seconds since 1970; nil while unspent.
    public let spentTime: UInt64?

    public init(initialNonce: [UInt8], initialValue: Unsigned128, creationTime: UInt64, position: UInt64, nightValue: UInt64, spentTime: UInt64?) {
        self.initialNonce = initialNonce
        self.initialValue = initialValue
        self.creationTime = creationTime
        self.position = position
        self.nightValue = nightValue
        self.spentTime = spentTime
    }
}

/// A record's fields, read back: the same values, the times in seconds since 1970.
public typealias FirstCoinRecordParts = FirstCoinValues

/// One entry of the change log.
public struct FirstCoinChange: Hashable, Sendable {
    /// The record's index.
    public let index: Int
    /// Its new spent time, seconds since 1970.
    public let spentTime: UInt64
    public init(index: Int, spentTime: UInt64) {
        self.index = index
        self.spentTime = spentTime
    }
}

/// One entry of the map that matches a key.
public struct FirstCoinMatch: Hashable, Sendable {
    /// The entry's index: the first coin's and its record's.
    public let index: Int
    /// Which of the keys it matches (its position in the list given).
    public let key: Int
    public init(index: Int, key: Int) {
        self.index = index
        self.key = key
    }
}

/// A value the record or a file entry cannot hold.
public struct FirstCoinRangeError: Error, CustomStringConvertible, Equatable, Sendable {
    public let message: String
    public var description: String { message }
}

/// A time in seconds since 1970 as the record's u32 since 2000-01-01. Throws for a time before 2000-01-01 or past
/// `maxDustTime` seconds after it.
public func dustTime(unixSeconds: UInt64, what: String = "a time") throws -> UInt32 {
    if unixSeconds < dustEpochUnixSeconds || unixSeconds - dustEpochUnixSeconds > UInt64(maxDustTime) {
        throw FirstCoinRangeError(message: "\(what), \(unixSeconds) seconds since 1970, is outside 2000-01-01 to \(maxDustTime) seconds after it")
    }
    return UInt32(unixSeconds - dustEpochUnixSeconds)
}

/// A record's u32 time since 2000-01-01 as seconds since 1970; nil for `unspentTime`.
public func unixTime(dust: UInt32) -> UInt64? {
    dust == unspentTime ? nil : UInt64(dust) + dustEpochUnixSeconds
}

/// The 4 bytes a record's spent time takes: all ones for nil (unspent).
public func spentTimeBytes(_ spentTime: UInt64?) throws -> [UInt8] {
    let value = try spentTime.map { try dustTime(unixSeconds: $0, what: "the Night's spent time") } ?? unspentTime
    return Bytes.littleEndian(UInt64(value), count: 4)
}

/// A first coin's 64-byte record. Throws for a value the record cannot hold.
public func firstCoinRecord(_ values: FirstCoinValues) throws -> [UInt8] {
    if values.initialNonce.count != 32 { throw RangeError("the initial nonce is 32 bytes, got \(values.initialNonce.count)") }
    guard let value = values.initialValue.littleEndianBytes(count: 12) else {
        throw FirstCoinRangeError(message: "the initial value, \(values.initialValue), is outside 0 to 79228162514264337593543950335")
    }
    if values.position >= 1 << 32 { throw FirstCoinRangeError(message: "the commitment position, \(values.position), is outside 0 to 4294967295") }
    return values.initialNonce + value
        + Bytes.littleEndian(UInt64(try dustTime(unixSeconds: values.creationTime, what: "the creation time")), count: 4)
        + Bytes.littleEndian(values.position, count: 4) + Bytes.littleEndian(values.nightValue, count: 8) + (try spentTimeBytes(values.spentTime))
}

/// A record's fields. Throws for a record of another length than 64 bytes.
public func firstCoinRecordParts(_ record: [UInt8]) throws -> FirstCoinRecordParts {
    if record.count != firstCoinRecordBytes { throw RangeError("a first-coin record is \(firstCoinRecordBytes) bytes, got \(record.count)") }
    return FirstCoinValues(
        initialNonce: Array(record[0..<32]), initialValue: Unsigned128(littleEndian: record, at: 32, count: 12),
        creationTime: Bytes.readLittleEndian(record, at: 44, count: 4) + dustEpochUnixSeconds, position: Bytes.readLittleEndian(record, at: 48, count: 4),
        nightValue: Bytes.readLittleEndian(record, at: 52, count: 8),
        spentTime: unixTime(dust: UInt32(Bytes.readLittleEndian(record, at: firstCoinSpentOffset, count: 4))))
}

/// The map's entry of a first coin: bytes 0 to 3 of its owner's key, 32 bytes little-endian.
public func firstCoinMapEntry(owner: [UInt8]) throws -> [UInt8] {
    if owner.count != dustKeyBytes { throw RangeError("a Dust public key is 32 bytes, got \(owner.count)") }
    return Array(owner[0..<firstCoinMapEntryBytes])
}

/// Every entry of `map` (a range of `file/first-coins` whose first entry is index `first`) equal to a key's entry, in
/// index order: never only the first. Each is a candidate the record settles.
public func firstCoinMatches(_ map: [UInt8], keys: [[UInt8]], first: Int = 0) throws -> [FirstCoinMatch] {
    if map.count % firstCoinMapEntryBytes != 0 {
        throw RangeError("a range of file/first-coins is whole entries of \(firstCoinMapEntryBytes) bytes, got \(map.count)")
    }
    var wanted: [UInt32: [Int]] = [:]
    for (k, key) in keys.enumerated() {
        let entry = try firstCoinMapEntry(owner: key)
        wanted[UInt32(Bytes.readLittleEndian(entry, at: 0, count: 4)), default: []].append(k)
    }
    var matches: [FirstCoinMatch] = []
    map.withUnsafeBufferPointer { m in
        var at = 0
        while at < m.count {
            let word = UInt32(m[at]) | UInt32(m[at + 1]) << 8 | UInt32(m[at + 2]) << 16 | UInt32(m[at + 3]) << 24
            if let found = wanted[word] {
                for key in found { matches.append(FirstCoinMatch(index: first + at / firstCoinMapEntryBytes, key: key)) }
            }
            at += firstCoinMapEntryBytes
        }
    }
    return matches
}

/// The change log's entry of record `index` spent at `spentTime` (seconds since 1970).
public func firstCoinChange(index: Int, spentTime: UInt64) throws -> [UInt8] {
    if index < 0 || index >= 1 << 32 { throw FirstCoinRangeError(message: "a record's index is a u32, got \(index)") }
    return Bytes.littleEndian(UInt64(index), count: 4) + Bytes.littleEndian(UInt64(try dustTime(unixSeconds: spentTime, what: "the Night's spent time")), count: 4)
}

/// The entries of a range of the change log, in chain order. Throws for a range that is not whole entries.
public func firstCoinChanges(_ range: [UInt8]) throws -> [FirstCoinChange] {
    if range.count % firstCoinChangeBytes != 0 {
        throw RangeError("a range of file/first-coins-changes is whole entries of \(firstCoinChangeBytes) bytes, got \(range.count)")
    }
    var changes: [FirstCoinChange] = []
    var at = 0
    while at < range.count {
        guard let time = unixTime(dust: UInt32(Bytes.readLittleEndian(range, at: at + 4, count: 4))) else {
            throw RangeError("the change log's entry \(at / firstCoinChangeBytes) of the range holds the unspent mark")
        }
        changes.append(FirstCoinChange(index: Int(Bytes.readLittleEndian(range, at: at, count: 4)), spentTime: time))
        at += firstCoinChangeBytes
    }
    return changes
}

/// A wallet's reading of a range of the change log: the entries of its own `indexes`, in chain order. The last one of
/// an index is its current spent time.
public func firstCoinChangesOf(_ range: [UInt8], indexes: Set<Int>) throws -> [FirstCoinChange] {
    try firstCoinChanges(range).filter { indexes.contains($0.index) }
}

/// `record` with its spent time set to `spentTime` (seconds since 1970; nil for unspent): a copy.
public func withSpentTime(_ record: [UInt8], spentTime: UInt64?) throws -> [UInt8] {
    _ = try firstCoinRecordParts(record)
    var out = record
    out.replaceSubrange(firstCoinSpentOffset..<firstCoinSpentOffset + 4, with: try spentTimeBytes(spentTime))
    return out
}
