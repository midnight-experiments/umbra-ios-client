// Shielded sync against `mod-shielded`, as the client documents give it (UmbraDB `ee3a27cb`). Ported from the web
// wallet's `src/sync/shielded.ts`, in the order of `docs/private-sync/common/public-files.md`:
//
// 1. a wallet that holds no genesis: the latest manifest first (the files' etags are of a chain), and at a first sync
//    with a start date the date map, read whole and checked, for where each file starts;
// 2. `file/commitments`, `file/nullifiers` and the group roots `file/paths` by their tails (`Range: bytes=<held>-`, no
//    manifest, no precondition), a copy held from byte 0 checked against the ETag of the answer that reached its end
//    (`FileCheck.swift`);
// 3. the scan of the new commitment entries on the device: every match is a candidate;
// 4. the sync's own manifest, and the files brought to its counts by closed ranges (no If-Match: an append-only file's
//    bytes never change), the new entries scanned; a manifest behind the files limits the calls and paths to its counts;
// 5. the masks of every block served of `commitments` and `paths` at the manifest's height (a returning wallet: the
//    blocks `changesSince` lists);
// 6. the candidates' read records in a padded call to `commitments`, each settled by decrypting the coin and
//    recomputing its commitment;
// 7. the spends: every coin's nullifier compared with the nullifier file, with no request;
// 8. on the wallet's schedule (every sync, whatever it found): one padded call to `paths` for the groups of the coins it
//    holds no record of a full group for; each path checked against the manifest's root. A coin whose group was read
//    full has its path assembled again at every later height from public data, with no call.
//
// Where a coin was spent (`nullifiers`' table) is read on demand, after the sync (`readSpendPlaces`). One rule differs
// from the web wallet at `912f19c`, which follows UmbraDB `ea2d629b`: as UmbraDB's documents at `a7bcd41e` say, a coin
// whose nullifier matched an entry is shown unspent only after two clean reads of the table at different heights, not
// after one.

import Foundation
import PsClient
import UmbraClient

/// A candidate of the scan not settled yet: its tree position and its 36-byte entry.
public struct ShieldedCandidate: Codable, Hashable, Sendable {
    public let position: Int
    public let entry: Data
    /// Syncs whose read did not settle it.
    public var tries: Int
    /// The height it was found at (a topic message's, or the server's when the range reads that brought it answered):
    /// the wallet's delay before reading it privately counts from there. Nil when not known (an earlier build's store, or
    /// a server that names no height): it is due at once.
    public var foundHeight: Int? = nil
}

/// Where a coin was spent, once read from the nullifier table; `notSpent` when two clean reads at different heights found
/// every matching entry another's (the web wallet's `"none"`).
public enum SpendPlace: Codable, Hashable, Sendable {
    case placed(height: Int, transactionIndex: Int, entry: Int)
    case notSpent
}

/// A coin of the wallet (the web wallet's `ShieldedCoin`; that name is the Rust bindings' ledger coin).
public struct WalletCoin: Codable, Hashable, Sendable {
    public let position: Int
    /// Hex, 32 bytes each.
    public let commitment: String
    public let nonce: String
    public let type: String
    /// Base units, decimal.
    public let value: String
    public let nullifier: String
    /// The height of the sync that settled it.
    public let foundAt: Int
    /// The entries of `file/nullifiers` whose 7 bytes are its nullifier's: any makes the coin spent.
    public var spentEntries: [Int]
    /// Where it was spent, once read from the nullifier table.
    public var spend: SpendPlace?
    /// The heights of the clean reads of the nullifier table since its last new matching entry.
    public var cleanReads: [Int]
    /// The height of the manifest whose root its path was last assembled against.
    public var pathHeight: Int?
    /// The hash of a transaction this wallet sent that spends it, until a sync sees the spend.
    public var sentIn: String?

    public var isSpent: Bool { !spentEntries.isEmpty && spend != SpendPlace.notSpent }
}

/// A coin's group as read by PIR: its 8,192-byte record, and whether the group was full at the read.
public struct GroupRecord: Codable, Hashable, Sendable {
    public let record: Data
    public let full: Bool
    public let height: Int
}

/// What the shielded half holds besides its files.
public struct ShieldedState: Sendable {
    public var genesis = ""
    /// The manifest of the last sync: the wallet's copy.
    public var manifest: Manifest?
    /// The first entry held of `commitments` and of `nullifiers`: 0, or the date's pointer.
    public var start: (commitments: Int, nullifiers: Int) = (0, 0)
    /// Entries of `commitments` scanned, from the file's start.
    public var scanned = 0
    public var candidates: [ShieldedCandidate] = []
    public var coins: [WalletCoin] = []
}

/// The shielded half's state in the wallet's property list.
public struct ShieldedStored: Codable, Sendable {
    var genesis: String
    /// The manifest copy's canonical text.
    var manifest: String?
    var start: [Int]
    var scanned: Int
    var candidates: [ShieldedCandidate]
    var coins: [WalletCoin]
    var groups: [Int: GroupRecord]
}

/// What a sync did, for the report.
public struct ShieldedSummary: Equatable, Sendable, Codable {
    public let height: Int
    public let blockTime: String
    public let entries: Int
    public let nullifiers: Int
    public let newEntries: Int
    public let newCandidates: Int
    public let settled: Int
    public let dropped: Int
    public let pending: Int
    public let first: Bool
}


