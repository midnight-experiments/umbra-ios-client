// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The date map: `file/date-map` of a sync module, so a wallet that knows its date downloads each file from that date on
// instead of from the start. Ported from UmbraDB's `src/private-sync/tables/files/date-map.ts` (the reader, and the
// writer the server runs, which the vectors are written with).
//
// | Bytes | Hold |
// |---|---|
// | 0 to 7 | T0, u64 little-endian, seconds since 1970-01-01 UTC, rounded down: the time of the block holding the files' first entry |
// | Then, per day j = 0, 1, … | A pair of unsigned LEB128 integers, one per counter of the module: for day 0 the counters themselves, for each later day their growth since the day before |
//
// - Pointer j is the counters before the first block whose time is on or after T0 + 86,400 j: the sum of pairs 0 to j.
// - The counters are the module's two files: `mod-shielded` the commitments and the nullifiers, `mod-dust` the spends
//   and the first coins.
// - A wallet with date D reads the whole file and takes pointer j = ⌊(D − T0) / 86,400⌋, kept within 0 and the days − 1,
//   stepped back by a number of days it draws afresh at each first sync.

/// The bytes of T0, at the start of the file.
public let dateMapT0Bytes = 8

/// A pointer, or a block's counters: one count per file of the module.
public struct DateMapCounters: Hashable, Sendable {
    public let first: Int
    public let second: Int
    public init(_ first: Int, _ second: Int) {
        self.first = first
        self.second = second
    }
    public var pair: [Int] { [first, second] }
}

/// A date map, decoded.
public struct DateMap: Hashable, Sendable {
    /// Seconds since 1970-01-01 UTC.
    public let t0: Int
    /// Pointer j of each day j: the counters before the first block of the day.
    public let pointers: [DateMapCounters]
    public init(t0: Int, pointers: [DateMapCounters]) {
        self.t0 = t0
        self.pointers = pointers
    }
}

/// The date map `bytes`, decoded. Refuses a file shorter than T0 and one pair, a pair cut short, and a sum past 2^53.
public func decodeDateMap(_ bytes: [UInt8]) throws -> DateMap {
    if bytes.count <= dateMapT0Bytes { throw RangeError("a date map holds T0 and at least one day, not \(bytes.count) bytes") }
    let t0 = Bytes.readLittleEndian(bytes, at: 0, count: 8)
    if t0 > UInt64(maxSafeInteger) { throw RangeError("a date map's T0 is past 2^53 seconds") }
    var pointers: [DateMapCounters] = []
    var sums: (UInt64, UInt64) = (0, 0)
    var at = dateMapT0Bytes
    while at < bytes.count {
        let first = try decodeLEB128(bytes, at: at)
        let second = try decodeLEB128(bytes, at: first.next)
        let (a, overA) = sums.0.addingReportingOverflow(first.value)
        let (b, overB) = sums.1.addingReportingOverflow(second.value)
        if overA || overB || a > UInt64(maxSafeInteger) || b > UInt64(maxSafeInteger) {
            throw RangeError("a date map's pointer \(pointers.count) is past 2^53")
        }
        sums = (a, b)
        pointers.append(DateMapCounters(Int(a), Int(b)))
        at = second.next
    }
    return DateMap(t0: Int(t0), pointers: pointers)
}

/// The day of `date` (seconds since 1970-01-01 UTC) in `map`: ⌊(date − T0) / 86,400⌋, kept within 0 and the last day.
public func dateMapDay(_ map: DateMap, date: Int) throws -> Int {
    if date < -maxSafeInteger || date > maxSafeInteger { throw RangeError("a date is whole seconds, not \(date)") }
    return Swift.min(Swift.max(floorDivide(date - map.t0, daySeconds), 0), map.pointers.count - 1)
}

/// The pointer for `date`, stepped back `stepBackDays` days: where a wallet of that date starts each file. The day is
/// `dateMapDay`'s, less the step back, never below 0. The step back is a whole number from 0 (none by default), which a
/// wallet draws afresh at each first sync; this function draws nothing.
public func dateMapPointer(_ map: DateMap, date: Int, stepBackDays: Int = 0) throws -> DateMapCounters {
    if stepBackDays < 0 || stepBackDays > maxSafeInteger { throw RangeError("a step back in days is a whole number from 0, not \(stepBackDays)") }
    return map.pointers[Swift.max(0, try dateMapDay(map, date: date) - stepBackDays)]
}

/// A block's bytes for the date map, and the state that moves the writer past the block once committed.
public struct DateMapStep: Sendable {
    /// The bytes to append for the block: none for most blocks.
    public let bytes: [UInt8]
    fileprivate let next: DateMapWriter.State
    fileprivate let moves: Int
}

/// Writes a date map block by block: each block gives the bytes to append to the file, and moves the writer on only
/// when its step is committed, after the append. The server's; the client library has it to check the vectors' bytes.
public struct DateMapWriter: Sendable {
    fileprivate struct State: Sendable {
        let t0: Int
        let days: Int
        let pointer: DateMapCounters
        let seen: DateMapCounters
    }

    private var state: State?
    private var moves = 0

    public init() {}

    /// A writer that continues the date map `bytes` (none for a new one).
    public static func resume(_ bytes: [UInt8]) throws -> DateMapWriter {
        var writer = DateMapWriter()
        if bytes.isEmpty { return writer }
        let map = try decodeDateMap(bytes)
        let last = map.pointers[map.pointers.count - 1]
        writer.state = State(t0: map.t0, days: map.pointers.count, pointer: last, seen: last)
        return writer
    }

    /// T0; nil before the first block.
    public var t0: Int? { state?.t0 }

    /// The days written: the manifest's `entries`.
    public var days: Int { state?.days ?? 0 }

    /// The step of the next block in chain order: its time (whole seconds since 1970-01-01 UTC, rounded down) and the
    /// counters before it.
    public func block(time: Int, before: DateMapCounters) throws -> DateMapStep {
        if time < 0 || time > maxSafeInteger { throw RangeError("a block's time is whole seconds since 1970-01-01 UTC, rounded down, not \(time)") }
        for counter in [before.first, before.second] where counter < 0 || counter > maxSafeInteger {
            throw RangeError("a counter is a whole number from 0, not \(counter)")
        }
        let seen = state?.seen ?? DateMapCounters(0, 0)
        if before.first < seen.first || before.second < seen.second {
            throw RangeError("a block's counters (\(before.first), \(before.second)) are below the last block's (\(seen.first), \(seen.second))")
        }
        var bytes: [UInt8] = []
        let next: State
        if let state {
            var days = state.days
            var pointer = state.pointer
            while time >= state.t0 + daySeconds * days {
                bytes += encodeLEB128(UInt64(before.first - pointer.first)) + encodeLEB128(UInt64(before.second - pointer.second))
                pointer = before
                days += 1
            }
            next = State(t0: state.t0, days: days, pointer: pointer, seen: before)
        } else {
            bytes = Bytes.littleEndian(UInt64(time), count: dateMapT0Bytes) + encodeLEB128(UInt64(before.first)) + encodeLEB128(UInt64(before.second))
            next = State(t0: time, days: 1, pointer: before, seen: before)
        }
        return DateMapStep(bytes: bytes, next: next, moves: moves)
    }

    /// Moves the writer past the block of `step`, once its bytes are appended. Refused for a step made before the writer
    /// last moved.
    public mutating func commit(_ step: DateMapStep) throws {
        if step.moves != moves { throw Failure("this block's step was made before the writer moved: give the block again") }
        state = step.next
        moves += 1
    }
}
