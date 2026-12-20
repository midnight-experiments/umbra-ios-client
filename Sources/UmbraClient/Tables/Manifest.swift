// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The manifest: one JSON document per sync module per height, holding only what a wallet cannot compute; everything
// else follows from it by the rules of `Derive.swift`. Ported from UmbraDB's `src/private-sync/tables/manifest.ts`.
//
// - Described once, as data. `manifestNames` gives each name of each sync module, its fields and its file and table
//   sizes. The parser, the writer and the derivation rules read it.
// - Canonical for given values. The writer gives one writing for one set of values: the keys in a fixed order (the top
//   level, then the names in the module's order, then each name's fields in `NameField` order), compact JSON with no
//   final newline, integers as JSON numbers, hashes, roots and etags as 64 lower-case hex digits, `blockTime` as
//   `YYYY-MM-DDTHH:MM:SSZ`, and the Dust parameters as decimal strings, since they are 64-bit.
// - Strict. The parser refuses an unknown `format` or key, a profile this code does not implement, a missing or
//   mistyped field, a field the name must not have, values that contradict each other, more tables than a call has
//   requests, a file longer than 2^53 − 1 bytes, and a text with a key written twice in one object.
// - A table not served. A name whose table the server stopped serving keeps its file: its entry then has its file's
//   fields only, the table's (`tableFields`) absent together.
//
// The checks that relate one field to another give the TypeScript's messages word for word; a field of the wrong type
// is named with its path and what was expected, in words close to the TypeScript's schema library's.

/// The manifest format this code reads and writes.
public let manifestFormat = 1

/// Entries a chunk of the Dust spend file holds, fixed by the format.
public let spendChunkEntries = 4096

/// The two sync modules. The raw value is the module's name: its identity in a manifest's checks, in a file's `etag`
/// (`FileEtagContext.module`) and in what the wallet shows and reports. A path or a topic is built from `area`, never
/// from the name.
public enum SyncModule: String, Hashable, Sendable, CaseIterable {
    case shielded = "mod-shielded"
    case dust = "mod-dust"

    /// The area the module's routes and topic are served under: `/<area>/…` and `<area>.generations`.
    public var area: String {
        switch self {
        case .shielded: return "shielded"
        case .dust: return "dust"
        }
    }
}

/// Every field a name may have, in the canonical order.
public enum NameField: String, Hashable, Sendable, CaseIterable {
    case fileBytes, chunkEntries, tableBytes, entries, leaves, tables, rows, cols, root, openRoot, changed, etag
}

/// When a wallet queries a name's table: at a sync, to spend, or to show where a coin was spent.
public enum ReadAt: String, Hashable, Sendable {
    case sync, spend, history
}

/// What the manifest holds for one name of one sync module, and what its file and table are.
public struct NameDescription: Hashable, Sendable {
    public let module: SyncModule
    public let name: String
    /// Its fields, in the canonical order; each is required (a table's may be absent together).
    public let fields: [NameField]
    /// Bytes of one entry of `file/<name>`, when its entries have a fixed size.
    public let fileBytes: Int?
    /// Entries per chunk, for the Dust spend file (its entries vary in size).
    public let chunkEntries: Int?
    /// Bytes of one record of `query/<name>`, when the name has a table.
    public let tableBytes: Int?
    /// For a group table: the name and field that give its tree's size.
    public let tree: (name: String, field: NameField)?
    /// For a name with a table, when a wallet queries it.
    public let readAt: ReadAt?
    /// What `file/<name>` holds, for the client document.
    public let file: String
    /// What a record's key is, when the name has a table.
    public let key: String?

    public static func == (a: NameDescription, b: NameDescription) -> Bool { a.module == b.module && a.name == b.name }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(module)
        hasher.combine(name)
    }
}

/// The fields of a name's table: present together, or absent together when the table is not served.
public let tableFields: [NameField] = [.tableBytes, .tables, .rows, .cols, .changed]

