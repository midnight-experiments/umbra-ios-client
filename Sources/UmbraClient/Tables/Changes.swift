// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// What changed since a wallet's copy: from the manifest it read last and the one it reads now, what it downloads
// again. It depends on the two manifests alone, never on which records are the wallet's. Ported from UmbraDB's
// `src/private-sync/tables/changes.ts`.
//
// - Files. From the count it holds to `entries` (a group-roots file: to the full groups). The Dust spend file from the
//   start of the chunk holding its next entry. The date map whole when its `etag` changed. `generation-paths`, whose
//   roots change in place, also gives back the roots of each changed unit.
// - Masks of a table whose records are appended (`commitments`, both `paths`): per table, the blocks holding the
//   records that changed; for a group table, the halves of the groups holding the new leaves.
// - Masks of a table that carries `changed` (`first-coins`, `generation-paths`): the blocks whose `changed` is above the
//   copy's height.
// - Every block new to the wallet, in every table it keeps masks of.
// - No masks of `nullifiers`, whatever changed in it.
// - Everything of a name again when its `rows`, `tables` or the profile changed, or when it serves fewer blocks than
//   the copy did, and everything of the module when `genesis` changed, or, for Dust, `eraFirstHeight`.

/// What a wallet reads of `file/<name>`; it reads with `If-Match` the name's `etag`.
public enum FileRead: Hashable, Sendable {
    /// Entries [first, end) of a file of fixed-size entries, and the same as bytes.
    case entries(entries: [Range<Int>], bytes: [Range<Int>], ifMatch: String)
    /// The Dust spend file from entry `from`: index entry `chunk` (bytes `indexBytes` of `spends-chunks`) gives where
    /// that chunk starts in `spends`; the wallet reads from there to the end and skips `skip` entries of the chunk.
    case chunks(from: Int, chunk: Int, indexBytes: Range<Int>, skip: Int, ifMatch: String)
    /// The whole file.
    case whole(ifMatch: String)
}

/// Why a name is read again.
public enum ChangeReason: String, Hashable, Sendable {
    /// The copy did not have it, or the module restarted.
    case new
    /// Its rows, tables or profile changed.
    case rebuilt
    /// Anything else.
    case updated
}

/// What a wallet reads again of one name.
public struct NameChanges: Hashable, Sendable {
    public let name: String
    public let why: ChangeReason
    /// What to read of its file; nil when nothing.
    public let file: FileRead?
    /// The masks to download at the new height.
    public let masks: [MaskPart]
}

/// Why every name is read again from the start.
public enum Restart: String, Hashable, Sendable {
    case genesis, era
}

/// What changed since a wallet's copy.
public struct Changes: Hashable, Sendable {
    /// Why every name is read again from the start: a new genesis, or a new ledger era (Dust).
    public let restart: Restart?
    /// The copy's names the wallet drops: those gone from the manifest, or all of them at a restart.
    public let dropped: [String]
    /// The names with something to read, and every new name, in the module's order.
    public let names: [NameChanges]
}

/// Ranges sorted and joined where they touch or overlap; empty ones left out.
private func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
    var out: [Range<Int>] = []
    for r in ranges.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
        if let last = out.last, r.lowerBound <= last.upperBound {
            out[out.count - 1] = last.lowerBound..<Swift.max(last.upperBound, r.upperBound)
        } else {
            out.append(r)
        }
    }
    return out
}

private func entriesRead(_ description: NameDescription, _ ranges: [Range<Int>], _ ifMatch: String) -> FileRead? {
    let entries = merged(ranges)
    if entries.isEmpty { return nil }
    let size = description.fileBytes!
    return .entries(entries: entries, bytes: entries.map { ($0.lowerBound * size)..<($0.upperBound * size) }, ifMatch: ifMatch)
}

private func grown(_ name: String, _ what: String, _ before: Int, _ after: Int) throws -> Bool {
    if after < before { throw RangeError("\(name): \(what) went from \(before) to \(after) with neither a new genesis nor a new era") }
    return after > before
}

