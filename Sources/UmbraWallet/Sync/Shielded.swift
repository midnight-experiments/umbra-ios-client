// The shielded half's part of an update against `mod-shielded` at one target height T, as the client documents give it
// (UmbraDB `07fe2633`, `docs/private-sync/common/public-files.md`, "Every file at one height"). Ported from the web
// wallet's `src/sync/shielded.ts`:
//
// 1. `file/commitments`, `file/nullifiers` and the group roots `file/paths`, each's missing bytes as of T
//    (`GET /shielded/<T>/file/<name>`, `Range: bytes=<held>-`, no precondition), at the same time; each copy held
//    from byte 0 checked against T's `ETag` of the answer that reached its end (`FileCheck.swift`); at a first sync with
//    a start date, the date map first, read whole as of T, for where each file starts;
// 2. the scan of the new commitment entries on the device (every match a candidate, found at T), and every coin's
//    nullifier compared with the new nullifier entries, with no request;
// 3. for a private read (a sync, or what was found due after the wallet's delay), or a wallet that knows no chain yet:
//    the manifest of T (`GET /shielded/<T>/manifest`), each file's count its count and each file held from byte 0
//    checked against its etag (a first sync's files, and the bytes the topic's messages appended, are checked here);
// 4. for a private read: the masks that changed at T, the candidates' records in a padded call to `commitments` at T
//    (each settled by decrypting the coin and recomputing its commitment), and one padded call to `paths` for the groups
//    of the coins it holds no record of a full group for (in the sync a spend runs for its paths, as many calls as those
//    groups take), each path checked against T's root. A coin whose group was read full has its path assembled again at
//    every later height from public data, with no call.
//
// A module whose files a topic message brought to T skips 1 and 2, and reads as of T, for a private read, the group
// roots, which a message does not carry. No update reads the latest manifest. Where a coin was spent (`nullifiers`'
// table) is read on demand, after the sync (`readSpendPlaces`), with the latest manifest. One rule differs from the web
// wallet at `912f19c`, which follows UmbraDB `ea2d629b`: as UmbraDB's documents at `a7bcd41e` say, a coin whose
// nullifier matched an entry is shown unspent only after two clean reads of the table at different heights, not after
// one.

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
    /// The manifest of the last private read, whose masks the wallet holds: the wallet's copy.
    public var manifest: Manifest?
    /// The height every file is at: the target height of the last update, or of the last topic message applied.
    public var filesHeight: Int?
    /// The height the files were last read as of, every one of them, the group roots included (a topic message does not
    /// carry them). In memory only.
    public var readAt: Int?
    /// The date map a first sync read before it knew its chain, kept to be checked against its answer's `ETag` once the
    /// manifest of T gave the genesis. In memory only.
    public var uncheckedDateMap: FileTail?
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
    /// The height the files are at.
    var filesHeight: Int?
    /// The nullifier entries every coin was compared with when the state was written: the file is written first, so the
    /// entries past this count are compared at load. Absent in a state of an earlier build: the whole file is compared
    /// once (spec 00105, B8).
    var nullifiersCompared: Int?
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


extension ShieldedSummary {
    /// The same summary with the entries scanned and the candidates found over a whole sync or update, its passes added,
    /// and what an `earlier` private read of the run settled and dropped (spec 00105, B3).
    func over(entries: Int, candidates: Int, earlier: ShieldedSummary? = nil) -> ShieldedSummary {
        ShieldedSummary(height: height, blockTime: blockTime, entries: self.entries, nullifiers: nullifiers, newEntries: entries, newCandidates: candidates,
                        settled: settled + (earlier?.settled ?? 0), dropped: dropped + (earlier?.dropped ?? 0), pending: pending,
                        first: earlier?.first ?? first)
    }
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