private let recordTable: [NameField] = [.fileBytes, .tableBytes, .entries, .tables, .rows, .cols]
private let groupTable: [NameField] = [.fileBytes, .tableBytes, .tables, .rows, .cols, .root, .openRoot]

/// The names of both sync modules, in each module's canonical order.
public let manifestNameDescriptions: [NameDescription] = [
    NameDescription(module: .shielded, name: "commitments", fields: recordTable + [.etag], fileBytes: 36, chunkEntries: nil, tableBytes: 98,
                    tree: nil, readAt: .sync, file: "One entry per shielded output, in tree order: the ciphertext's point and 4 bytes of element 0",
                    key: "The tree position"),
    NameDescription(module: .shielded, name: "nullifiers", fields: recordTable + [.etag], fileBytes: 7, chunkEntries: nil, tableBytes: 33,
                    tree: nil, readAt: .history, file: "The first 7 bytes of each shielded nullifier, in chain order",
                    key: "The entry's position in `file/nullifiers`"),
    NameDescription(module: .shielded, name: "paths", fields: groupTable + [.etag], fileBytes: 32, chunkEntries: nil, tableBytes: 8192,
                    tree: ("commitments", .entries), readAt: .spend,
                    file: "The root of each full group of 256 commitments of the shielded tree", key: "The group, ⌊position / 256⌋"),
    NameDescription(module: .shielded, name: "date-map", fields: [.entries, .etag], fileBytes: nil, chunkEntries: nil, tableBytes: nil,
                    tree: nil, readAt: nil, file: "The date map: a start time and one pair of positions a day", key: nil),
    NameDescription(module: .dust, name: "spends", fields: [.chunkEntries, .entries, .etag], fileBytes: nil, chunkEntries: spendChunkEntries,
                    tableBytes: nil, tree: nil, readAt: nil,
                    file: "The Dust spend file: compressed chunks of 4,096 entries (its index is `spends-chunks`)", key: nil),
    NameDescription(module: .dust, name: "paths", fields: [.fileBytes, .tableBytes, .leaves, .tables, .rows, .cols, .root, .openRoot, .etag],
                    fileBytes: 32, chunkEntries: nil, tableBytes: 8192, tree: ("paths", .leaves), readAt: .sync,
                    file: "The root of each full group of 256 commitments of the Dust commitment tree", key: "The group, ⌊position / 256⌋"),
    NameDescription(module: .dust, name: "first-coins", fields: recordTable + [.changed, .etag], fileBytes: 4, chunkEntries: nil, tableBytes: 64,
                    tree: nil, readAt: .sync,
                    file: "The first-coins map: 4 bytes per first coin (the start of its owner's Dust public key)",
                    key: "The map index (the generation index)"),
    NameDescription(module: .dust, name: "first-coins-changes", fields: [.fileBytes, .entries, .etag], fileBytes: 8, chunkEntries: nil,
                    tableBytes: nil, tree: nil, readAt: nil,
                    file: "The first-coins change log: each first-coin record changed in place, its index and new spent time", key: nil),
    NameDescription(module: .dust, name: "generation-paths", fields: groupTable + [.changed, .etag], fileBytes: 32, chunkEntries: nil,
                    tableBytes: 8192, tree: ("first-coins", .entries), readAt: .sync,
                    file: "The root of each full group of 256 leaves of the generation tree (changed in place)",
                    key: "The group of the generation index"),
    NameDescription(module: .dust, name: "date-map", fields: [.entries, .etag], fileBytes: nil, chunkEntries: nil, tableBytes: nil,
                    tree: nil, readAt: nil, file: "The date map: a start time and one pair of positions a day", key: nil),
]

/// The names of a sync module, in its canonical order.
public func manifestNames(_ module: SyncModule) -> [NameDescription] {
    manifestNameDescriptions.filter { $0.module == module }
}

/// The description of a name of a module; throws for a name the module does not have.
public func describeName(_ module: SyncModule, _ name: String) throws -> NameDescription {
    guard let found = manifestNameDescriptions.first(where: { $0.module == module && $0.name == name }) else {
        throw RangeError("\(module.rawValue) has no name \(name)")
    }
    return found
}

