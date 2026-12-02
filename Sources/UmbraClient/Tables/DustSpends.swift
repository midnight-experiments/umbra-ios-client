// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The Dust spend file's format, as a wallet reads it: pure functions of bytes. Ported from UmbraDB's
// `src/private-sync/tables/dust-spends.ts`, the reader (the encoder is the server's).
//
// An entry is one Dust spend of the ledger era, in chain order: the first 4 bytes of the spent coin's nullifier (its
// 32-byte little-endian encoding), the time the spend declared (seconds since 1970-01-01), the fee it paid (specks,
// below 2^128) and the position of the new coin's commitment in the Dust commitment tree. Positions rise.
//
// A chunk holds up to 4,096 entries. Integers are unsigned LEB128 in their shortest form unless said otherwise:
//
// | Part | Holds |
// |---|---|
// | Magic | `PSSDUST1`, 8 bytes |
// | Header | the first entry's number in the file, the entry count, the prefix width (one byte, 4), the first entry's block height, declared time and position |
// | Prefixes | count × 4 bytes |
// | Fee list | its length, then the fees that occur more than once in the chunk, most frequent first, ties by the smaller fee |
// | Times | its byte length, then per entry the difference from the entry before, zigzag (0 for the first) |
// | Fees | its byte length, then per entry its place in the fee list plus one, or 0 followed by the fee in full |
// | Positions | its byte length, then per entry the difference from the entry before minus one (0 for the first) |
//
// A prefix match is a candidate: a wallet collects every entry that matches its coin's prefix, derives the next coin
// from each, and keeps the one whose chain the Dust commitment check confirms. The index `file/spends-chunks` is 8 bytes
// a chunk, the byte where it starts in `file/spends`, little-endian.

/// The first 8 bytes of every chunk.
public let spendMagic = "PSSDUST1"
/// Bytes of a nullifier an entry keeps: its first 4, little-endian.
public let spendPrefixBytes = 4
/// Bytes of a Dust nullifier: the field element, little-endian.
public let dustNullifierBytes = 32
/// The largest fee an entry holds: 2^128 − 1 specks.
public let spendMaxFee = Unsigned128.max

private let magicBytes = Array(spendMagic.utf8)

/// One entry of the spend file.
public struct SpendFileEntry: Hashable, Sendable {
    /// The first 4 bytes of the spent coin's nullifier.
    public let prefix: [UInt8]
    /// The time the spend declared, whole seconds since 1970-01-01T00:00:00Z.
    public let declaredTime: Int
    /// The fee it paid, in specks.
    public let fee: Unsigned128
    /// The new coin's position in the Dust commitment tree.
    public let position: Int
}

/// A decoded chunk, one column per value.
public struct SpendChunk: Hashable, Sendable {
    /// The number of its first entry in the file (0 for the file's first).
    public let first: Int
    public let count: Int
    /// The block height of its first entry.
    public let firstHeight: Int
    /// `count` × 4 bytes.
    public let prefixes: [UInt8]
    public let declaredTimes: [Int]
    public let fees: [Unsigned128]
    public let positions: [Int]
}

/// How many bytes each part of an encoded chunk takes.
public struct SpendChunkLayout: Hashable, Sendable {
    public let magicAndHeader: Int
    public let prefixes: Int
    public let feeList: Int
    public let times: Int
    public let fees: Int
    public let positions: Int
    public let total: Int
    /// Fees the fee list holds.
    public let listedFees: Int
    /// Entries whose fee is given by its place in the list.
    public let feesByPlace: Int
}

/// The first 4 bytes of a Dust nullifier given as its 32-byte little-endian encoding.
public func spendPrefixOf(nullifier: [UInt8]) throws -> [UInt8] {
    if nullifier.count != dustNullifierBytes { throw RangeError("a Dust nullifier is \(dustNullifierBytes) bytes, got \(nullifier.count) bytes") }
    return Array(nullifier[0..<spendPrefixBytes])
}

/// Decodes one chunk. Throws for bytes that are not exactly one chunk.
public func decodeSpendChunk(_ bytes: [UInt8]) throws -> SpendChunk {
    try parseSpendChunk(bytes).chunk
}