    /// The height every file is at (`ShieldedState.filesHeight`).
    public var filesHeight: Int? { state.filesHeight }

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
        state.filesHeight = stored.filesHeight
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
        // A process ended between the nullifier file and the state: the entries the state was not compared with.
        _ = try markSpent(from: Swift.max(stored.nullifiersCompared ?? 0, state.start.nullifiers))
    }

    /// Compares every coin's nullifier with the nullifier entries held from entry `from` on, with no request: a match
    /// makes the coin spent. Returns how many coins became spent.
    func markSpent(from: Int) throws -> Int {
        guard nullifiersHeld > from else { return 0 }
        let range = Array(nullifiers[((from - state.start.nullifiers) * nullifierEntryBytes)...])
        var spent = 0
        for i in state.coins.indices {
            let matches = try nullifierMatches(range, nullifier: try Bytes.fromHex(state.coins[i].nullifier, length: 32), first: from)
                .filter { !state.coins[i].spentEntries.contains($0) }
            if matches.isEmpty { continue }
            if state.coins[i].spentEntries.isEmpty { spent += 1 }
            state.coins[i].spentEntries += matches
            // A new matching entry puts the question of where it was spent again.
            if state.coins[i].spend == SpendPlace.notSpent { state.coins[i].spend = nil }
            state.coins[i].cleanReads = []
        }
        return spent
    }

    /// Writes the files that changed, every block of masks, then the state.
    func save() throws {
        try writeFiles()
        let held = Set(masks.keys.map { "\(prefix)/masks/\($0)" })
        for key in try storage.keys(prefix: "\(prefix)/masks/") where !held.contains(key) { try storage.delete(key) }
        for (name, bytes) in masks { try storage.write("\(prefix)/masks/\(name)", Data(bytes)) }
        try writeState()
    }

    /// Between private reads: writes the files the topic's messages or the tail reads grew, then the state (the height
    /// the files are at, the entries scanned, the candidates, the coins' spent entries go with them). Nothing before the
    /// wallet knows its chain.
    func saveFiles() throws {
        guard !state.genesis.isEmpty else { return }
        try writeFiles()
        try writeState()
    }

    /// A file read whole again in place of the copy: the next save writes it, though its length may be the copy's (spec
    /// 00105, B7).
    func replaced(_ name: String) {
        written[name] = nil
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
                                    candidates: state.candidates, coins: state.coins, groups: groups, filesHeight: state.filesHeight,
                                    nullifiersCompared: nullifiersHeld)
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

/// `a` (decimal digits) times `b`, in decimal digits: "0" for text that is not digits.
public func multiplyDecimal(_ a: String, _ b: UInt64) -> String {
    let x = a.compactMap(\.wholeNumberValue).reversed().map { $0 }
    let y = String(b).compactMap(\.wholeNumberValue).reversed().map { $0 }
    guard !x.isEmpty, x.count == a.count else { return "0" }
    var out = [Int](repeating: 0, count: x.count + y.count + 1)
    for (i, dx) in x.enumerated() {
        for (j, dy) in y.enumerated() { out[i + j] += dx * dy }
    }
    var carry = 0
    for k in out.indices {
        let v = out[k] + carry
        out[k] = v % 10
        carry = v / 10
    }
    let text = out.reversed().map(String.init).joined().drop(while: { $0 == "0" })
    return text.isEmpty ? "0" : String(text)
}

/// What a module's part of an update did.
public struct ModuleUpdate<Summary: Sendable>: Sendable {
    /// What it did at the manifest of T: nil when it made no private read.
    public let summary: Summary?
    /// The entries its files gained.
    public let gained: Int
    /// The entries it scanned (the commitments, the first-coins map), and the candidates it found.
    public let scanned: Int
    public let found: Int
}

/// A copy that the bytes a topic message brought left unlike the file of T: the manifest of T names another etag. The
/// module's files are then at no known height, and the next update reads their tails, whose check reads it whole again.
public struct ManifestMismatch: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }
}

/// Whether an answer was `404`: a name the manifest of the height does not hold.
func isNotFound(_ error: Error) -> Bool {
    if case let .refusal(status, _, _, _, _, _)? = error as? RouteAnswerError { return status == 404 }
    if case let .server(status, _, _)? = error as? RouteAnswerError { return status == 404 }
    return false
}