/// The table of a described name (its record size, layout and default chunk), or nil for a file alone.
public func tableOfName(_ description: NameDescription) throws -> NamedTable? {
    description.tableBytes == nil ? nil : try namedTable(module: description.module, name: description.name)
}

/// The Dust parameters in force at the height (each a 64-bit unsigned integer; decimal strings in the JSON).
public struct DustParameters: Hashable, Sendable {
    public let nightDustRatio: UInt64
    public let generationDecayRate: UInt64
    public let dustGracePeriodSeconds: UInt64
    public init(nightDustRatio: UInt64, generationDecayRate: UInt64, dustGracePeriodSeconds: UInt64) {
        self.nightDustRatio = nightDustRatio
        self.generationDecayRate = generationDecayRate
        self.dustGracePeriodSeconds = dustGracePeriodSeconds
    }
}

/// What the manifest holds for one name: the fields its description gives, each present, but the table's when the
/// table is not served.
public struct NameEntry: Hashable, Sendable {
    public var fileBytes: Int?
    public var chunkEntries: Int?
    public var tableBytes: Int?
    public var entries: Int?
    public var leaves: Int?
    public var tables: Int?
    public var rows: Int?
    public var cols: Int?
    public var root: String?
    public var openRoot: String?
    /// Per table, per served column block (`cols / ring` of them), the last height at which any cell of the block
    /// changed.
    public var changed: [[Int]]?
    public var etag: String

    public init(fileBytes: Int? = nil, chunkEntries: Int? = nil, tableBytes: Int? = nil, entries: Int? = nil, leaves: Int? = nil,
                tables: Int? = nil, rows: Int? = nil, cols: Int? = nil, root: String? = nil, openRoot: String? = nil,
                changed: [[Int]]? = nil, etag: String) {
        self.fileBytes = fileBytes
        self.chunkEntries = chunkEntries
        self.tableBytes = tableBytes
        self.entries = entries
        self.leaves = leaves
        self.tables = tables
        self.rows = rows
        self.cols = cols
        self.root = root
        self.openRoot = openRoot
        self.changed = changed
        self.etag = etag
    }

    /// A field's value when it is an integer field.
    public func int(_ field: NameField) -> Int? {
        switch field {
        case .fileBytes: return fileBytes
        case .chunkEntries: return chunkEntries
        case .tableBytes: return tableBytes
        case .entries: return entries
        case .leaves: return leaves
        case .tables: return tables
        case .rows: return rows
        case .cols: return cols
        default: return nil
        }
    }

    /// Whether `field` is present.
    public func has(_ field: NameField) -> Bool {
        switch field {
        case .root: return root != nil
        case .openRoot: return openRoot != nil
        case .changed: return changed != nil
        case .etag: return true
        default: return int(field) != nil
        }
    }
}

/// A sync module's manifest at one height.
public struct Manifest: Hashable, Sendable {
    /// The module whose route served it; the JSON does not repeat it.
    public let module: SyncModule
    public let format: Int
    public let genesis: String
    public let height: Int
    public let blockHash: String
    public let blockTime: String
    public let oldestHeight: Int
    public let globalTtl: Int
    /// Dust only: the first height of the ledger era served.
    public let eraFirstHeight: Int?
    /// Dust only.
    public let parameters: DustParameters?
    public let profile: Profile
    /// The names present, by name.
    public let names: [String: NameEntry]

    public init(module: SyncModule, format: Int, genesis: String, height: Int, blockHash: String, blockTime: String, oldestHeight: Int,
                globalTtl: Int, eraFirstHeight: Int?, parameters: DustParameters?, profile: Profile, names: [String: NameEntry]) {
        self.module = module
        self.format = format
        self.genesis = genesis
        self.height = height
        self.blockHash = blockHash
        self.blockTime = blockTime
        self.oldestHeight = oldestHeight
        self.globalTtl = globalTtl
        self.eraFirstHeight = eraFirstHeight
        self.parameters = parameters
        self.profile = profile
        self.names = names
    }