/// The bytes each part of an encoded chunk takes.
public func spendChunkLayout(_ bytes: [UInt8]) throws -> SpendChunkLayout {
    try parseSpendChunk(bytes).layout
}

/// Where the chunk that starts at byte `at` of `bytes` ends, with its header, without decoding its columns.
public func spendChunkEnd(_ bytes: [UInt8], at: Int) throws -> (first: Int, count: Int, firstHeight: Int, end: Int) {
    var r = SpendReader(bytes: bytes, at: at)
    let header = try r.header()
    _ = try r.take(header.count * spendPrefixBytes)
    let listed = try r.uint()
    for _ in 0..<listed { _ = try r.big() }
    for _ in 0..<3 { _ = try r.take(try r.uint()) }
    return (header.first, header.count, header.firstHeight, r.at)
}

/// Decodes chunks written one after another: each chunk's first entry follows the one before it, every chunk but the
/// last holds 4,096 entries, and the positions keep rising. With `chunk` k the bytes are a range of `file/spends` read
/// from chunk k's start, and the first chunk must begin at entry 4,096 k. Throws for bytes that are not whole chunks.
public func decodeSpendChunks(_ bytes: [UInt8], chunk: Int? = nil) throws -> [SpendChunk] {
    if let chunk { try whole(chunk, "the chunk a range begins at") }
    var chunks: [SpendChunk] = []
    var at = 0
    while at < bytes.count {
        let end = try spendChunkEnd(bytes, at: at).end
        let decoded = try decodeSpendChunk(Array(bytes[at..<end]))
        if let before = chunks.last {
            if before.count != spendChunkEntries {
                throw RangeError("the spend chunk at entry \(before.first) holds \(before.count) entries, not \(spendChunkEntries), and another follows it")
            }
            if decoded.first != before.first + before.count {
                throw RangeError("a spend chunk begins at entry \(decoded.first), after a chunk that ends at \(before.first + before.count)")
            }
            if decoded.positions[0] <= before.positions[before.count - 1] {
                throw RangeError("the spend chunk at entry \(decoded.first) does not continue the positions")
            }
        } else if let chunk, decoded.first != chunk * spendChunkEntries {
            throw RangeError("the range read from chunk \(chunk) begins at entry \(decoded.first), not \(chunk * spendChunkEntries)")
        }
        chunks.append(decoded)
        at = end
    }
    return chunks
}

/// Entry `i` of a chunk (0 is its first).
public func spendChunkEntry(_ chunk: SpendChunk, _ i: Int) throws -> SpendFileEntry {
    if i < 0 || i >= chunk.count { throw RangeError("a spend chunk of \(chunk.count) entries has no entry \(i)") }
    return SpendFileEntry(prefix: Array(chunk.prefixes[(i * spendPrefixBytes)..<((i + 1) * spendPrefixBytes)]),
                          declaredTime: chunk.declaredTimes[i], fee: chunk.fees[i], position: chunk.positions[i])
}

/// Every entry of `chunk` at or after its entry `from` whose prefix is `prefix`, as indexes in the chunk (add
/// `chunk.first` for the entry's number in the file). Each is a candidate.
public func findSpendPrefix(_ chunk: SpendChunk, prefix: [UInt8], from: Int = 0) throws -> [Int] {
    if prefix.count != spendPrefixBytes { throw RangeError("a searched prefix is \(spendPrefixBytes) bytes, got \(prefix.count) bytes") }
    var found: [Int] = []
    let all = chunk.prefixes
    var i = Swift.max(0, from)
    while i < chunk.count {
        let at = i * spendPrefixBytes
        if all[at] == prefix[0] && all[at + 1] == prefix[1] && all[at + 2] == prefix[2] && all[at + 3] == prefix[3] { found.append(i) }
        i += 1
    }
    return found
}

/// An entry of `file/spends-chunks`: where a chunk starts in `file/spends`, a little-endian u64.
public func spendIndexEntry(start: Int) throws -> [UInt8] {
    try whole(start, "a chunk's start")
    return Bytes.littleEndian(UInt64(start), count: spendIndexEntryBytes)
}