/// The wallet's shielded half: what it holds, kept in storage between sessions.
public final class ShieldedWallet {
    public var state = ShieldedState()
    /// `file/commitments` from entry `start.commitments`.
    public var commitments: [UInt8] = []
    /// `file/nullifiers` from entry `start.nullifiers`.
    public var nullifiers: [UInt8] = []
    /// `file/paths`: the full groups' roots.
    public var roots: [UInt8] = []
    public var masks: MaskStore = [:]
    /// The group records read, by group.
    public var groups: [Int: GroupRecord] = [:]
    /// The running content hashes of the files held from byte 0 (`commitments` and `nullifiers` when not held from a
    /// date's pointer, the group roots always), caught up at each check.
    var commitmentsHash = RunningHash()
    var nullifiersHash = RunningHash()
    var rootsHash = RunningHash()
    private var memoHeld: UpperMemo?

    public let storage: Storage
    /// `<wallet prefix>/shielded`.
    public let prefix: String
    let stateFile: WalletStateFile
    /// The lengths of the files as last written, so a save writes only what changed.
    private var written: [String: Int] = [:]

    init(storage: Storage, prefix: String, stateFile: WalletStateFile) {
        self.storage = storage
        self.prefix = prefix
        self.stateFile = stateFile
    }

    public var commitmentsHeld: Int { state.start.commitments + commitments.count / commitmentEntryBytes }
    public var nullifiersHeld: Int { state.start.nullifiers + nullifiers.count / nullifierEntryBytes }
    public var rootsHeld: Int { roots.count / nodeBytes }

    /// The last sync's manifest's height when the files hold exactly its counts (unless that manifest was behind the
    /// files), else nil: the height the topic's next message must follow.
    public var filesHeight: Int? { state.manifest.flatMap(exactlyAt) }

    /// A manifest's height when the files hold exactly its counts, else nil.
    public func exactlyAt(_ m: Manifest) -> Int? {
        commitmentsHeld == m.names["commitments"]?.entries && nullifiersHeld == m.names["nullifiers"]?.entries ? m.height : nil
    }

    public var tree: TreeId { TreeId.zswapCommitments(genesis: state.genesis) }

    /// The `etag` context of one of `mod-shielded`'s files: the wallet's genesis, era 0.
    func context(_ name: String) -> FileEtagContext {
        FileEtagContext(genesis: state.genesis, era: 0, module: SyncModule.shielded.rawValue, name: name)
    }

    func memo() throws -> UpperMemo {
        if let m = memoHeld, m.tree == tree.name { return m }
        let m = try UpperMemo(tree: tree)
        memoHeld = m
        return m
    }

    /// What it held, to go back to after a sync that failed; with what its files held as last written, since storage
    /// goes back too (`SyncJournal`).
    struct Snapshot {
        let state: ShieldedState
        let commitments: [UInt8], nullifiers: [UInt8], roots: [UInt8]
        let masks: MaskStore
        let groups: [Int: GroupRecord]
        let hashes: [RunningHash]
        let memo: UpperMemo?
        let written: [String: Int]
    }

    func snapshot() -> Snapshot {
        Snapshot(state: state, commitments: commitments, nullifiers: nullifiers, roots: roots, masks: masks, groups: groups,
                 hashes: [commitmentsHash, nullifiersHash, rootsHash], memo: memoHeld, written: written)
    }

    func restore(_ s: Snapshot) {
        state = s.state
        commitments = s.commitments
        nullifiers = s.nullifiers
        roots = s.roots
        masks = s.masks
        groups = s.groups
        (commitmentsHash, nullifiersHash, rootsHash) = (s.hashes[0], s.hashes[1], s.hashes[2])
        memoHeld = s.memo
        written = s.written
    }

    /// Reads what an earlier session stored.
    func load() throws {
        guard let stored = stateFile.record.shielded else { return }
        state.genesis = stored.genesis
        state.manifest = try stored.manifest.map { try parseManifest(.shielded, $0) }
        state.start = (stored.start[0], stored.start[1])
        state.scanned = stored.scanned
        state.candidates = stored.candidates
        state.coins = stored.coins
        groups = stored.groups
        commitments = [UInt8](try storage.read("\(prefix)/commitments") ?? Data())
        nullifiers = [UInt8](try storage.read("\(prefix)/nullifiers") ?? Data())
        roots = [UInt8](try storage.read("\(prefix)/roots") ?? Data())
        written = ["commitments": commitments.count, "nullifiers": nullifiers.count, "roots": roots.count]
        masks = [:]
        for key in try storage.keys(prefix: "\(prefix)/masks/") {
            let name = String(key.dropFirst("\(prefix)/masks/".count))
            if let bytes = try storage.read(key) { masks[name] = [UInt8](bytes) }
        }
    }

    /// Writes the files that changed, every block of masks, then the state.
    func save() throws {
        try writeFiles()
        let held = Set(masks.keys.map { "\(prefix)/masks/\($0)" })
        for key in try storage.keys(prefix: "\(prefix)/masks/") where !held.contains(key) { try storage.delete(key) }
        for (name, bytes) in masks { try storage.write("\(prefix)/masks/\(name)", Data(bytes)) }
        try writeState()
    }

