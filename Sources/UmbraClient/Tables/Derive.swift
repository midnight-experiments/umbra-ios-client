// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// Deriving the rest: every rule that turns a manifest into what a wallet reads, on top of the table layout. The server
// and a wallet run the same functions, so they agree on every place, size and route. Ported from UmbraDB's
// `src/private-sync/tables/derive.ts`, as far as a wallet calls it.
//
// - Records of a name. `commitments`, `nullifiers` and `first-coins`: `entries`, by key. A group table (`paths`,
//   `generation-paths`): the groups of its tree, ⌈tree size / 256⌉.
// - Masks. At a sync a wallet downloads the masks of every block the masks route serves, blocks 0 to `cols` / `ring`
//   − 1, in every table of every name it queries at a sync that holds records. The list depends on the manifest alone,
//   never on a key. The nullifier table is not queried at a sync; a wallet that shows where a coin was spent downloads
//   then the masks of every block of its tables, at the height it reads, and keeps none of them after the read.
// - Files. Entry i of a file of fixed-size entries is bytes [i × `fileBytes`, (i + 1) × `fileBytes`). A group-roots
//   file holds the full groups; the group still filling has its root in `openRoot`.
// - A nullifier's entry and record. Entry i of `file/nullifiers` is the nullifier's bytes 0 to 6; record i of its
//   table, 33 bytes, is its bytes 7 to 31, the height it was spent at and the transaction's index in that block, both
//   u32 little-endian. A wallet shows a coin unspent only after two reads at different heights in which no record
//   completes its nullifier and none is unreadable.

/// Bytes of the seed and of the snapshot of every table: 32 zero bytes each.
public let setupSeedBytes = 32

/// Seconds of one day of the date map.
public let daySeconds = 86_400

/// Bytes of one entry of `spends-chunks`: where a chunk starts in `spends`, as a little-endian u64.
public let spendIndexEntryBytes = 8

/// A name's tables as the manifest publishes them, with its records' geometry.
public struct NameTables: Hashable, Sendable {
    public let name: String
    public let recordBytes: Int
    public let layout: TableLayout
    /// N.
    public let tables: Int
    public let rows: Int
    public let cols: Int
    public let geometry: RecordGeometry
    /// P: the records of one unit of S column blocks.
    public let recordsPerBlock: Int
    /// The records by key in all tables: `entries`, or the tree's groups.
    public let records: Int

    public var shape: Shape { Shape(rows: rows, cols: cols) }
    public var placement: Layout { Layout(rows: rows, tables: tables) }
}

/// One column block's masks to download.
public struct MaskPart: Hashable, Sendable {
    public let name: String
    public let table: Int
    public let block: Int
    /// The route's parts after the module's prefix: `<height>/masks/<name>/<table>/<block>`.
    public let route: String
    public init(name: String, table: Int, block: Int, route: String) {
        self.name = name
        self.table = table
        self.block = block
        self.route = route
    }
}

/// The route of one column block's masks at `height`.
public func maskRoute(height: Int, name: String, table: Int, block: Int) -> String {
    "\(height)/masks/\(name)/\(table)/\(block)"
}

/// One padded call to a name: ⌈`callRequests` / N⌉ requests to each of its N tables.
public struct PaddedCall: Hashable, Sendable {
    public let tables: Int
    public let requestsPerTable: Int
    public let requests: Int
}

/// What identifies the setup of table k: the profile, the rows, the seed and the snapshot.
public struct SetupInputs: Hashable, Sendable {
    public let profile: Profile
    public let rows: Int
    public let seed: [UInt8]
    public let snapshot: [UInt8]
}

/// A group table's tree: its groups, the full ones (the file's entries) and the one still filling.
public struct Groups: Hashable, Sendable {
    public let treeSize: Int
    /// ⌈tree size / 256⌉: the records of the table.
    public let groups: Int
    /// ⌊tree size / 256⌋: the group roots in the file.
    public let fullGroups: Int
    /// The group still filling, whose root is `openRoot`; nil when every group is full.
    public let openGroup: Int?
}

/// Where a tree position's path comes from: its group's record in the table, and the group roots above it.
public struct PathPlace: Hashable, Sendable {
    public let position: Int
    public let group: Int
    /// Its leaf's slot in the group, and the leaf's bytes in the 8 KB record.
    public let offset: Int
    public let leafBytes: Range<Int>
    /// The group's record in the table.
    public let place: RecordPlace
    /// The column block holding its leaf: the record's first block for offsets 0 to 127, its second for 128 to 255.
    public let leafBlock: Int
    /// Whether its group is the one still filling, whose root is `openRoot` rather than a file entry.
    public let open: Bool
    /// The upper siblings: group roots 0 to `fileEntries` − 1 of the file, and `openRoot` when a group is filling.
    public let fileEntries: Int
    public let openGroup: Int?
}