/// The read of a name's file from entry `from` (0 for a name read whole), or nil when there is nothing new.
private func fileFrom(_ now: Manifest, _ description: NameDescription, _ from: Int, _ extra: [Range<Int>] = []) throws -> FileRead? {
    let entry = now.names[description.name]!
    if description.chunkEntries != nil {
        if entry.entries! <= from { return nil }
        let spend = try now.spendEntry(from)
        return .chunks(from: from, chunk: spend.chunk, indexBytes: spend.indexBytes, skip: spend.skip, ifMatch: entry.etag)
    }
    if description.fileBytes == nil { return .whole(ifMatch: entry.etag) }
    let end = try now.fileEntries(description.name)
    return entriesRead(description, [from..<Swift.max(from, end)] + extra, entry.etag)
}

/// Whether a wallet keeps the masks of a name's table at a sync.
private func syncedMasks(_ manifest: Manifest, _ description: NameDescription) -> Bool {
    description.tableBytes != nil && description.readAt != .history && manifest.servesTable(description.name)
}

/// Everything of a name: its file from the start and every mask it keeps at a sync.
private func everything(_ now: Manifest, _ description: NameDescription) throws -> NameChanges {
    let file = try fileFrom(now, description, 0)
    let masks = syncedMasks(now, description) ? try now.masksOf(description.name) : []
    return NameChanges(name: description.name, why: .new, file: file, masks: masks)
}

/// Per table, the blocks holding the records of keys [first, end).
private func blocksOfKeys(_ now: Manifest, _ name: String, _ keys: Range<Int>) throws -> [MaskPart] {
    let t = try now.tablesOf(name)
    let s = t.geometry.blocksPerRecord
    var parts: [MaskPart] = []
    for k in 0..<t.tables {
        let l0 = try recordsInTable(entries: keys.lowerBound, tables: t.tables, table: k)
        let l1 = try recordsInTable(entries: keys.upperBound, tables: t.tables, table: k)
        if l1 <= l0 { continue }
        for u in (l0 / t.recordsPerBlock)...((l1 - 1) / t.recordsPerBlock) {
            for b in (u * s)..<(u * s + s) {
                parts.append(MaskPart(name: name, table: k, block: b, route: maskRoute(height: now.height, name: name, table: k, block: b)))
            }
        }
    }
    return parts
}

/// Per table, the blocks a wallet downloads now and held no mask of in the copy.
private func blocksNewToWallet(_ copy: Manifest, _ now: Manifest, _ name: String) throws -> [MaskPart] {
    let b0 = try copy.blocksToDownload(name)
    let b1 = try now.blocksToDownload(name)
    var parts: [MaskPart] = []
    for k in 0..<(try now.tablesOf(name).tables) {
        if b0 >= b1 { continue }
        for b in b0..<b1 { parts.append(MaskPart(name: name, table: k, block: b, route: maskRoute(height: now.height, name: name, table: k, block: b))) }
    }
    return parts
}

/// The parts of both lists, each once (the later one kept), by table and then block.
private func joined(_ a: [MaskPart], _ b: [MaskPart]) -> [MaskPart] {
    var byKey: [String: MaskPart] = [:]
    for part in a + b { byKey["\(part.table)/\(part.block)"] = part }
    return byKey.values.sorted { $0.table != $1.table ? $0.table < $1.table : $0.block < $1.block }
}

/// The blocks a wallet downloads whose `changed` is above the copy's height.
private func changedBlocks(_ copy: Manifest, _ now: Manifest, _ name: String) throws -> [MaskPart] {
    let changed = now.names[name]!.changed!
    return try now.masksOf(name).filter { changed[$0.table][$0.block] > copy.height }
}