    /// Between syncs: writes the files the topic's messages or the tail reads grew, then the state (the entries
    /// scanned, the candidates, the coins' spent entries go with them). Nothing before the first sync.
    func saveFiles() throws {
        guard state.manifest != nil else { return }
        try writeFiles()
        try writeState()
    }

    private func writeFiles() throws {
        for (name, bytes) in [("commitments", commitments), ("nullifiers", nullifiers), ("roots", roots)] where written[name] != bytes.count {
            try storage.write("\(prefix)/\(name)", Data(bytes))
            written[name] = bytes.count
        }
    }

    private func writeState() throws {
        let stored = ShieldedStored(genesis: state.genesis, manifest: try state.manifest.map { try writeManifest($0) },
                                    start: [state.start.commitments, state.start.nullifiers], scanned: state.scanned,
                                    candidates: state.candidates, coins: state.coins, groups: groups)
        try stateFile.update { $0.shielded = stored }
    }

    /// Drops everything held in memory: a new chain. The next save writes over what is stored.
    func reset() {
        state = ShieldedState()
        commitments = []
        nullifiers = []
        roots = []
        masks = [:]
        groups = [:]
        (commitmentsHash, nullifiersHash, rootsHash) = (RunningHash(), RunningHash(), RunningHash())
        memoHeld = nil
        written = [:]
    }

    /// Drops everything held, in memory and in storage.
    func forget() throws {
        reset()
        for key in try storage.keys(prefix: "\(prefix)/") { try storage.delete(key) }
        try stateFile.update { $0.shielded = nil }
    }

    /// The unspent balance of each token type, in base units, in the order the coins are held.
    public func balances() -> [(type: String, value: String)] {
        var out: [(type: String, value: String)] = []
        for coin in state.coins where !coin.isSpent {
            if let i = out.firstIndex(where: { $0.type == coin.type }) {
                out[i].value = addDecimal(out[i].value, coin.value)
            } else {
                out.append((coin.type, coin.value))
            }
        }
        return out
    }
}

/// The sum of two non-negative decimal integers, as decimal.
func addDecimal(_ a: String, _ b: String) -> String {
    let x = Array(a.utf8.reversed()), y = Array(b.utf8.reversed())
    var out: [UInt8] = []
    var carry = 0
    for i in 0..<Swift.max(x.count, y.count) {
        let s = (i < x.count ? Int(x[i]) - 48 : 0) + (i < y.count ? Int(y[i]) - 48 : 0) + carry
        out.append(UInt8(48 + s % 10))
        carry = s / 10
    }
    if carry > 0 { out.append(UInt8(48 + carry)) }
    return String(decoding: out.reversed(), as: UTF8.self)
}

/// One sync of the wallet's shielded half.
public func syncShielded(_ ctx: SyncContext, _ wallet: ShieldedWallet) async throws -> ShieldedSummary {
    try await withRestarts(reset: { _ in wallet.reset() }, once: { try await syncOnce(ctx, wallet) }, log: ctx.log)
}