/// The chunk starts `file/spends-chunks` holds, from its entry `firstChunk`: the whole index with 0, or the part a
/// returning wallet reads from entry k (bytes 8 k on) with k. Chunk 0 starts at 0 and every other chunk after the one
/// before it, so a part from k > 0 begins above 0. Throws for bytes that are not whole entries, or starts that do not
/// rise.
public func spendIndexStarts(_ bytes: [UInt8], firstChunk: Int = 0) throws -> [Int] {
    try whole(firstChunk, "the chunk the index's bytes begin at")
    if bytes.count % spendIndexEntryBytes != 0 {
        throw RangeError("file/spends-chunks holds whole entries of \(spendIndexEntryBytes) bytes, got \(bytes.count)")
    }
    var starts: [Int] = []
    var at = 0
    while at < bytes.count {
        let start = Bytes.readLittleEndian(bytes, at: at, count: 8)
        if start > UInt64(maxSafeInteger) { throw RangeError("file/spends-chunks gives a start beyond 2^53: \(start)") }
        let value = Int(start)
        let chunk = firstChunk + starts.count
        let follows = !starts.isEmpty ? value > starts.last! : (chunk == 0 ? value == 0 : value > 0)
        if !follows {
            let before = !starts.isEmpty ? String(starts.last!) : (chunk == 0 ? "the file's start" : "chunk \(chunk - 1)'s start")
            throw RangeError("file/spends-chunks gives chunk \(chunk) the start \(value), which does not follow \(before)")
        }
        starts.append(value)
        at += spendIndexEntryBytes
    }
    return starts
}

// MARK: - The bytes

/// A whole number from 0 to 2^53 − 1.
@discardableResult
private func whole(_ value: Int, _ what: String) throws -> Int {
    if value < 0 || value > maxSafeInteger { throw RangeError("\(what) is a whole number from 0 to 2^53 − 1, got \(value)") }
    return value
}

private struct SpendHeader {
    let first: Int, count: Int, firstHeight: Int, declaredTime: Int, position: Int
}

private struct SpendReader {
    let bytes: [UInt8]
    var at: Int
    var end: Int

    init(bytes: [UInt8], at: Int, end: Int? = nil) {
        self.bytes = bytes
        self.at = at
        self.end = end ?? bytes.count
    }

    mutating func take(_ length: Int) throws -> Range<Int> {
        if length < 0 || at + length > end { throw RangeError("a spend chunk ends before its last part") }
        defer { at += length }
        return at..<(at + length)
    }

    mutating func byte() throws -> UInt8 {
        bytes[try take(1).lowerBound]
    }

    /// An unsigned LEB128 integer of at most 128 bits, in its shortest form.
    mutating func big() throws -> Unsigned128 {
        var value = Unsigned128.zero
        var shift = 0
        while true {
            if shift > 126 { throw RangeError("a spend chunk holds an integer wider than 128 bits") }
            let byte = try self.byte()
            let part = Unsigned128(UInt64(byte & 0x7f))
            if shift > 0 && part != .zero && part.shiftedLeft(by: shift).shiftedRight(by: shift) != part {
                throw RangeError("a spend chunk holds an integer wider than 128 bits")
            }
            value = Unsigned128(high: value.high | part.shiftedLeft(by: shift).high, low: value.low | part.shiftedLeft(by: shift).low)
            if byte & 0x80 == 0 {
                if byte == 0 && shift > 0 { throw RangeError("a spend chunk holds an integer with a padding byte") }
                return value
            }
            shift += 7
        }
    }

    mutating func uint() throws -> Int {
        let value = try big()
        guard let small = value.uint64, small <= UInt64(maxSafeInteger) else { throw RangeError("a spend chunk holds a number beyond 2^53") }
        return Int(small)
    }

    /// Zigzag: 0, 1, 2, 3, 4 become 0, −1, 1, −2, 2.
    mutating func signed() throws -> Int {
        let value = try big()
        guard let small = value.uint64 else { throw RangeError("a spend chunk holds a difference beyond 2^53") }
        let magnitude = small & 1 == 0 ? small / 2 : (small / 2) + 1
        if magnitude > UInt64(maxSafeInteger) { throw RangeError("a spend chunk holds a difference beyond 2^53") }
        return small & 1 == 0 ? Int(magnitude) : -Int(magnitude)
    }