    /// The names present, in the module's order.
    public var presentNames: [String] {
        manifestNames(module).map(\.name).filter { names[$0] != nil }
    }

    /// Whether the manifest serves `name`'s table at its height: the name is present, has a table, and its entry holds
    /// the table's fields.
    public func servesTable(_ name: String) -> Bool {
        guard let entry = names[name], let description = try? describeName(module, name) else { return false }
        return servesTableIn(description, entry)
    }
}

/// A manifest the parser or the writer refuses, with every problem found as `path: problem`.
public struct ManifestError: Error, CustomStringConvertible, Equatable, Sendable {
    public let issues: [String]
    public init(_ issues: [String]) { self.issues = issues }
    public var description: String { "invalid manifest: \(issues.joined(separator: "; "))" }
}

/// Whether a name's entry serves its table: its table's fields are all present.
func servesTableIn(_ description: NameDescription, _ entry: NameEntry) -> Bool {
    let fields = description.fields.filter { tableFields.contains($0) }
    return !fields.isEmpty && fields.allSatisfy { entry.has($0) }
}

private let topFields = ["format", "genesis", "height", "blockHash", "blockTime", "oldestHeight", "globalTtl", "eraFirstHeight", "parameters", "profile"]
private let profileFields = ["name", "ring", "cellBytes", "maxRows", "maxCells", "callRequests"]
private let parameterFields = ["nightDustRatio", "generationDecayRate", "dustGracePeriodSeconds"]

/// Reads the manifest of `module` from its JSON text. Refuses, with a `ManifestError`, anything but a manifest of this
/// format, of one of `profiles`, with exactly its names' fields, and a text with a key written twice in one object.
public func parseManifest(_ module: SyncModule, _ text: String, profiles: [Profile] = [.ipirSp1]) throws -> Manifest {
    let parsed: ParsedJSON
    do {
        parsed = try JSON.parse(text)
    } catch let error as JSONSyntaxError {
        throw ManifestError(["(manifest): not JSON: \(error.message)"])
    }
    if !parsed.keysWrittenTwice.isEmpty { throw ManifestError(parsed.keysWrittenTwice.map { "\($0): written twice in one object" }) }
    return try manifestFromJSON(module, parsed.value, profiles: profiles)
}

/// Reads the manifest of `module` from a JSON value already parsed.
public func parseManifest(_ module: SyncModule, json: JSONValue, profiles: [Profile] = [.ipirSp1]) throws -> Manifest {
    try manifestFromJSON(module, json, profiles: profiles)
}

// MARK: - The schema

private struct Issues {
    var list: [String] = []
    mutating func add(_ path: [String], _ message: String) {
        list.append("\(path.isEmpty ? "(manifest)" : path.joined(separator: ".")): \(message)")
    }
}

private func kind(_ value: JSONValue?) -> String {
    switch value {
    case nil: return "undefined"
    case .null?: return "null"
    case .bool?: return "boolean"
    case .number?: return "number"
    case .string?: return "string"
    case .array?: return "array"
    case .object?: return "object"
    }
}

/// The checks of one field's value; each adds its problems to `issues`.
private enum FieldRule {
    case count, atLeastOne, hex, time, literal(Int), changed, string, u64