/// For a group table carrying `changed`, the file entries of every changed unit, across all tables, cut at the full
/// groups.
private func changedRoots(_ copy: Manifest, _ now: Manifest, _ name: String) throws -> [Range<Int>] {
    let t = try now.tablesOf(name)
    var units: [Int] = []
    for part in try changedBlocks(copy, now, name) {
        let unit = part.block / t.geometry.blocksPerRecord
        if !units.contains(unit) { units.append(unit) }
    }
    let full = try fullGroups(treeSize: now.treeSize(name))
    let span = t.recordsPerBlock * t.tables
    return units.map { u in (u * span)..<Swift.max(u * span, Swift.min((u + 1) * span, full)) }
}

private func since(_ copy: Manifest, _ now: Manifest, _ description: NameDescription) throws -> NameChanges? {
    let name = description.name
    let old = copy.names[name]!
    let entry = now.names[name]!
    let hasChanged = description.fields.contains(.changed)
    var file: FileRead?
    if description.tree != nil {
        let before = try fullGroups(treeSize: copy.treeSize(name))
        _ = try grown(name, "the tree's size", copy.treeSize(name), now.treeSize(name))
        file = try fileFrom(now, description, before, hasChanged ? changedRoots(copy, now, name) : [])
    } else if description.fileBytes == nil && description.chunkEntries == nil {
        file = entry.etag == old.etag ? nil : .whole(ifMatch: entry.etag)
    } else {
        let before = try copy.fileEntries(name)
        _ = try grown(name, "entries", before, now.fileEntries(name))
        file = try fileFrom(now, description, before)
    }
    var why = ChangeReason.updated
    var masks: [MaskPart] = []
    if syncedMasks(now, description) && !syncedMasks(copy, description) {
        // The copy's table was not served: the wallet keeps no mask of it.
        why = .rebuilt
        masks = try now.masksOf(name)
    } else if syncedMasks(now, description) {
        let t0 = try copy.tablesOf(name)
        let t1 = try now.tablesOf(name)
        let narrower = try now.blocksToDownload(name) < copy.blocksToDownload(name)
        if t0.rows != t1.rows || t0.tables != t1.tables || copy.profile.name != now.profile.name || narrower {
            why = .rebuilt
            masks = try now.masksOf(name)
        } else {
            var changed: [MaskPart] = []
            if hasChanged {
                changed = try changedBlocks(copy, now, name)
            } else if description.tree != nil {
                changed = try now.blocksOfLeaves(name, (try copy.treeSize(name))..<(try now.treeSize(name)))
            } else if entry.entries! > old.entries! {
                changed = try blocksOfKeys(now, name, old.entries!..<entry.entries!)
            }
            masks = joined(changed, try blocksNewToWallet(copy, now, name))
        }
    }
    if file == nil && masks.isEmpty { return nil }
    return NameChanges(name: name, why: why, file: file, masks: masks)
}

/// What a wallet whose copy is the manifest `copy` reads again now that the module serves `now`. Throws when the two
/// are of different modules, when `now` is older on the same chain, or when a count went down without a new genesis
/// or era.
public func changesSince(copy: Manifest, now: Manifest) throws -> Changes {
    if copy.module != now.module { throw RangeError("a \(copy.module.rawValue) copy and a \(now.module.rawValue) manifest") }
    if copy.genesis == now.genesis && now.height < copy.height {
        throw RangeError("the manifest at \(now.height) is older than the copy at \(copy.height)")
    }
    let restart: Restart? = copy.genesis != now.genesis ? .genesis : (now.module == .dust && copy.eraFirstHeight != now.eraFirstHeight ? .era : nil)
    let dropped = copy.presentNames.filter { restart != nil || now.names[$0] == nil }
    var names: [NameChanges] = []
    for description in manifestNames(now.module) {
        if now.names[description.name] == nil { continue }
        let kept = restart == nil && copy.names[description.name] != nil
        if let change = kept ? try since(copy, now, description) : try everything(now, description) { names.append(change) }
    }
    return Changes(restart: restart, dropped: dropped, names: names)
}