    mutating func header() throws -> SpendHeader {
        let magic = try take(magicBytes.count)
        if !bytes[magic].elementsEqual(magicBytes) { throw RangeError("not a spend chunk: its first bytes are not \(spendMagic)") }
        let first = try uint()
        let count = try uint()
        let width = try byte()
        if width != UInt8(spendPrefixBytes) { throw RangeError("a spend chunk's prefixes are \(spendPrefixBytes) bytes, not \(width)") }
        let firstHeight = try uint()
        let declaredTime = try uint()
        let position = try uint()
        if count < 1 { throw RangeError("a spend chunk holds at least one entry") }
        if count > spendChunkEntries { throw RangeError("a spend chunk holds at most \(spendChunkEntries) entries, not \(count)") }
        return SpendHeader(first: first, count: count, firstHeight: firstHeight, declaredTime: declaredTime, position: position)
    }
}

/// Decodes exactly one chunk: its magic, header, prefixes, fee list and three columns, nothing after them.
private func parseSpendChunk(_ bytes: [UInt8]) throws -> (chunk: SpendChunk, layout: SpendChunkLayout) {
    var r = SpendReader(bytes: bytes, at: 0)
    let h = try r.header()
    let header = r.at
    let prefixes = Array(bytes[try r.take(h.count * spendPrefixBytes)])
    let afterPrefixes = r.at
    let listed = try r.uint()
    if Double(listed) > Double(h.count) / 2 { throw RangeError("a spend chunk of \(h.count) entries lists \(listed) repeated fees") }
    var list: [Unsigned128] = []
    for _ in 0..<listed { list.append(try r.big()) }
    let afterList = r.at
    func column() throws -> (reader: SpendReader, bytes: Int) {
        let start = r.at
        let length = try r.uint()
        let span = try r.take(length)
        return (SpendReader(bytes: bytes, at: span.lowerBound, end: span.upperBound), r.at - start)
    }
    var times = try column()
    var fees = try column()
    var positions = try column()
    if r.at != bytes.count { throw RangeError("a spend chunk has \(bytes.count - r.at) bytes after its last column") }
    var declaredTimes: [Int] = []
    var positionValues: [Int] = []
    var feeValues: [Unsigned128] = []
    var feesByPlace = 0
    for i in 0..<h.count {
        let step = try times.reader.signed()
        let gap = try positions.reader.uint()
        if i == 0 {
            if step != 0 || gap != 0 { throw RangeError("a spend chunk's first entry carries a difference") }
            declaredTimes.append(h.declaredTime)
            positionValues.append(h.position)
        } else {
            declaredTimes.append(try whole(declaredTimes[i - 1] + step, "a declared time"))
            positionValues.append(try whole(positionValues[i - 1] + gap + 1, "a position"))
        }
        let code = try fees.reader.uint()
        if code == 0 {
            feeValues.append(try fees.reader.big())
        } else {
            guard code - 1 < list.count else { throw RangeError("a spend chunk names fee \(code) of a list of \(list.count)") }
            feeValues.append(list[code - 1])
            feesByPlace += 1
        }
    }
    for (name, c) in [("time", times.reader), ("fee", fees.reader), ("position", positions.reader)] where c.at != c.end {
        throw RangeError("a spend chunk's \(name) column has bytes after its last entry")
    }
    let chunk = SpendChunk(first: h.first, count: h.count, firstHeight: h.firstHeight, prefixes: prefixes, declaredTimes: declaredTimes,
                           fees: feeValues, positions: positionValues)
    let layout = SpendChunkLayout(magicAndHeader: header, prefixes: afterPrefixes - header, feeList: afterList - afterPrefixes, times: times.bytes,
                                  fees: fees.bytes, positions: positions.bytes, total: bytes.count, listedFees: list.count, feesByPlace: feesByPlace)
    return (chunk, layout)
}