    func check(_ value: JSONValue?, _ path: [String], _ issues: inout Issues) {
        switch self {
        case .count, .atLeastOne:
            guard let number = value?.number else { return issues.add(path, "Invalid input: expected number, received \(kind(value))") }
            guard let int = number.safeInteger else { return issues.add(path, "Invalid input: expected int, received number") }
            var min = 0
            if case .atLeastOne = self { min = 1 }
            if int < min { issues.add(path, "Too small: expected number to be >=\(min)") }
        case let .literal(expected):
            if value?.number?.safeInteger != expected { issues.add(path, "Invalid input: expected \(expected)") }
        case .hex:
            guard let s = value?.string else { return issues.add(path, "Invalid input: expected string, received \(kind(value))") }
            if !Bytes.isLowerHex(s, bytes: 32) { issues.add(path, "64 lower-case hex digits") }
        case .time:
            guard let s = value?.string else { return issues.add(path, "Invalid input: expected string, received \(kind(value))") }
            if !isTimeText(s) { issues.add(path, "YYYY-MM-DDTHH:MM:SSZ") } else if !isRealTime(s) { issues.add(path, "a real time") }
        case .string:
            if value?.string == nil { issues.add(path, "Invalid input: expected string, received \(kind(value))") }
        case .u64:
            guard let s = value?.string else { return issues.add(path, "Invalid input: expected string, received \(kind(value))") }
            let digits = Array(s.utf8)
            let decimal = !digits.isEmpty && digits.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) } && (digits.count == 1 || digits[0] != UInt8(ascii: "0"))
            if !decimal { issues.add(path, "a decimal integer") } else if UInt64(s) == nil { issues.add(path, "at most 2^64 − 1") }
        case .changed:
            guard let lists = value?.array else { return issues.add(path, "Invalid input: expected array, received \(kind(value))") }
            for (k, list) in lists.enumerated() {
                guard let heights = list.array else {
                    issues.add(path + [String(k)], "Invalid input: expected array, received \(kind(list))")
                    continue
                }
                for (b, height) in heights.enumerated() { FieldRule.count.check(height, path + [String(k), String(b)], &issues) }
            }
        }
    }
}

/// Whether `s` is `YYYY-MM-DDTHH:MM:SSZ`.
private func isTimeText(_ s: String) -> Bool {
    let b = Array(s.utf8)
    let pattern = Array("dddd-dd-ddTdd:dd:ddZ".utf8)
    guard b.count == pattern.count else { return false }
    for (c, p) in zip(b, pattern) {
        if p == UInt8(ascii: "d") {
            if !(UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) { return false }
        } else if c != p {
            return false
        }
    }
    return true
}

/// Whether a `YYYY-MM-DDTHH:MM:SSZ` text names a real time (no 30 February, no hour 24), as `Date.parse` and
/// `toISOString` give it back unchanged.
private func isRealTime(_ s: String) -> Bool {
    let b = Array(s.utf8)
    func number(_ from: Int, _ count: Int) -> Int { b[from..<from + count].reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) } }
    let (year, month, day, hour, minute, second) = (number(0, 4), number(5, 2), number(8, 2), number(11, 2), number(14, 2), number(17, 2))
    guard (1...12).contains(month), hour < 24, minute < 60, second < 60 else { return false }
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    return (1...days).contains(day)
}

/// The rules of a strict object's fields; an object with a key not among them, or a field that breaks its rule, is
/// refused. Optional fields may be absent.
private func checkObject(_ value: JSONValue?, _ path: [String], _ rules: [(String, FieldRule, Bool)], _ issues: inout Issues) {
    guard let members = value?.members else { return issues.add(path, "Invalid input: expected object, received \(kind(value))") }
    for (key, rule, optional) in rules {
        let field = value?[key]
        if field == nil && optional { continue }
        rule.check(field, path + [key], &issues)
    }
    let unknown = members.map(\.0).filter { key in !rules.contains { $0.0 == key } }
    if unknown.count == 1 { issues.add(path, "Unrecognized key: \"\(unknown[0])\"") }
    if unknown.count > 1 { issues.add(path, "Unrecognized keys: \(unknown.map { "\"\($0)\"" }.joined(separator: ", "))") }
}

private func fieldRule(_ description: NameDescription, _ field: NameField) -> FieldRule {
    switch field {
    case .fileBytes: return .literal(description.fileBytes!)
    case .chunkEntries: return .literal(description.chunkEntries!)
    case .tableBytes: return .literal(description.tableBytes!)
    case .tables: return .atLeastOne
    case .root, .openRoot, .etag: return .hex
    case .changed: return .changed
    default: return .count
    }
}