private func syncOnce(_ ctx: SyncContext, _ wallet: ShieldedWallet) async throws -> ShieldedSummary {
    let (client, meter, keys, options) = (ctx.client, ctx.meter, ctx.keys, ctx.options)
    let copy = wallet.state.manifest
    let first = copy == nil

    // A wallet that holds no genesis reads the manifest first: a file's etag is of a chain. At a first sync with a
    // start date, the date map, read whole and checked, gives where each file starts.
    var opening: Manifest?
    if wallet.state.genesis.isEmpty {
        let m = try await meter.phase("shielded · genesis") { note in
            let manifest = try await client.latestManifest()
            try checkGenesis(manifest, expected: options.expectedGenesis)
            note("height \(manifest.height): the chain the files are checked against")
            return manifest
        }
        try servesShielded(m)
        wallet.state.genesis = m.genesis
        opening = m
        if first, let date = options.startDate, m.names["date-map"] != nil, wallet.commitments.isEmpty, wallet.nullifiers.isEmpty {
            try await meter.phase("shielded · date map") { note in
                let read = try await client.fileTail("date-map", from: 0)
                guard let etag = read.etag, try fileEtag(wallet.context("date-map"), bytes: read.bytes) == etag else {
                    throw WalletError("file/date-map does not hash to its ETag")
                }
                let map = try decodeDateMap(read.bytes)
                let (commitments, nullifiers) = try startPointer(map, date: date, stepBackDays: options.stepBackDays)
                wallet.state.start = (commitments, nullifiers)
                wallet.state.scanned = commitments
                note("\(map.pointers.count) days; start at commitments \(commitments), nullifiers \(nullifiers); etag checked")
            }
        }
    }

    // The public files by their tails, each on its own, with no manifest; each held from byte 0 checked against the ETag
    // of the answer that reached its end.
    let nullifiersBefore = wallet.nullifiersHeld
    let scannedBefore = wallet.state.scanned
    try await shieldedFiles(ctx, wallet, readsPaths: (opening ?? copy)?.names["paths"] != nil)

    // The scan of the new entries, on the device.
    var found = try await scanNew(ctx, wallet)

    // The sync's manifest, after the files: its calls are at its height. The files are brought to its counts by closed
    // ranges (an append-only file's bytes never change: no If-Match); a manifest behind the files limits this sync's
    // calls and paths to its counts, and nothing held is dropped.
    let manifest = try await meter.phase("shielded · manifest") { note in
        let m = try await client.latestManifest()
        try checkGenesis(m, expected: options.expectedGenesis)
        note("height \(m.height)")
        return m
    }
    if manifest.genesis != wallet.state.genesis { throw SyncRestart(why: .genesis, message: "the server's genesis is not the copy's") }
    try servesShielded(manifest)
    let broughtCommitments = try await meter.phase("shielded · files to the manifest") { note in
        let brought = try await bringToManifest(client, wallet, manifest)
        note(brought.note)
        return brought.commitments
    }
    if broughtCommitments > 0 { found += try await scanNew(ctx, wallet) }
    // The masks of the names whose masks a wallet keeps current at a sync: `commitments` and `paths`.
    try await meter.phase("shielded · masks") { note in
        let parts = try masksToRead(copy, manifest, wallet)
        try await downloadMasks(client, manifest, parts, into: &wallet.masks)
        note("\(parts.count) block\(parts.count == 1 ? "" : "s") at height \(manifest.height)")
    }

    // The candidates' records, in the sync's call to `commitments`.
    var settled = 0
    var dropped = 0
    var newCoins = Set<Int>()
    try await meter.phase("shielded · read coins") { note in
        // Candidates past the manifest's entries wait for a later sync: its call is at the manifest's height.
        let entries = manifest.names["commitments"]!.entries!
        let pending = wallet.state.candidates
        let read = try await readRecords(client, manifest, masks: wallet.masks, name: "commitments", keys: pending.map(\.position).filter { $0 < entries },
                                         recordBytes: readRecordBytes, options: ReadOptions(padding: options.padding, maxCalls: options.maxCalls))
        var left: [ShieldedCandidate] = []
        var coins: [WalletCoin] = []
        for var candidate in pending {
            guard let record = read.records[candidate.position] else {
                left.append(candidate)
                continue
            }
            switch try settleOutput(entry: [UInt8](candidate.entry), record: record, keys: keys) {
            case .failure:
                // Another's entry, or wrong cells: read again only inside the next syncs' own calls, then dropped.
                candidate.tries += 1
                if candidate.tries < 3 { left.append(candidate) } else { dropped += 1 }
            case let .success(result):
                let c = result.coin
                let nullifier = try RustLibrary.coinNullifier(nonce: c.nonce, type: c.type, value: c.value.description, keys: keys)
                coins.append(WalletCoin(position: candidate.position, commitment: Bytes.hex(result.commitment), nonce: Bytes.hex(c.nonce),
                                        type: Bytes.hex(c.type), value: c.value.description, nullifier: Bytes.hex(nullifier),
                                        foundAt: manifest.height, spentEntries: [], spend: nil, cleanReads: [], pathHeight: nil, sentIn: nil))
                newCoins.insert(candidate.position)
                settled += 1
            }
        }
        wallet.state.candidates = left
        wallet.state.coins += coins
        wallet.state.coins.sort { $0.position < $1.position }
        note("\(describeCalls(calls: read.calls, requests: read.requests)), \(read.rows) of its rows the wallet's: \(settled) coin\(settled == 1 ? "" : "s") settled, "
             + "\(left.count) left for the next sync")
    }

    // The spends, from the nullifier file alone.
    try await meter.phase("shielded · spends") { note in
        var spent = 0
        let newRange = Array(wallet.nullifiers[((nullifiersBefore - wallet.state.start.nullifiers) * nullifierEntryBytes)...])
        for i in wallet.state.coins.indices {
            var coin = wallet.state.coins[i]
            let nullifier = try Bytes.fromHex(coin.nullifier, length: 32)
            // A coin settled at this sync is compared with the whole file held; the others with the entries read since.
            let matches = newCoins.contains(coin.position)
                ? try nullifierMatches(wallet.nullifiers, nullifier: nullifier, first: wallet.state.start.nullifiers)
                : try nullifierMatches(newRange, nullifier: nullifier, first: nullifiersBefore)
            let added = matches.filter { !coin.spentEntries.contains($0) }
            if added.isEmpty { continue }
            if coin.spentEntries.isEmpty { spent += 1 }
            coin.spentEntries += added
            // A new matching entry puts the question of where it was spent again.
            if coin.spend == SpendPlace.notSpent { coin.spend = nil }
            coin.cleanReads = []
            wallet.state.coins[i] = coin
        }
        note("\(wallet.nullifiersHeld - nullifiersBefore) new entries; \(spent) coin\(spent == 1 ? "" : "s") newly spent")
    }

    // The paths: one padded call on the wallet's schedule, then every held path assembled against this height's root.
    if let pathsEntry = manifest.names["paths"], manifest.servesTable("paths") {
        try await meter.phase("shielded · paths") { note in
            let hash = RustTreeHash()
            let groupsNow = try manifest.groupsOf("paths")
            let size = groupsNow.treeSize
            let roots = GroupRoots(size: size, closedRoots: wallet.roots, openRoot: try Bytes.fromHex(pathsEntry.openRoot!, length: 32))
            let expectedRoot = try Bytes.fromHex(pathsEntry.root!, length: 32)
            let unspent = wallet.state.coins.indices.filter { !wallet.state.coins[$0].isSpent && wallet.state.coins[$0].position < size }
            var read = 0
            var sent = (calls: 0, requests: 0)
            if options.readShieldedPaths {
                // The groups the wallet holds no full record of, as many as one call carries; the rest wait for the next read.
                let room = try manifest.profile.requestsPerTable(tables: pathsEntry.tables!)
                var taken: [Int: Set<Int>] = [:]
                var wanted: [Int] = []
                for i in unspent {
                    let place = try manifest.pathOf("paths", position: wallet.state.coins[i].position)
                    if wallet.groups[place.group]?.full == true || wanted.contains(place.group) { continue }
                    var rows = taken[place.place.table] ?? []
                    if !rows.contains(place.place.row) && rows.count >= room { continue }
                    rows.insert(place.place.row)
                    taken[place.place.table] = rows
                    wanted.append(place.group)
                }
                let result = try await readRecords(client, manifest, masks: wallet.masks, name: "paths", keys: wanted, recordBytes: groupSize * nodeBytes,
                                                   options: ReadOptions(padding: options.padding, maxCalls: 1))
                sent = (result.calls, result.requests)
                for group in wanted {
                    guard let record = result.records[group] else { continue }
                    // Kept only once a coin's path through it leads to the manifest's root (below).
                    wallet.groups[group] = GroupRecord(record: Data(record), full: groupsNow.openGroup != group, height: manifest.height)
                    read += 1
                }
            }
            var assembled = 0
            var failed = 0
            let memo = try wallet.memo()
            for i in unspent {
                let position = wallet.state.coins[i].position
                let group = position / groupSize
                // A group read while filling leads only to the root of the height it was read at.
                guard let held = wallet.groups[group], held.full || held.height == manifest.height else { continue }
                do {
                    let slot = position % groupSize
                    let record = [UInt8](held.record)
                    if Array(record[(slot * nodeBytes)..<((slot + 1) * nodeBytes)]) != (try Bytes.fromHex(wallet.state.coins[i].commitment, length: 32)) {
                        throw WalletError("the group's slot does not hold the coin's commitment")
                    }
                    _ = try merklePath(hash, roots: roots, position: position, record: record,
                                       options: PathOptions(expectedRoot: expectedRoot, memo: memo, tree: wallet.tree))
                    wallet.state.coins[i].pathHeight = manifest.height
                    assembled += 1
                } catch {
                    // Wrong cells or roots: the record is not kept, and the next scheduled read reads the group again.
                    failed += 1
                    if held.height == manifest.height { wallet.groups[group] = nil }
                    ctx.log("shielded path of position \(position): \(errorMessage(error))")
                }
            }
            note("\(describeCalls(calls: sent.calls, requests: sent.requests)) reading \(read) group\(read == 1 ? "" : "s"); \(assembled) "
                 + "path\(assembled == 1 ? "" : "s") lead to the root of height \(manifest.height)" + (failed > 0 ? "; \(failed) failed their check" : ""))
        }
    }

    wallet.state.manifest = manifest
    try await meter.phase("shielded · save") { _ in try wallet.save() }
    return ShieldedSummary(height: manifest.height, blockTime: manifest.blockTime, entries: manifest.names["commitments"]!.entries!,
                           nullifiers: manifest.names["nullifiers"]!.entries!, newEntries: wallet.state.scanned - scannedBefore,
                           newCandidates: found, settled: settled, dropped: dropped, pending: wallet.state.candidates.count, first: first)
}