/// The Dust spend file's chunks and its index, `spends-chunks`.
public struct SpendChunks: Hashable, Sendable {
    public let entries: Int
    /// ⌈entries / 4,096⌉ chunks, the index's entries.
    public let chunks: Int
    public let fullChunks: Int
    /// Entries in the chunk still filling; 0 when every chunk is full.
    public let openEntries: Int
    /// Bytes of `spends-chunks`: 8 per chunk.
    public let indexBytes: Int
}

/// Where entry e of the Dust spend file is read from.
public struct SpendEntry: Hashable, Sendable {
    public let entry: Int
    /// k = ⌊e / 4,096⌋.
    public let chunk: Int
    /// Index entry k: bytes [8k, 8k + 8) of `spends-chunks`, the byte where chunk k starts in `spends`.
    public let indexBytes: Range<Int>
    /// The entries of chunk k before e, decoded and skipped.
    public let skip: Int
}

/// Where a wallet of a known date starts: the day's index in the date map, and the position in each of the two files.
public struct DateStart: Hashable, Sendable {
    /// The day it starts from: its date's day, less the step back, never below 0.
    public let day: Int
    /// The sum of the pairs 0 to `day`.
    public let positions: [Int]
}

/// A step back of up to this many days is what the client document suggests a wallet draw at each first sync.
public let suggestedStepBackDays = 30

extension Manifest {
    private func entryOf(_ name: String) throws -> (description: NameDescription, entry: NameEntry) {
        guard let entry = names[name] else { throw RangeError("the \(module.rawValue) manifest at \(height) has no name \(name)") }
        return (try describeName(module, name), entry)
    }

    /// The size of the tree behind a group table: the shielded `commitments.entries`, the Dust `paths.leaves` or
    /// `first-coins.entries`.
    public func treeSize(_ name: String) throws -> Int {
        let (description, _) = try entryOf(name)
        guard let tree = description.tree else { throw RangeError("\(name) is not a group table") }
        guard let size = try entryOf(tree.name).entry.int(tree.field) else { throw RangeError("\(tree.name) has no \(tree.field.rawValue)") }
        return size
    }

    /// The tables of `name`; throws for a name with no table, or whose table the manifest does not serve.
    public func tablesOf(_ name: String) throws -> NameTables {
        let (description, entry) = try entryOf(name)
        guard let table = try tableOfName(description) else { throw RangeError("\(name) has no table") }
        if !servesTable(name) { throw RangeError("\(name)'s table is not served at height \(height)") }
        let geometry = try profile.recordGeometry(recordBytes: table.recordBytes)
        let records = table.layout == .groups ? try groupCount(treeSize: treeSize(name)) : entry.entries!
        return NameTables(name: name, recordBytes: table.recordBytes, layout: table.layout, tables: entry.tables!, rows: entry.rows!,
                          cols: entry.cols!, geometry: geometry, recordsPerBlock: geometry.recordsPerBlock(rows: entry.rows!), records: records)
    }

    private func checkTable(_ t: NameTables, _ table: Int) throws {
        if table < 0 || table >= t.tables { throw RangeError("\(t.name) has no table \(table) of \(t.tables)") }
    }

    /// Records in table k: ⌈(records − k) / N⌉.
    public func recordsIn(_ name: String, table: Int) throws -> Int {
        let t = try tablesOf(name)
        try checkTable(t, table)
        return try recordsInTable(entries: t.records, tables: t.tables, table: table)
    }

    /// The column blocks holding records in table k: ⌈records / P⌉ × S, at most `cols` / `ring`.
    public func blocksHolding(_ name: String, table: Int) throws -> Int {
        let t = try tablesOf(name)
        try checkTable(t, table)
        return try profile.blocksHoldingRecords(recordBytes: t.recordBytes, shape: t.shape,
                                                records: recordsInTable(entries: t.records, tables: t.tables, table: table))
    }

    /// The column blocks of each table of `name` whose masks a wallet downloads: every block the masks route serves,
    /// `cols` / `ring`, the same in every table; 0 for a name with no record.
    public func blocksToDownload(_ name: String) throws -> Int {
        let t = try tablesOf(name)
        return t.records == 0 ? 0 : t.cols / profile.ring
    }

    /// The masks of every block a wallet downloads in every table of `name`, table by table.
    public func masksOf(_ name: String) throws -> [MaskPart] {
        let t = try tablesOf(name)
        let blocks = try blocksToDownload(name)
        var parts: [MaskPart] = []
        for k in 0..<t.tables {
            for b in 0..<blocks { parts.append(MaskPart(name: name, table: k, block: b, route: maskRoute(height: height, name: name, table: k, block: b))) }
        }
        return parts
    }