private func schemaIssues(_ module: SyncModule, _ json: JSONValue) -> [String] {
    var issues = Issues()
    guard let members = json.members else {
        issues.add([], "Invalid input: expected object, received \(kind(json))")
        return issues.list
    }
    var rules: [(String, FieldRule, Bool)] = [
        ("format", .literal(manifestFormat), false), ("genesis", .hex, false), ("height", .count, false), ("blockHash", .hex, false),
        ("blockTime", .time, false), ("oldestHeight", .count, false), ("globalTtl", .count, false),
    ]
    if module == .dust { rules.append(("eraFirstHeight", .count, false)) }
    for (key, rule, optional) in rules {
        let field = json[key]
        if field == nil && optional { continue }
        rule.check(field, [key], &issues)
    }
    checkObject(json["profile"], ["profile"], [("name", .string, false)] + profileFields.dropFirst().map { ($0, .count, false) }, &issues)
    if module == .dust {
        checkObject(json["parameters"], ["parameters"], parameterFields.map { ($0, .u64, false) }, &issues)
    }
    for d in manifestNames(module) {
        guard let entry = json[d.name] else { continue }
        checkObject(entry, [d.name], d.fields.map { ($0.rawValue, fieldRule(d, $0), tableFields.contains($0)) }, &issues)
    }
    var known = ["format", "genesis", "height", "blockHash", "blockTime", "oldestHeight", "globalTtl", "profile"] + manifestNames(module).map(\.name)
    if module == .dust { known += ["eraFirstHeight", "parameters"] }
    let unknown = members.map(\.0).filter { !known.contains($0) }
    if unknown.count == 1 { issues.add([], "Unrecognized key: \"\(unknown[0])\"") }
    if unknown.count > 1 { issues.add([], "Unrecognized keys: \(unknown.map { "\"\($0)\"" }.joined(separator: ", "))") }
    return issues.list
}

// MARK: - The checks that relate one field to another

private func entryOf(_ json: JSONValue, _ name: String) -> NameEntry? {
    guard let e = json[name] else { return nil }
    return NameEntry(
        fileBytes: e["fileBytes"]?.int, chunkEntries: e["chunkEntries"]?.int, tableBytes: e["tableBytes"]?.int, entries: e["entries"]?.int,
        leaves: e["leaves"]?.int, tables: e["tables"]?.int, rows: e["rows"]?.int, cols: e["cols"]?.int, root: e["root"]?.string,
        openRoot: e["openRoot"]?.string, changed: e["changed"]?.array?.map { $0.array?.compactMap(\.int) ?? [] }, etag: e["etag"]?.string ?? "")
}

private func treeSizeIn(_ json: JSONValue, _ description: NameDescription) -> Int? {
    guard let tree = description.tree else { return nil }
    return json[tree.name]?[tree.field.rawValue]?.int
}

private func tableProblems(_ module: SyncModule, _ json: JSONValue) -> [String] {
    var problems: [String] = []
    for d in manifestNames(module) {
        guard let e = json[d.name] else { continue }
        let fields = d.fields.filter { tableFields.contains($0) }
        let absent = fields.filter { e[$0.rawValue] == nil }
        if !absent.isEmpty && absent.count < fields.count {
            for f in absent {
                problems.append("\(d.name).\(f.rawValue): missing; a table's fields (\(fields.map(\.rawValue).joined(separator: ", "))) are present together or absent together")
            }
        }
    }
    return problems
}