/// The shielded half's part of an update at the target height T (`UpdateHow`), again from nothing after a new chain.
public func updateShielded(_ ctx: SyncContext, _ wallet: ShieldedWallet, _ how: UpdateHow) async throws -> ModuleUpdate<ShieldedSummary> {
    try await withRestarts(target: how.target, reset: { _ in wallet.reset() }, once: { try await shieldedOnce(ctx, wallet, how) }, log: ctx.log)
}

private func shieldedOnce(_ ctx: SyncContext, _ wallet: ShieldedWallet, _ how: UpdateHow) async throws -> ModuleUpdate<ShieldedSummary> {
    let (client, meter, options) = (ctx.client, ctx.meter, ctx.options)
    let target = how.target
    let copy = wallet.state.manifest
    let first = copy == nil
    let heldBefore = (wallet.commitmentsHeld, wallet.nullifiersHeld)
    let scannedBefore = wallet.state.scanned
    var found = 0

    // (1) Every file's missing bytes as of T, at the same time, and (2) the scan of them and the spends the new nullifier
    // entries show. A module whose files are at T already (a topic message in step brought them) skips both.
    let readsFiles = how.tails || wallet.state.filesHeight != target
    if readsFiles {
        // A wallet with a start date, at its first sync: the date map, read whole as of T, gives where each file starts;
        // it is checked once the manifest of T gave the genesis. A server with no date map: the files from entry 0.
        if first, wallet.state.genesis.isEmpty, let date = options.startDate, wallet.commitments.isEmpty, wallet.nullifiers.isEmpty {
            wallet.state.uncheckedDateMap = try await meter.phase("shielded · date map") { note in
                let read: FileTail
                do {
                    read = try await client.fileTail("date-map", from: 0, height: target)
                } catch where isNotFound(error) {
                    note("not served: the files are read from their first entry")
                    return nil
                }
                let map = try decodeDateMap(read.bytes)
                let (commitments, nullifiers) = try startPointer(map, date: date, stepBackDays: options.stepBackDays)
                wallet.state.start = (commitments, nullifiers)
                wallet.state.scanned = commitments
                note("as of height \(target): \(map.pointers.count) days; start at commitments \(commitments), nullifiers \(nullifiers); "
                     + "checked against the manifest of \(target)")
                return read
            }
        }
        let nullifiersFrom = wallet.nullifiersHeld
        let replaced = try await shieldedFiles(ctx, wallet, target: target, readsPaths: copy == nil || copy?.names["paths"] != nil)
        wallet.state.readAt = target
        found = try await scanNew(ctx, wallet, foundAt: target)
        try await meter.phase("shielded · spends") { note in
            // A nullifier file read whole again: every coin is compared with all of it.
            let from = replaced.nullifiers ? wallet.state.start.nullifiers : nullifiersFrom
            note(try spendsSince(ctx, wallet, from: from))
        }
    }
    wallet.state.filesHeight = target
    let gained = wallet.commitmentsHeld - heldBefore.0 + wallet.nullifiersHeld - heldBefore.1
    let scanned = wallet.state.scanned - scannedBefore

    // No private read: no manifest, no masks, no call. A wallet with no genesis yet reads the manifest of T all the
    // same, unless a private read follows: its files' etags need it.
    if !how.privateRead && (!wallet.state.genesis.isEmpty || !how.readsChain) {
        try wallet.saveFiles()
        return ModuleUpdate(summary: nil, gained: gained, scanned: scanned, found: found)
    }

    // A private read that fails goes back to the files at T, for the update to go on from there.
    let atT = wallet.snapshot()
    do {
        return try await shieldedPrivate(ctx, wallet, how, copy: copy, gained: gained, scanned: scanned, found: found)
    } catch {
        wallet.restore(atT)
        throw error
    }
}