/// The phase `shielded · files`: `file/commitments`, `file/nullifiers` and, when `readsPaths`, the group roots
/// `file/paths` by their tails, at the same time (with no manifest to pin them, each file is read on its own), each held
/// from byte 0 checked against the ETag of the answer that reached its end. Nothing of the wallet changes until all three
/// are in. A sync's first reads, and the topic's tail reads.
func shieldedFiles(_ ctx: SyncContext, _ wallet: ShieldedWallet, readsPaths: Bool) async throws {
    let client = ctx.client
    let identity: () async throws -> Void = { try await shieldedIdentity(client, wallet) }
    try await ctx.meter.phase("shielded · files") { note in
        let heldBefore = (wallet.commitmentsHeld, wallet.nullifiersHeld, wallet.rootsHeld)
        let start = wallet.state.start
        let (commitments, nullifiers, roots) = (wallet.commitments, wallet.nullifiers, wallet.roots)
        let (commitmentsHash, nullifiersHash, rootsHash) = (wallet.commitmentsHash, wallet.nullifiersHash, wallet.rootsHash)
        let contexts = (start.commitments == 0 ? wallet.context("commitments") : nil, start.nullifiers == 0 ? wallet.context("nullifiers") : nil,
                        wallet.context("paths"))
        async let commitmentsRead = readTail(client, "commitments", held: commitments, heldFrom: start.commitments * commitmentEntryBytes,
                                             align: commitmentEntryBytes, context: contexts.0, hash: commitmentsHash, identity: identity)
        async let nullifiersRead = readTail(client, "nullifiers", held: nullifiers, heldFrom: start.nullifiers * nullifierEntryBytes,
                                            align: nullifierEntryBytes, context: contexts.1, hash: nullifiersHash, identity: identity)
        async let rootsRead = readTailIf(readsPaths, client, "paths", held: roots, align: nodeBytes, context: contexts.2, hash: rootsHash,
                                         identity: identity)
        let (c, n, p) = try await (commitmentsRead, nullifiersRead, rootsRead)
        apply(c, to: &wallet.commitments, &wallet.commitmentsHash)
        apply(n, to: &wallet.nullifiers, &wallet.nullifiersHash)
        if let p { apply(p, to: &wallet.roots, &wallet.rootsHash) }
        note("commitments \(heldBefore.0) → \(wallet.commitmentsHeld), nullifiers \(heldBefore.1) → \(wallet.nullifiersHeld), "
             + "group roots \(heldBefore.2) → \(wallet.rootsHeld); \(checkWords([c, n] + (p.map { [$0] } ?? [])))")
    }
}