private func valueProblems(_ module: SyncModule, _ json: JSONValue, _ profile: Profile) -> [String] {
    var problems = tableProblems(module, json)
    if !problems.isEmpty { return problems }
    let height = json["height"]!.int!
    let oldest = json["oldestHeight"]!.int!
    if oldest > height { problems.append("oldestHeight: \(oldest) is above height \(height)") }
    if module == .dust, let era = json["eraFirstHeight"]?.int, era > height {
        problems.append("eraFirstHeight: \(era) is above height \(height)")
    }
    for d in manifestNames(module) {
        guard let e = entryOf(json, d.name), let fileBytes = d.fileBytes else { continue }
        // Every byte of a file is addressed exactly: its length must be a safe integer.
        let entries: Int? = d.tree != nil ? treeSizeIn(json, d).map { $0 / groupLeaves } : e.entries
        if let entries, entries.multipliedReportingOverflow(by: fileBytes).overflow || entries * fileBytes > maxSafeInteger {
            problems.append("\(d.name): \(entries) entries of \(fileBytes) bytes pass 2^53 − 1 bytes")
        }
    }
    for d in manifestNames(module) {
        guard let e = entryOf(json, d.name), let table = try? tableOfName(d), servesTableIn(d, e) else { continue }
        let tables = e.tables!, rows = e.rows!, cols = e.cols!
        // A call sends ⌈callRequests / N⌉ requests to each of the N tables: more tables than requests would leave one
        // without any.
        if tables > profile.callRequests {
            problems.append("\(d.name).tables: \(tables) tables are more than the \(profile.callRequests) requests of a call")
            continue
        }
        let shape = Shape(rows: rows, cols: cols)
        if !profile.isShape(shape) {
            problems.append("\(d.name): \(rows) × \(cols) is not a table of \(profile.name) (multiples of \(profile.ring), at most \(profile.maxRows) rows and \(profile.maxCells) cells)")
            continue
        }
        guard let g = try? profile.recordGeometry(recordBytes: table.recordBytes) else { continue }
        let unitCols = g.blocksPerRecord * profile.ring
        if cols % unitCols != 0 { problems.append("\(d.name).cols: \(cols) is not whole units of \(unitCols) columns") }
        var records: Int? = e.entries
        if table.layout == .groups {
            let widest = profile.maxCols(for: g)
            if cols > widest {
                problems.append("\(d.name).cols: \(cols) columns are more than a group table's \(widest) (\(groupTableMaxBlocks) column blocks)")
            }
            let size = treeSizeIn(json, d)
            if size == nil {
                problems.append("\(d.name): its tree's size is \(d.tree!.name).\(d.tree!.field.rawValue), which the manifest does not have")
            }
            records = size.map { ($0 + groupLeaves - 1) / groupLeaves }
        }
        if let records, let inTable0 = try? recordsInTable(entries: records, tables: tables, table: 0),
           let need = try? profile.colsFor(g, rows: rows, records: inTable0), cols < need {
            problems.append("\(d.name).cols: \(cols) columns do not hold \(records) records in \(tables) tables of \(rows) rows (\(need) needed)")
        }
        if d.fields.contains(.changed), let changed = e.changed {
            let blocks = cols / profile.ring
            if changed.count != tables { problems.append("\(d.name).changed: \(changed.count) lists for \(tables) tables") }
            for (k, heights) in changed.enumerated() {
                if heights.count != blocks { problems.append("\(d.name).changed[\(k)]: \(heights.count) heights for \(blocks) column blocks") }
                if heights.contains(where: { $0 > height }) { problems.append("\(d.name).changed[\(k)]: a height above \(height)") }
            }
        }
    }
    return problems
}

private func profileProblems(_ json: JSONValue, _ profiles: [Profile]) -> (Profile?, [String]) {
    let given = json["profile"]!
    let name = given["name"]?.string ?? ""
    guard let profile = profiles.first(where: { $0.name == name }) else {
        return (nil, ["profile.name: \(JSONValue.string(name).compactText) is not a profile this client implements"])
    }
    let values: [(String, Int)] = [("ring", profile.ring), ("cellBytes", profile.cellBytes), ("maxRows", profile.maxRows),
                                   ("maxCells", profile.maxCells), ("callRequests", profile.callRequests)]
    let problems = values.compactMap { field, value -> String? in
        let got = given[field]!.int!
        return got == value ? nil : "profile.\(field): \(got) is not \(value), the value of \(profile.name)"
    }
    return (profile, problems)
}