    /// The names of the manifest whose table it serves, in the module's order: the names a wallet may query.
    public var queryNames: [String] {
        presentNames.filter { servesTable($0) }
    }

    /// The names a wallet queries at a sync, in the module's order: every name with a table but `nullifiers` and the
    /// shielded `paths`.
    public var syncNames: [String] {
        queryNames.filter { (try? describeName(module, $0))?.readAt == .sync }
    }

    /// The names whose masks a wallet keeps current at each sync, in the module's order.
    private var maskedNames: [String] {
        queryNames.filter { (try? describeName(module, $0))?.readAt != .history }
    }

    /// The masks a wallet downloads at the manifest's height: every block the route serves, in every table of every
    /// name it queries that holds records (by default every name with a table but `nullifiers`).
    public func masksToDownload(names: [String]? = nil) throws -> [MaskPart] {
        try (names ?? maskedNames).flatMap { try masksOf($0) }
    }

    /// The masks a wallet downloads to read where a coin was spent, at the height of the manifest it reads: every block
    /// the route serves of every nullifier table.
    public func nullifierReadMasks() throws -> [MaskPart] {
        try masksOf("nullifiers")
    }

    /// Where the record of `key` lies in `name`'s tables; for `nullifiers` the key is the entry's position in its file.
    public func placeKey(_ name: String, key: Int) throws -> RecordPlace {
        let t = try tablesOf(name)
        try checkCount(key, "a key")
        if key >= t.records { throw RangeError("\(name) has \(t.records) records at height \(height), no key \(key)") }
        return try profile.placeRecord(recordBytes: t.recordBytes, layout: t.placement, key: key)
    }

    /// The call a wallet sends to `name`, whatever it reads: ⌈`callRequests` / N⌉ requests to each of its N tables.
    public func callOf(_ name: String) throws -> PaddedCall {
        let tables = try tablesOf(name).tables
        let perTable = try profile.requestsPerTable(tables: tables)
        return PaddedCall(tables: tables, requestsPerTable: perTable, requests: tables * perTable)
    }

    /// The setup inputs of table k of `name`: the same for every table of a name, the seed and snapshot zeros.
    public func setupInputs(_ name: String, table: Int) throws -> SetupInputs {
        let t = try tablesOf(name)
        try checkTable(t, table)
        return SetupInputs(profile: profile, rows: t.rows, seed: [UInt8](repeating: 0, count: setupSeedBytes),
                           snapshot: [UInt8](repeating: 0, count: setupSeedBytes))
    }

    /// The column blocks holding leaves [first, end) of a group table's tree, per table, in order: for each group
    /// holding some of them, only the half or halves they fall in.
    public func blocksOfLeaves(_ name: String, _ leaves: Range<Int>) throws -> [MaskPart] {
        let size = try treeSize(name)
        let (first, end) = (leaves.lowerBound, leaves.upperBound)
        try checkCount(first, "a position")
        try checkCount(end, "a position")
        if end > size { throw RangeError("\(name)'s tree has \(size) leaves at height \(height), no leaves [\(first), \(end))") }
        let t = try tablesOf(name)
        let perBlock = try leavesPerBlock(profile)
        let s = t.geometry.blocksPerRecord
        let every = Array(0..<s)
        func halves(_ g: Int) -> [Int] {
            every.filter { h in
                let from = g * groupLeaves + h * perBlock
                return from < end && from + perBlock > first
            }
        }
        var parts: [MaskPart] = []
        if end == first { return parts }
        let g0 = first / groupLeaves
        let g1 = (end + groupLeaves - 1) / groupLeaves
        for k in 0..<t.tables {
            let l0 = try recordsInTable(entries: g0, tables: t.tables, table: k)
            let l1 = try recordsInTable(entries: g1, tables: t.tables, table: k)
            if l1 <= l0 { continue }
            for u in (l0 / t.recordsPerBlock)...((l1 - 1) / t.recordsPerBlock) {
                let a = Swift.max(l0, u * t.recordsPerBlock)
                let b = Swift.min(l1, (u + 1) * t.recordsPerBlock)
                let touched = b - a > 2 ? every : Array(Set([a, b - 1].flatMap { halves($0 * t.tables + k) })).sorted()
                for h in touched {
                    parts.append(MaskPart(name: name, table: k, block: u * s + h, route: maskRoute(height: height, name: name, table: k, block: u * s + h)))
                }
            }
        }
        return parts
    }

    /// The groups of a group table.
    public func groupsOf(_ name: String) throws -> Groups {
        let size = try treeSize(name)
        let full = try fullGroups(treeSize: size)
        return Groups(treeSize: size, groups: try groupCount(treeSize: size), fullGroups: full,
                      openGroup: try isOpenGroup(full, treeSize: size) ? full : nil)
    }