/// The topic's tail reads of `mod-shielded`, with no manifest, mask or call: the files by their tails, the scan of the
/// new commitment entries (a match shows as incoming until a sync settles it), and every coin's nullifier compared with
/// the new nullifier entries (a spend shows at once, as from a topic's message). A wallet with nothing synced reads
/// nothing. Returns the entries the commitment and nullifier files gained.
public func watchShielded(_ ctx: SyncContext, _ wallet: ShieldedWallet) async throws -> Int {
    guard let held = wallet.state.manifest, !wallet.state.genesis.isEmpty else { return 0 }
    let before = (wallet.commitmentsHeld, wallet.nullifiersHeld)
    try await shieldedFiles(ctx, wallet, readsPaths: held.names["paths"] != nil)
    _ = try await scanNew(ctx, wallet)
    try spendsSince(ctx, wallet, from: before.1)
    return wallet.commitmentsHeld - before.0 + wallet.nullifiersHeld - before.1
}

/// Puts the files of `mod-shielded` in step with the topic (the socket is up, the files at no known height): one
/// manifest, the files brought to exactly its counts by closed ranges (no If-Match), the scan of the new entries and the
/// spends they show; no mask, no call. Returns the manifest's height when the files then hold exactly its counts, else
/// nil (files past a manifest behind them: tried again later). A wallet with nothing synced reads nothing.
public func stepShielded(_ ctx: SyncContext, _ wallet: ShieldedWallet) async throws -> Int? {
    guard wallet.state.manifest != nil, !wallet.state.genesis.isEmpty else { return nil }
    let manifest = try await ctx.meter.phase("shielded · manifest") { note in
        let m = try await ctx.client.latestManifest()
        try checkGenesis(m, expected: ctx.options.expectedGenesis)
        note("height \(m.height), to put the files in step with the topic")
        return m
    }
    if manifest.genesis != wallet.state.genesis { throw SyncRestart(why: .genesis, message: "the server's genesis is not the copy's") }
    try servesShielded(manifest)
    let nullifiersBefore = wallet.nullifiersHeld
    let brought = try await ctx.meter.phase("shielded · files to the manifest") { note in
        let brought = try await bringToManifest(ctx.client, wallet, manifest)
        note(brought.note)
        return brought.commitments
    }
    if brought > 0 { _ = try await scanNew(ctx, wallet) }
    try spendsSince(ctx, wallet, from: nullifiersBefore)
    return wallet.exactlyAt(manifest)
}

/// Compares every coin's nullifier with the nullifier entries from entry `from` on, with no request: a match makes the
/// coin spent at once (the tail reads and the step between syncs; a sync compares the entries it read itself). In a
/// phase of its own when there are new entries.
func spendsSince(_ ctx: SyncContext, _ wallet: ShieldedWallet, from: Int) throws {
    guard wallet.nullifiersHeld > from else { return }
    let range = Array(wallet.nullifiers[((from - wallet.state.start.nullifiers) * nullifierEntryBytes)...])
    var spent = 0
    for i in wallet.state.coins.indices {
        let matches = try nullifierMatches(range, nullifier: try Bytes.fromHex(wallet.state.coins[i].nullifier, length: 32), first: from)
            .filter { !wallet.state.coins[i].spentEntries.contains($0) }
        if matches.isEmpty { continue }
        if wallet.state.coins[i].spentEntries.isEmpty { spent += 1 }
        wallet.state.coins[i].spentEntries += matches
        // A new matching entry puts the question of where it was spent again, as at a sync.
        if wallet.state.coins[i].spend == SpendPlace.notSpent { wallet.state.coins[i].spend = nil }
        wallet.state.coins[i].cleanReads = []
    }
    ctx.log("shielded spends: \(wallet.nullifiersHeld - from) new nullifier entries, \(spent) coin\(spent == 1 ? "" : "s") newly spent")
}