/// (3) The manifest of T, each file held from byte 0 checked against it; (4) for a private read, the masks that changed
/// and the calls at T. A module whose files a topic message brought to T reads first, as of T, the group roots, which
/// a message does not carry.
private func shieldedPrivate(_ ctx: SyncContext, _ wallet: ShieldedWallet, _ how: UpdateHow, copy: Manifest?, gained: Int, scanned: Int,
                             found: Int) async throws -> ModuleUpdate<ShieldedSummary> {
    let (client, meter, keys, options) = (ctx.client, ctx.meter, ctx.keys, ctx.options)
    let target = how.target
    let first = copy == nil
    if wallet.state.readAt != target, copy?.names["paths"] != nil {
        try await meter.phase("shielded · files") { note in
            let before = wallet.rootsHeld
            let read = try await readTail(client, "paths", held: wallet.roots, align: nodeBytes, context: wallet.context("paths"), hash: wallet.rootsHash,
                                          height: target, identity: { try await shieldedIdentity(client, wallet, height: target) })
            apply(read, to: &wallet.roots, &wallet.rootsHash)
            if read.kind == .replace { wallet.replaced("roots") }
            wallet.state.readAt = target
            note("as of height \(target), what a topic message does not carry: group roots \(before) → \(wallet.rootsHeld); \(checkWords([read]))")
        }
    }
    let manifest = try await meter.phase("shielded · manifest") { note in
        let m = try await client.manifestAt(target, genesis: wallet.state.genesis.isEmpty ? nil : wallet.state.genesis)
        try checkGenesis(m, expected: options.expectedGenesis)
        if !wallet.state.genesis.isEmpty && m.genesis != wallet.state.genesis { throw SyncRestart(why: .genesis, message: "the server's genesis is not the copy's") }
        try servesShielded(m)
        if m.height != target { throw WalletError("the manifest of height \(target) is of height \(m.height)") }
        wallet.state.genesis = m.genesis
        note("height \(m.height); the files against its etags: \(try checkShieldedFiles(wallet, m))")
        return m
    }
    guard how.privateRead else {
        try wallet.saveFiles()
        return ModuleUpdate(summary: nil, gained: gained, scanned: scanned, found: found)
    }

    // The masks of the names whose masks a wallet keeps current at a sync: `commitments` and `paths`.
    try await meter.phase("shielded · masks") { note in
        let parts = try masksToRead(copy, manifest, wallet)
        try await downloadMasks(client, manifest, parts, into: &wallet.masks)
        note("\(parts.count) block\(parts.count == 1 ? "" : "s") at height \(manifest.height)")
    }

    // The candidates' records, in the call to `commitments` at T; a coin settled here is compared with the whole
    // nullifier file.
    var settled = 0
    var dropped = 0
    try await meter.phase("shielded · read coins") { note in
        let pending = wallet.state.candidates
        let read = try await readRecords(client, manifest, masks: wallet.masks, name: "commitments", keys: pending.map(\.position),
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
                var coin = WalletCoin(position: candidate.position, commitment: Bytes.hex(result.commitment), nonce: Bytes.hex(c.nonce),
                                      type: Bytes.hex(c.type), value: c.value.description, nullifier: Bytes.hex(nullifier),
                                      foundAt: manifest.height, spentEntries: [], spend: nil, cleanReads: [], pathHeight: nil, sentIn: nil)
                coin.spentEntries = try nullifierMatches(wallet.nullifiers, nullifier: nullifier, first: wallet.state.start.nullifiers)
                coins.append(coin)
                settled += 1
            }
        }
        wallet.state.candidates = left
        wallet.state.coins += coins
        wallet.state.coins.sort { $0.position < $1.position }
        let spent = coins.filter { !$0.spentEntries.isEmpty }.count
        note("\(describeCalls(calls: read.calls, requests: read.requests)), \(read.rows) of its rows the wallet's: \(settled) coin\(settled == 1 ? "" : "s") settled"
             + (spent > 0 ? " (\(spent) spent already)" : "") + ", \(left.count) left for the next sync")
    }

    // The paths: one padded call on the wallet's schedule, then every held path assembled against T's root.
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
            if (options.readShieldedPaths && how.callsPaths) || how.allPaths {
                // The groups the wallet holds no full record of, as many as one call carries; the rest wait for the next read.
                // In a spend's sync (`allPaths`), every one of them, in as many calls as they take.
                let room = how.allPaths ? Int.max : try manifest.profile.requestsPerTable(tables: pathsEntry.tables!)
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
                                                   options: ReadOptions(padding: options.padding, maxCalls: how.allPaths ? Int.max : 1))
                sent = (result.calls, result.requests)
                for group in wanted {
                    guard let record = result.records[group] else { continue }
                    // Kept only once a coin's path through it leads to the manifest's root (below).
                    wallet.groups[group] = GroupRecord(record: Data(record), full: groupsNow.openGroup != group, height: manifest.height)
                    read += 1
                }
            }
            let memo = try wallet.memo()
            let tree = wallet.tree
            let (assembled, failed) = assemblePaths(&wallet.state.coins, groups: &wallet.groups, unspent: unspent, height: manifest.height,
                                                    log: ctx.log) { position, record in
                _ = try merklePath(hash, roots: roots, position: position, record: record,
                                   options: PathOptions(expectedRoot: expectedRoot, memo: memo, tree: tree))
            }
            note("\(describeCalls(calls: sent.calls, requests: sent.requests)) reading \(read) group\(read == 1 ? "" : "s"); \(assembled) "
                 + "path\(assembled == 1 ? "" : "s") lead to the root of height \(manifest.height)" + (failed > 0 ? "; \(failed) failed their check" : ""))
        }
    }

    // The manifest whose masks the wallet holds: the copy a later sync's `changesSince` starts from.
    wallet.state.manifest = manifest
    try await meter.phase("shielded · save") { _ in try wallet.save() }
    return ModuleUpdate(summary: ShieldedSummary(height: manifest.height, blockTime: manifest.blockTime, entries: manifest.names["commitments"]!.entries!,
                                                 nullifiers: manifest.names["nullifiers"]!.entries!, newEntries: scanned,
                                                 newCandidates: found, settled: settled, dropped: dropped, pending: wallet.state.candidates.count, first: first),
                        gained: gained, scanned: scanned, found: found)
}