    /// Where the path of tree position `position` comes from, in the group table `name`.
    public func pathOf(_ name: String, position: Int) throws -> PathPlace {
        let groups = try groupsOf(name)
        try checkCount(position, "a position")
        if position >= groups.treeSize { throw RangeError("\(name)'s tree has \(groups.treeSize) leaves, no position \(position)") }
        let g = try groupOf(position: position)
        let place = try placeKey(name, key: g.group)
        return PathPlace(position: position, group: g.group, offset: g.offset, leafBytes: g.firstByte..<(g.lastByte + 1), place: place,
                         leafBlock: place.firstBlock + g.offset / (try leavesPerBlock(profile)), open: g.group == groups.openGroup,
                         fileEntries: groups.fullGroups, openGroup: groups.openGroup)
    }

    /// The entries of `file/<name>`: `entries`, or the full groups for a group-roots file.
    public func fileEntries(_ name: String) throws -> Int {
        let (description, entry) = try entryOf(name)
        if description.tree != nil { return try fullGroups(treeSize: treeSize(name)) }
        guard let entries = entry.entries else { throw RangeError("\(name) has no entries") }
        return entries
    }

    private func fixedSize(_ name: String) throws -> Int {
        let (description, _) = try entryOf(name)
        guard let size = description.fileBytes else { throw RangeError("file/\(name)'s entries have no fixed size") }
        return size
    }

    /// The bytes of `file/<name>`, a file of fixed-size entries.
    public func fileLength(_ name: String) throws -> Int {
        try fileEntries(name) * fixedSize(name)
    }

    /// Entry i of `file/<name>`: bytes [i × `fileBytes`, (i + 1) × `fileBytes`).
    public func entryRange(_ name: String, entry i: Int) throws -> Range<Int> {
        let size = try fixedSize(name)
        try checkCount(i, "an entry")
        let n = try fileEntries(name)
        if i >= n { throw RangeError("file/\(name) has \(n) entries at height \(height), no entry \(i)") }
        return (i * size)..<((i + 1) * size)
    }

    /// The chunks of the Dust spend file at the manifest's height.
    public func spendChunks() throws -> SpendChunks {
        let (_, entry) = try entryOf("spends")
        let entries = entry.entries!
        let per = entry.chunkEntries!
        let chunks = (entries + per - 1) / per
        return SpendChunks(entries: entries, chunks: chunks, fullChunks: entries / per, openEntries: entries % per,
                           indexBytes: chunks * spendIndexEntryBytes)
    }

    /// How a wallet reads the Dust spend file from entry `e`: chunk k from its start, skipping the entries before e.
    public func spendEntry(_ e: Int) throws -> SpendEntry {
        let entries = try spendChunks().entries
        try checkCount(e, "an entry")
        if e >= entries { throw RangeError("the spend file has \(entries) entries at height \(height), no entry \(e)") }
        let per = names["spends"]!.chunkEntries!
        let chunk = e / per
        return SpendEntry(entry: e, chunk: chunk, indexBytes: (chunk * spendIndexEntryBytes)..<((chunk + 1) * spendIndexEntryBytes),
                          skip: e - chunk * per)
    }
}

/// The leaves of a group one column block of its record holds: `ring` × `cellBytes` / 32, 128 under `ipir-sp-1`.
public func leavesPerBlock(_ profile: Profile) throws -> Int {
    let bytes = profile.ring * profile.cellBytes
    if bytes % leafBytes != 0 { throw RangeError("a column block of \(bytes) bytes does not hold whole leaves") }
    return bytes / leafBytes
}

/// Where a wallet of date `date` (seconds since 1970-01-01 UTC) starts, from the date map's T0 and its pairs: its date's
/// day kept within 0 and the pairs' count − 1, less `stepBackDays`, at least 0, and the sum of the pairs 0 to that day.
public func dateStart(t0: Int, pairs: [[Int]], date: Int, stepBackDays: Int) throws -> DateStart {
    try checkCount(t0, "T0")
    try checkCount(date, "a date")
    try checkCount(stepBackDays, "a step back in days")
    if pairs.isEmpty { return DateStart(day: 0, positions: [0, 0]) }
    let dated = Swift.min(pairs.count - 1, Swift.max(0, floorDivide(date - t0, daySeconds)))
    let day = Swift.max(0, dated - stepBackDays)
    var a = 0, b = 0
    for j in 0...day {
        try checkCount(pairs[j][0], "a pair's value")
        try checkCount(pairs[j][1], "a pair's value")
        a += pairs[j][0]
        b += pairs[j][1]
    }
    return DateStart(day: day, positions: [a, b])
}

/// ⌊a / b⌋ for b > 0, also for a below 0 (as `Math.floor`).
func floorDivide(_ a: Int, _ b: Int) -> Int {
    a >= 0 ? a / b : -((-a + b - 1) / b)
}