/// Brings the files to a manifest's counts by closed ranges, with no If-Match (an append-only file's bytes never
/// change): what a manifest ahead of the files names. A manifest behind the files reads nothing and drops nothing; its
/// counts limit the calls and paths of the sync. Returns the commitment entries read, and the note.
func bringToManifest(_ client: ModuleClient, _ wallet: ShieldedWallet, _ manifest: Manifest) async throws -> (commitments: Int, note: String) {
    let before = (wallet.commitmentsHeld, wallet.nullifiersHeld, wallet.rootsHeld)
    let c = manifest.names["commitments"]!.entries!
    if wallet.commitmentsHeld < c {
        wallet.commitments += try await client.fileRange("commitments", start: wallet.commitmentsHeld * commitmentEntryBytes, end: c * commitmentEntryBytes,
                                                         etag: nil, align: commitmentEntryBytes)
    }
    let n = manifest.names["nullifiers"]!.entries!
    if wallet.nullifiersHeld < n {
        wallet.nullifiers += try await client.fileRange("nullifiers", start: wallet.nullifiersHeld * nullifierEntryBytes, end: n * nullifierEntryBytes,
                                                        etag: nil, align: nullifierEntryBytes)
    }
    var full = wallet.rootsHeld
    if manifest.names["paths"] != nil {
        full = try manifest.groupsOf("paths").fullGroups
        if wallet.rootsHeld < full {
            wallet.roots += try await client.fileRange("paths", start: wallet.rootsHeld * nodeBytes, end: full * nodeBytes, etag: nil, align: nodeBytes)
        }
    }
    let behind = before.0 > c || before.1 > n || before.2 > full
    let note = "the files at the manifest's counts: commitments \(before.0) → \(wallet.commitmentsHeld) of \(c), nullifiers \(before.1) → "
        + "\(wallet.nullifiersHeld) of \(n), group roots \(before.2) → \(wallet.rootsHeld) of \(full)"
        + (behind ? "; the manifest is behind the files: this sync's calls and paths stop at its counts" : "")
    return (wallet.commitmentsHeld - before.0, note)
}

/// The scan of the commitment entries not scanned yet, on the device: every match is a candidate. Returns how many.
func scanNew(_ ctx: SyncContext, _ wallet: ShieldedWallet) async throws -> Int {
    let keys = ctx.keys
    return try await ctx.meter.phase("shielded · scan") { note in
        let from = (wallet.state.scanned - wallet.state.start.commitments) * commitmentEntryBytes
        let entries = wallet.commitments[from...]
        let hits = try await ctx.scanner.scan(entries, keys: keys) { done, total in note("\(grouped(done)) of \(grouped(total)) entries") }
        var candidates: [ShieldedCandidate] = []
        for hit in hits {
            let at = entries.startIndex + hit * commitmentEntryBytes
            let entry = Array(entries[at..<(at + commitmentEntryBytes)])
            // Whatever scanned (the CPU's threads, a GPU), one thread confirms each match; and a match counts only for
            // a point the ledger accepts: in the prime-order subgroup, not the identity.
            if try RustLibrary.scan(Data(entry), keys).count != 1 { continue }
            if try RustLibrary.pads(Array(entry[0..<commitmentPointBytes]), keys) == nil { continue }
            candidates.append(ShieldedCandidate(position: wallet.state.scanned + hit, entry: Data(entry), tries: 0, foundHeight: ctx.meter.serverHeight))
        }
        let count = entries.count / commitmentEntryBytes
        wallet.state.scanned += count
        let known = Set(wallet.state.candidates.map(\.position) + wallet.state.coins.map(\.position))
        wallet.state.candidates += candidates.filter { !known.contains($0.position) }
        note("\(count) entries by \(ctx.scanner.name): \(candidates.count) candidate\(candidates.count == 1 ? "" : "s")")
        return candidates.count
    }
}

/// Applies a checked tail read to a copy and its running hash: the tail appended, or the file read whole in its place.
func apply(_ read: TailRead, to bytes: inout [UInt8], _ hash: inout RunningHash) {
    switch read.kind {
    case .append: bytes += read.bytes
    case .replace: bytes = read.bytes
    case .behind: break
    }
    hash = read.hash
}

/// What the checks of a sync's tail reads found, for its note; `more` adds other reads' (checked, word).
func checkWords(_ reads: [TailRead], more: [(checked: Bool, word: String)] = []) -> String {
    let all = reads.map { (checked: $0.checked, word: $0.word) } + more
    let checked = all.filter(\.checked).map(\.word)
    let other = all.filter { !$0.checked }.map(\.word)
    return "etag checked: " + (checked.isEmpty ? "none" : checked.joined(separator: ", ")) + (other.isEmpty ? "" : "; " + other.joined(separator: "; "))
}

/// Throws unless a `mod-shielded` manifest serves the two files a sync needs.
private func servesShielded(_ m: Manifest) throws {
    for name in ["commitments", "nullifiers"] where m.names[name] == nil {
        throw WalletError("the server's mod-shielded serves no \(name): nothing to sync")
    }
}

/// Throws `SyncRestart` when the latest `mod-shielded` manifest is of another chain than the wallet's: what a file that
/// does not hash to its `ETag`, or is shorter than held, is first asked.
func shieldedIdentity(_ client: ModuleClient, _ wallet: ShieldedWallet) async throws {
    let latest = try await client.latestManifest()
    if latest.genesis != wallet.state.genesis { throw SyncRestart(why: .genesis, message: "the server's genesis is not the copy's") }
}

/// Checks a copy held from byte 0 against a manifest's `etag`, with its running hash.
func etagCheck(_ name: String, _ bytes: [UInt8], _ context: FileEtagContext, _ hash: inout RunningHash, _ etag: String) throws -> String {
    let computed = try fileEtag(context, contentHash: hash.digest(bytes))
    if computed != etag { throw WalletError("file/\(name) as read does not hash to the manifest's etag (\(computed) against \(etag))") }
    return name
}