/// The paths of the coins at `unspent` (indices in `coins`) through the group records held: a coin whose group's slot
/// holds its commitment and whose path `check` takes (it throws when the path does not lead to the root) is at
/// `height`. The paths assembled and the ones that failed.
func assemblePaths(_ coins: inout [WalletCoin], groups: inout [Int: GroupRecord], unspent: [Int], height: Int, log: (String) -> Void,
                   check: (_ position: Int, _ record: [UInt8]) throws -> Void) -> (assembled: Int, failed: Int) {
    var assembled = 0
    var failed = 0
    for i in unspent {
        let position = coins[i].position
        let group = position / groupSize
        // A group read while filling leads only to the root of the height it was read at.
        guard let held = groups[group], held.full || held.height == height else { continue }
        do {
            let slot = position % groupSize
            let record = [UInt8](held.record)
            if Array(record[(slot * nodeBytes)..<((slot + 1) * nodeBytes)]) != (try Bytes.fromHex(coins[i].commitment, length: 32)) {
                throw WalletError("the group's slot does not hold the coin's commitment")
            }
            try check(position, record)
            coins[i].pathHeight = height
            assembled += 1
        } catch {
            // Wrong cells or roots: the record is not kept, and the next scheduled read reads the group again. Every coin
            // in it loses its height, as its path came from that record (spec 00105, B2).
            failed += 1
            if held.height == height {
                groups[group] = nil
                for j in coins.indices where coins[j].position / groupSize == group { coins[j].pathHeight = nil }
            }
            log("shielded path of position \(position): \(errorMessage(error))")
        }
    }
    return (assembled, failed)
}