/// Checks a manifest's JSON value and returns it as a `Manifest`; throws a `ManifestError` naming every problem.
private func manifestFromJSON(_ module: SyncModule, _ json: JSONValue, profiles: [Profile]) throws -> Manifest {
    let issues = schemaIssues(module, json)
    if !issues.isEmpty { throw ManifestError(issues) }
    var (profile, problems) = profileProblems(json, profiles)
    if let profile { problems += valueProblems(module, json, profile) }
    if !problems.isEmpty { throw ManifestError(problems) }
    var names: [String: NameEntry] = [:]
    for d in manifestNames(module) { if let entry = entryOf(json, d.name) { names[d.name] = entry } }
    let parameters = module == .dust ? json["parameters"].map { p in
        DustParameters(nightDustRatio: UInt64(p["nightDustRatio"]!.string!)!, generationDecayRate: UInt64(p["generationDecayRate"]!.string!)!,
                       dustGracePeriodSeconds: UInt64(p["dustGracePeriodSeconds"]!.string!)!)
    } : nil
    return Manifest(
        module: module, format: json["format"]!.int!, genesis: json["genesis"]!.string!, height: json["height"]!.int!,
        blockHash: json["blockHash"]!.string!, blockTime: json["blockTime"]!.string!, oldestHeight: json["oldestHeight"]!.int!,
        globalTtl: json["globalTtl"]!.int!, eraFirstHeight: module == .dust ? json["eraFirstHeight"]!.int! : nil, parameters: parameters,
        profile: profile!, names: names)
}

// MARK: - The writer

/// The manifest's JSON value with its keys in the canonical order.
public func manifestJSON(_ manifest: Manifest) -> JSONValue {
    var top: [(String, JSONValue)] = [
        ("format", .number(JSONNumber(manifest.format))), ("genesis", .string(manifest.genesis)), ("height", .number(JSONNumber(manifest.height))),
        ("blockHash", .string(manifest.blockHash)), ("blockTime", .string(manifest.blockTime)),
        ("oldestHeight", .number(JSONNumber(manifest.oldestHeight))), ("globalTtl", .number(JSONNumber(manifest.globalTtl))),
    ]
    if let era = manifest.eraFirstHeight { top.append(("eraFirstHeight", .number(JSONNumber(era)))) }
    if let p = manifest.parameters {
        top.append(("parameters", .object([
            ("nightDustRatio", .string(String(p.nightDustRatio))), ("generationDecayRate", .string(String(p.generationDecayRate))),
            ("dustGracePeriodSeconds", .string(String(p.dustGracePeriodSeconds))),
        ])))
    }
    let profile = manifest.profile
    top.append(("profile", .object([
        ("name", .string(profile.name)), ("ring", .number(JSONNumber(profile.ring))), ("cellBytes", .number(JSONNumber(profile.cellBytes))),
        ("maxRows", .number(JSONNumber(profile.maxRows))), ("maxCells", .number(JSONNumber(profile.maxCells))),
        ("callRequests", .number(JSONNumber(profile.callRequests))),
    ])))
    for name in manifestNames(manifest.module).map(\.name) {
        guard let entry = manifest.names[name] else { continue }
        var fields: [(String, JSONValue)] = []
        for field in NameField.allCases {
            switch field {
            case .root: if let v = entry.root { fields.append((field.rawValue, .string(v))) }
            case .openRoot: if let v = entry.openRoot { fields.append((field.rawValue, .string(v))) }
            case .etag: fields.append((field.rawValue, .string(entry.etag)))
            case .changed:
                if let lists = entry.changed { fields.append((field.rawValue, .array(lists.map { .array($0.map { .number(JSONNumber($0)) }) }))) }
            default: if let v = entry.int(field) { fields.append((field.rawValue, .number(JSONNumber(v)))) }
            }
        }
        top.append((name, .object(fields)))
    }
    return .object(top)
}

/// The manifest's canonical bytes as text: compact JSON, keys in the canonical order, no final newline. Throws a
/// `ManifestError` for a manifest the parser would refuse.
public func writeManifest(_ manifest: Manifest, profiles: [Profile] = [.ipirSp1]) throws -> String {
    let json = manifestJSON(manifest)
    _ = try manifestFromJSON(manifest.module, json, profiles: profiles)
    return json.compactText
}