/// The masks a sync downloads: every block served at a first sync; after it, the blocks `changesSince` lists.
private func masksToRead(_ copy: Manifest?, _ now: Manifest, _ wallet: ShieldedWallet) throws -> [MaskPart] {
    guard let copy, !wallet.masks.isEmpty else { return try now.masksToDownload() }
    let changes = try changesSince(copy: copy, now: now)
    if let restart = changes.restart {
        throw SyncRestart(why: restart == .genesis ? .genesis : .era, message: "a new \(restart.rawValue)")
    }
    for name in changes.dropped {
        for key in wallet.masks.keys where key.hasPrefix("\(name)/") { wallet.masks[key] = nil }
    }
    // The nullifier table's masks are never kept: `changesSince` lists none of them.
    return changes.names.flatMap(\.masks)
}

/// An error's message alone, as the web wallet's `(error as Error).message`.
func errorMessage(_ error: Error) -> String {
    switch error {
    case let e as WalletError: return e.message
    case let e as RangeError: return e.message
    case let e as Failure: return e.message
    case let e as CustomStringConvertible: return e.description
    default: return "\(error)"
    }
}

/// Where each spent coin was spent, read on demand from the nullifier table.
public struct SpendPlacesResult: Sendable {
    public let height: Int
    public let coins: Int
    public let settled: Int
    public let notSpent: Int
    public let unread: Int
}

/// Reads where the wallet's spent coins were spent: the masks of every block served of the nullifier table at the
/// latest height, then the records at every position a coin's nullifier matched, in one call (its rows alone for one
/// coin, the sync's padding for several). A call to this table shows the server that the wallet holds a coin the file
/// shows spent, so it is made only when asked for.
public func readSpendPlaces(_ ctx: SyncContext, _ wallet: ShieldedWallet) async throws -> SpendPlacesResult {
    let (client, meter) = (ctx.client, ctx.meter)
    let indexes = wallet.state.coins.indices.filter { !wallet.state.coins[$0].spentEntries.isEmpty && wallet.state.coins[$0].spend == nil }
    let m = try await meter.phase("history · manifest") { _ in try await client.latestManifest() }
    try checkGenesis(m, expected: wallet.state.genesis)
    if !m.servesTable("nullifiers") { throw WalletError("the server serves no nullifier table at this height") }
    var masks: MaskStore = [:]
    try await meter.phase("history · masks") { note in
        let parts = try m.nullifierReadMasks()
        try await downloadMasks(client, m, parts, into: &masks)
        note("\(parts.count) block\(parts.count == 1 ? "" : "s") of the nullifier table, dropped after the read")
    }
    var settled = 0
    var notSpent = 0
    var unread = 0
    let heldMasks = masks
    try await meter.phase("history · read spends") { note in
        var positions: [Int] = []
        for i in indexes { for p in wallet.state.coins[i].spentEntries where !positions.contains(p) && p < m.names["nullifiers"]!.entries! { positions.append(p) } }
        // One coin's record: its rows alone, as the documents recommend for one record; several coins': the sync's padding.
        let padding: Padding = indexes.count <= 1 ? .none : ctx.options.padding
        if positions.isEmpty {
            note("nothing to read")
            return
        }
        // The table's cells hold 34 bytes a record, the last one zero: reading 34 lets `settleNullifier` tell cells that are
        // no record.
        let read = try await readRecords(client, m, masks: heldMasks, name: "nullifiers", keys: positions, recordBytes: NullifierRecordLayout.cellsBytes,
                                         options: ReadOptions(padding: padding, maxCalls: ctx.options.maxCalls))
        for i in indexes {
            var coin = wallet.state.coins[i]
            let records = coin.spentEntries.compactMap { p in read.records[p].map { NullifierRecordAt(position: p, record: $0) } }
            var gaveBack = records.count < coin.spentEntries.count
            do {
                let spend = try settleNullifier(try Bytes.fromHex(coin.nullifier, length: 32), records: records, unread: { _ in gaveBack = true })
                if let spend {
                    coin.spend = .placed(height: Int(spend.height), transactionIndex: Int(spend.transactionIndex), entry: spend.position)
                    settled += 1
                } else if gaveBack {
                    unread += 1
                } else if coin.cleanReads.contains(where: { $0 != m.height }) {
                    // The second clean read, at another height than the first: every matching entry is another's.
                    coin.spend = SpendPlace.notSpent
                    notSpent += 1
                } else {
                    // One clean read: the coin stays as the file shows it, spent, until a clean read at another height.
                    if !coin.cleanReads.contains(m.height) { coin.cleanReads.append(m.height) }
                    unread += 1
                }
            } catch {
                // Two records completing one nullifier: a wrong answer. The coin stays as the file shows it.
                unread += 1
            }
            wallet.state.coins[i] = coin
        }
        note("\(describeCalls(calls: read.calls, requests: read.requests)) for \(positions.count) position\(positions.count == 1 ? "" : "s"): "
             + "\(settled) placed, \(notSpent) not spent after all, \(unread) left as the file shows them")
    }
    try wallet.save()
    return SpendPlacesResult(height: m.height, coins: indexes.count, settled: settled, notSpent: notSpent, unread: unread)
}