/// The files as of T against the manifest of T: each count exactly the manifest's (the files are at its height), and each
/// file held from byte 0 hashed to its etag (a first sync's, read before the genesis was known, and the bytes topic
/// messages appended, checked here first), the date map of a first sync against its own answer's. Returns the names
/// checked; throws `ManifestMismatch` for a file that differs.
func checkShieldedFiles(_ wallet: ShieldedWallet, _ m: Manifest) throws -> String {
    let counts = (m.names["commitments"]!.entries!, m.names["nullifiers"]!.entries!, m.names["paths"] == nil ? wallet.rootsHeld : try m.groupsOf("paths").fullGroups)
    if wallet.commitmentsHeld != counts.0 || wallet.nullifiersHeld != counts.1 || wallet.rootsHeld != counts.2 {
        throw ManifestMismatch(message: "the files held as of height \(m.height) (commitments \(wallet.commitmentsHeld), nullifiers \(wallet.nullifiersHeld), "
                                   + "group roots \(wallet.rootsHeld)) are not its manifest's counts (\(counts.0), \(counts.1), \(counts.2))")
    }
    var checked: [String] = []
    do {
        if wallet.state.start.commitments == 0 { checked.append(try checkAgainstManifest("commitments", wallet.commitments, wallet.context("commitments"), &wallet.commitmentsHash, m)) }
        if wallet.state.start.nullifiers == 0 { checked.append(try checkAgainstManifest("nullifiers", wallet.nullifiers, wallet.context("nullifiers"), &wallet.nullifiersHash, m)) }
        if m.names["paths"] != nil { checked.append(try checkAgainstManifest("paths", wallet.roots, wallet.context("paths"), &wallet.rootsHash, m)) }
    } catch let error as WalletError {
        throw ManifestMismatch(message: error.message)
    }
    if let dateMap = wallet.state.uncheckedDateMap {
        guard let etag = dateMap.etag, try fileEtag(wallet.context("date-map"), bytes: dateMap.bytes) == etag else {
            throw WalletError("file/date-map does not hash to its ETag")
        }
        wallet.state.uncheckedDateMap = nil
        checked.append("date-map")
    }
    return checked.isEmpty ? "none (held from a date)" : checked.joined(separator: ", ")
}

/// The phase `shielded · files`: `file/commitments`, `file/nullifiers` and, when `readsPaths`, the group roots
/// `file/paths`, each's missing bytes as of T, at the same time (with no manifest to pin them, each file is read on its
/// own); each held from byte 0 checked against T's `ETag` of the answer that reached its end, once the wallet knows its
/// chain. A server that serves no `paths` (`404`) is read without it. Nothing of the wallet changes until all three are
/// in. Returns which files were read whole again in place of the copy.
func shieldedFiles(_ ctx: SyncContext, _ wallet: ShieldedWallet, target: Int, readsPaths: Bool) async throws -> (commitments: Bool, nullifiers: Bool) {
    let client = ctx.client
    let identity: () async throws -> Void = { try await shieldedIdentity(client, wallet, height: target) }
    return try await ctx.meter.phase("shielded · files") { note in
        let heldBefore = (wallet.commitmentsHeld, wallet.nullifiersHeld, wallet.rootsHeld)
        let start = wallet.state.start
        let (commitments, nullifiers, roots) = (wallet.commitments, wallet.nullifiers, wallet.roots)
        let (commitmentsHash, nullifiersHash, rootsHash) = (wallet.commitmentsHash, wallet.nullifiersHash, wallet.rootsHash)
        let known = !wallet.state.genesis.isEmpty
        let unchecked = known ? "held from a date" : "checked against the manifest, the chain not known yet"
        let contexts = (known && start.commitments == 0 ? wallet.context("commitments") : nil, known && start.nullifiers == 0 ? wallet.context("nullifiers") : nil,
                        known ? wallet.context("paths") : nil)
        async let commitmentsRead = readTail(client, "commitments", held: commitments, heldFrom: start.commitments * commitmentEntryBytes,
                                             align: commitmentEntryBytes, context: contexts.0, hash: commitmentsHash, height: target, unchecked: unchecked,
                                             identity: identity)
        async let nullifiersRead = readTail(client, "nullifiers", held: nullifiers, heldFrom: start.nullifiers * nullifierEntryBytes,
                                            align: nullifierEntryBytes, context: contexts.1, hash: nullifiersHash, height: target, unchecked: unchecked,
                                            identity: identity)
        async let rootsRead = optionalRead {
            try await readTailIf(readsPaths, client, "paths", held: roots, align: nodeBytes, context: contexts.2, hash: rootsHash, height: target,
                                 unchecked: unchecked, identity: identity)
        }
        let (c, n, p) = try await (commitmentsRead, nullifiersRead, rootsRead)
        apply(c, to: &wallet.commitments, &wallet.commitmentsHash)
        apply(n, to: &wallet.nullifiers, &wallet.nullifiersHash)
        if let p { apply(p, to: &wallet.roots, &wallet.rootsHash) }
        for (name, read) in [("commitments", c), ("nullifiers", n), ("roots", p)] where read?.kind == .replace { wallet.replaced(name) }
        // A commitments file read whole again is scanned again from its start.
        if c.kind == .replace { wallet.state.scanned = wallet.state.start.commitments }
        note("as of height \(target): commitments \(heldBefore.0) → \(wallet.commitmentsHeld), nullifiers \(heldBefore.1) → \(wallet.nullifiersHeld), "
             + "group roots \(heldBefore.2) → \(wallet.rootsHeld); \(checkWords([c, n] + (p.map { [$0] } ?? [])))")
        return (c.kind == .replace, n.kind == .replace)
    }
}

/// A read of a file a server may not serve: nil for a `404`.
func optionalRead<T>(_ body: () async throws -> T?) async throws -> T? {
    do { return try await body() } catch where isNotFound(error) { return nil }
}

/// Compares every coin's nullifier with the nullifier entries from entry `from` on, with no request: a match makes the
/// coin spent at once (an update's new entries; a coin settled by a call is compared with the whole file then).
/// Returns the note.
func spendsSince(_ ctx: SyncContext, _ wallet: ShieldedWallet, from: Int) throws -> String {
    guard wallet.nullifiersHeld > from else { return "no new entries" }
    let spent = try wallet.markSpent(from: from)
    let note = "\(wallet.nullifiersHeld - from) new entries; \(spent) coin\(spent == 1 ? "" : "s") newly spent"
    ctx.log("shielded spends: \(wallet.nullifiersHeld - from) new nullifier entries, \(spent) coin\(spent == 1 ? "" : "s") newly spent")
    return note
}

/// The scan of the commitment entries not scanned yet, on the device: every match is a candidate, found at `foundAt`
/// (the height its bytes are of). Returns how many.
func scanNew(_ ctx: SyncContext, _ wallet: ShieldedWallet, foundAt: Int?) async throws -> Int {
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
            candidates.append(ShieldedCandidate(position: wallet.state.scanned + hit, entry: Data(entry), tries: 0, foundHeight: foundAt))
        }
        let count = entries.count / commitmentEntryBytes
        wallet.state.scanned += count
        let known = Set(wallet.state.candidates.map(\.position) + wallet.state.coins.map(\.position))
        let added = candidates.filter { !known.contains($0.position) }
        wallet.state.candidates += added
        note("\(count) entries by \(ctx.scanner.name): \(candidates.count) candidate\(candidates.count == 1 ? "" : "s")")
        return added.count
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

/// Throws unless a `mod-shielded` manifest serves the two files an update needs.
private func servesShielded(_ m: Manifest) throws {
    for name in ["commitments", "nullifiers"] where m.names[name] == nil {
        throw WalletError("the server's mod-shielded serves no \(name): nothing to sync")
    }
}

/// Throws `SyncRestart` when the `mod-shielded` manifest of the target height is of another chain than the wallet's:
/// what a file that does not hash to its `ETag`, or is shorter than held, is first asked. Nothing before the wallet knows
/// its chain.
func shieldedIdentity(_ client: ModuleClient, _ wallet: ShieldedWallet, height: Int) async throws {
    guard !wallet.state.genesis.isEmpty else { return }
    let m = try await client.manifestAt(height)
    if m.genesis != wallet.state.genesis { throw SyncRestart(why: .genesis, message: "the server's genesis is not the copy's") }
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
