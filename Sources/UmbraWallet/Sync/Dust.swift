// Dust sync against `mod-dust`, as the client documents give it. Ported from the web wallet's `src/sync/dust.ts`, step
// by step. At every sync, at one height:
//
// 1. the latest manifest: its genesis and its ledger era checked (a new era drops everything held);
// 2. the public files from the counts held: the first-coins map, its change log (a returning wallet), the spend file
//    from the chunk holding its next entry with the index `spends-chunks`, the group roots of both trees;
// 3. the map scanned with the wallet's Dust public key: every match is a candidate;
// 4. the masks of every block served of `paths`, `first-coins` and `generation-paths` (a returning wallet: the blocks
//    `changesSince` lists);
// 5. one padded call to `first-coins` for the candidates' records;
// 6. the walk, with no call: from each chain's coin through the spend file, every entry whose 4 bytes are the coin's
//    nullifier's opening a branch, every coin reached kept;
// 7. one padded call to `paths` for the groups of every coin kept: a coin passes when its slot holds the commitment the
//    wallet computed; each chain ends at the last coin that passed, whose path is checked against the manifest's root;
// 8. one padded call to `generation-paths` for the groups of the chains' generation records, each slot checked against
//    the leaf the wallet hashes from its own record and key, each path against the manifest's root.
//
// The three calls are sent at every sync, whatever the wallet found, so their number and time say nothing of it.
//
// The walk runs on an explicit stack rather than by recursion (a chain of fees can be thousands of coins long, deeper
// than a thread's stack), in the same order: a coin's branches in the order of their spend entries, each walked to its
// end before the next.

import Foundation
import PsClient
import UmbraClient

/// A Dust coin of the wallet, as the ledger's `QualifiedDustOutput` without its owner (the wallet's key).
public struct DustCoin: Codable, Hashable, Sendable {
    /// Its value when it was made, in specks, decimal.
    public let initialValue: String
    /// Its nonce, a field element, 32 bytes little-endian.
    public let nonce: Data
    /// Its place in its chain: 0 for a first coin.
    public let seq: UInt32
    /// When it was made, in seconds since 1970 (the web wallet keeps milliseconds, always whole seconds).
    public let ctime: UInt64
    /// The Night output's initial nonce, hex.
    public let backingNight: String
    /// Its position in the Dust commitment tree.
    public let mtIndex: Int
}

/// Where a chain stands after a sync's check.
public enum DustChainStatus: String, Codable, Hashable, Sendable {
    /// Every coin after its last was read and failed, or there was none.
    case checked
    /// A coin after its last did not fit the sync's call.
    case waiting
    /// A coin after its last lies past the tree's size at the height.
    case notCheckable = "not-checkable"
}

/// A chain of the wallet: a first coin and the coins its spends made.
public struct DustChain: Codable, Hashable, Sendable {
    /// The first coin's map index, which is its generation index.
    public let index: Int
    /// The first-coin record, 64 bytes, its spent time kept current from the change log.
    public var record: Data
    public let first: DustCoin
    /// The coin the chain ends at: the last one that passed the check.
    public var last: DustCoin
    /// Spends walked from the first coin to `last`.
    public var steps: Int
    public var status: DustChainStatus
    /// The height whose `paths` root the last coin's commitment path led to.
    public var commitmentPathHeight: Int?
    /// The height whose `generation-paths` root the generation record's path led to.
    public var generationPathHeight: Int?
    /// The last coin's 32 siblings at `commitmentPathHeight`: what a fee paid with it takes.
    public var commitmentPath: [Data]?
    /// The Night record's 32 siblings at `generationPathHeight`.
    public var generationPath: [Data]?
    /// The hash of a transaction this wallet sent whose fee `last` paid, until a sync walks past it.
    public var sentIn: String?
}

/// A map index that matched the wallet's key and is not settled yet.
public struct DustCandidate: Codable, Hashable, Sendable {
    public let index: Int
    /// Syncs whose read did not settle it.
    public var tries: Int
}

/// What the Dust half holds besides its files.
public struct DustState: Sendable {
    public var genesis = ""
    public var eraFirstHeight = -1
    /// The manifest of the last sync: the wallet's copy.
    public var manifest: Manifest?
    /// The first entry held of `spends` (a multiple of 4,096) and of `first-coins`.
    public var start: (spends: Int, firstCoins: Int) = (0, 0)
    /// Entries of the map scanned, from the file's start.
    public var scanned = 0
    /// Entries of the change log applied; nil until the first read of the wallet's records.
    public var changesHeld: Int?
    public var candidates: [DustCandidate] = []
    public var chains: [DustChain] = []
}

/// The Dust half's state in the wallet's property list.
public struct DustStored: Codable, Sendable {
    var genesis: String
    var eraFirstHeight: Int
    /// The manifest copy's canonical text.
    var manifest: String?
    var start: [Int]
    var scanned: Int
    var changesHeld: Int?
    var candidates: [DustCandidate]
    var chains: [DustChain]
}

/// The spend file's entries held, one column a value, from entry `first`.
public struct SpendColumns: Hashable, Sendable {
    public var first: Int
    /// Each entry's 4-byte prefix as a little-endian word.
    public var prefixes: [UInt32] = []
    /// Seconds since 1970.
    public var declaredTimes: [Int] = []
    public var positions: [Int] = []
    /// Specks.
    public var fees: [Unsigned128] = []

    public init(first: Int = 0) { self.first = first }

    public var count: Int { prefixes.count }

    /// The bytes the web wallet counts as held: 4 for a prefix, 8 for a time, 8 for a position and 16 for a fee.
    public var heldBytes: Int { count * (4 + 8 + 8 + 16) }

    /// The columns as stored: the first entry and the count (8 bytes each), then each column whole, little-endian.
    var bytes: [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(16 + heldBytes)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        put(UInt64(first))
        put(UInt64(count))
        for p in prefixes { put(p) }
        for t in declaredTimes { put(UInt64(t)) }
        for p in positions { put(UInt64(p)) }
        for f in fees {
            put(f.low)
            put(f.high)
        }
        return out
    }

    init(bytes: [UInt8]) throws {
        guard bytes.count >= 16 else { throw WalletError("the stored spend entries are \(bytes.count) bytes") }
        first = Int(Bytes.readLittleEndian(bytes, at: 0, count: 8))
        let n = Int(Bytes.readLittleEndian(bytes, at: 8, count: 8))
        guard bytes.count == 16 + n * 36 else { throw WalletError("the stored spend entries are \(bytes.count) bytes for \(n) entries") }
        var at = 16
        prefixes = (0..<n).map { i in UInt32(Bytes.readLittleEndian(bytes, at: at + 4 * i, count: 4)) }
        at += 4 * n
        declaredTimes = (0..<n).map { i in Int(Bytes.readLittleEndian(bytes, at: at + 8 * i, count: 8)) }
        at += 8 * n
        positions = (0..<n).map { i in Int(Bytes.readLittleEndian(bytes, at: at + 8 * i, count: 8)) }
        at += 8 * n
        fees = (0..<n).map { i in
            Unsigned128(high: Bytes.readLittleEndian(bytes, at: at + 16 * i + 8, count: 8), low: Bytes.readLittleEndian(bytes, at: at + 16 * i, count: 8))
        }
    }

    /// Entries appended at the end.
    mutating func append(prefixes p: [UInt32], declaredTimes t: [Int], positions q: [Int], fees f: [Unsigned128]) {
        prefixes += p
        declaredTimes += t
        positions += q
        fees += f
    }

    /// The first entry held whose position is above `position`: positions rise from entry to entry.
    func firstAbove(_ position: Int) -> Int {
        var low = 0
        var high = positions.count
        while low < high {
            let mid = (low + high) / 2
            if positions[mid] > position { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// The first entry at or after `from` whose prefix is `word`, or nil.
    func index(of word: UInt32, from: Int) -> Int? {
        if from >= prefixes.count { return nil }
        return prefixes.withUnsafeBufferPointer { p in
            var i = Swift.max(0, from)
            while i < p.count {
                if p[i] == word { return i }
                i += 1
            }
            return nil
        }
    }
}

/// What a sync did, for the report.
public struct DustSummary: Equatable, Sendable, Codable {
    public let height: Int
    public let blockTime: String
    public let eraFirstHeight: Int
    public let firstCoins: Int
    public let spends: Int
    public let leaves: Int
    public let newCandidates: Int
    public let newChains: Int
    public let moved: Int
    public let pending: Int
    public let first: Bool
}

/// The wallet's Dust half: what it holds, kept in storage between sessions.
public final class DustWallet {
    public var state = DustState()
    /// `file/first-coins` from entry `start.firstCoins`.
    public var map: [UInt8] = []
    public var spends = SpendColumns()
    /// `file/paths`: the Dust commitment tree's full groups' roots.
    public var roots: [UInt8] = []
    /// `file/generation-paths`: the generation tree's full groups' roots, as at the copy's height.
    public var generationRoots: [UInt8] = []
    public var masks: MaskStore = [:]
    private var memoHeld: UpperMemo?

    public let storage: Storage
    /// `<wallet prefix>/dust`.
    public let prefix: String
    let stateFile: WalletStateFile
    /// What each file held when last written, so a save writes only what changed.
    private var written: [String: String] = [:]

    init(storage: Storage, prefix: String, stateFile: WalletStateFile) {
        self.storage = storage
        self.prefix = prefix
        self.stateFile = stateFile
    }

    public var mapHeld: Int { state.start.firstCoins + map.count / firstCoinMapEntryBytes }
    public var spendsHeld: Int { spends.first + spends.count }

    public var tree: TreeId { TreeId.dustCommitments(genesis: state.genesis, eraFirstHeight: state.eraFirstHeight) }
    public var generationTree: TreeId { TreeId.dustGenerations(genesis: state.genesis, eraFirstHeight: state.eraFirstHeight) }

    func memo() throws -> UpperMemo {
        if let m = memoHeld, m.tree == tree.name { return m }
        let m = try UpperMemo(tree: tree)
        memoHeld = m
        return m
    }

    /// What it held, to go back to after a sync that failed.
    struct Snapshot {
        let state: DustState
        let map: [UInt8], roots: [UInt8], generationRoots: [UInt8]
        let spends: SpendColumns
        let masks: MaskStore
        let memo: UpperMemo?
        let written: [String: String]
    }

    func snapshot() -> Snapshot {
        Snapshot(state: state, map: map, roots: roots, generationRoots: generationRoots, spends: spends, masks: masks, memo: memoHeld, written: written)
    }

    func restore(_ s: Snapshot) {
        state = s.state
        map = s.map
        roots = s.roots
        generationRoots = s.generationRoots
        spends = s.spends
        masks = s.masks
        memoHeld = s.memo
        written = s.written
    }

    /// Reads what an earlier session stored.
    func load() throws {
        guard let stored = stateFile.record.dust else { return }
        state.genesis = stored.genesis
        state.eraFirstHeight = stored.eraFirstHeight
        state.manifest = try stored.manifest.map { try parseManifest(.dust, $0) }
        state.start = (stored.start[0], stored.start[1])
        state.scanned = stored.scanned
        state.changesHeld = stored.changesHeld
        state.candidates = stored.candidates
        state.chains = stored.chains
        map = [UInt8](try storage.read("\(prefix)/map") ?? Data())
        spends = try storage.read("\(prefix)/spends").map { try SpendColumns(bytes: [UInt8]($0)) } ?? SpendColumns(first: state.start.spends)
        roots = [UInt8](try storage.read("\(prefix)/roots") ?? Data())
        generationRoots = [UInt8](try storage.read("\(prefix)/generation-roots") ?? Data())
        written = ["map": signature(map), "spends": spendsSignature, "roots": signature(roots), "generation-roots": Bytes.sha256Hex(generationRoots)]
        masks = [:]
        for key in try storage.keys(prefix: "\(prefix)/masks/") {
            let name = String(key.dropFirst("\(prefix)/masks/".count))
            if let bytes = try storage.read(key) { masks[name] = [UInt8](bytes) }
        }
    }

    private func signature(_ bytes: [UInt8]) -> String { String(bytes.count) }
    private var spendsSignature: String { "\(spends.first):\(spends.count)" }

    /// Writes the files that changed, every block of masks, then the state. The appended files are compared by length;
    /// the generation roots, which change in place, by their digest.
    func save() throws {
        let files: [(String, String, () -> [UInt8])] = [
            ("map", signature(map), { self.map }),
            ("spends", spendsSignature, { self.spends.bytes }),
            ("roots", signature(roots), { self.roots }),
            ("generation-roots", Bytes.sha256Hex(generationRoots), { self.generationRoots }),
        ]
        for (name, sign, bytes) in files where written[name] != sign {
            try storage.write("\(prefix)/\(name)", Data(bytes()))
            written[name] = sign
        }
        let held = Set(masks.keys.map { "\(prefix)/masks/\($0)" })
        for key in try storage.keys(prefix: "\(prefix)/masks/") where !held.contains(key) { try storage.delete(key) }
        for (name, bytes) in masks { try storage.write("\(prefix)/masks/\(name)", Data(bytes)) }
        let stored = DustStored(genesis: state.genesis, eraFirstHeight: state.eraFirstHeight, manifest: try state.manifest.map { try writeManifest($0) },
                                start: [state.start.spends, state.start.firstCoins], scanned: state.scanned, changesHeld: state.changesHeld,
                                candidates: state.candidates, chains: state.chains)
        try stateFile.update { $0.dust = stored }
    }

    /// Drops everything held in memory: a new chain, or a new ledger era. The next save writes over what is stored.
    func reset() {
        state = DustState()
        map = []
        spends = SpendColumns()
        roots = []
        generationRoots = []
        masks = [:]
        memoHeld = nil
        written = [:]
    }

    /// Drops everything held, in memory and in storage.
    func forget() throws {
        reset()
        for key in try storage.keys(prefix: "\(prefix)/") { try storage.delete(key) }
        try stateFile.update { $0.dust = nil }
    }
}

// MARK: - The ledger's values of a chain

/// The Dust parameters of a manifest, as the ledger takes them.
public func dustParameters(_ manifest: Manifest) throws -> LedgerDustParameters {
    guard let p = manifest.parameters else { throw WalletError("the mod-dust manifest has no Dust parameters") }
    guard let rate = UInt32(exactly: p.generationDecayRate) else { throw WalletError("the Dust generation decay rate \(p.generationDecayRate) is not a u32") }
    return LedgerDustParameters(nightDustRatio: p.nightDustRatio, generationDecayRate: rate, dustGracePeriodSeconds: p.dustGracePeriodSeconds)
}

/// A chain's generation record as the ledger takes it.
public func generationInfo(owner: [UInt8], record: [UInt8]) throws -> LedgerGenerationInfo {
    let parts = try firstCoinRecordParts(record)
    return LedgerGenerationInfo(value: String(parts.nightValue), owner: Data(owner), nonce: Data(parts.initialNonce), dtime: parts.spentTime)
}

/// The ledger's output of a coin of the wallet.
func qualified(_ coin: DustCoin, owner: [UInt8]) throws -> LedgerDustOutput {
    LedgerDustOutput(initialValue: coin.initialValue, owner: Data(owner), nonce: coin.nonce, seq: coin.seq, ctime: coin.ctime,
                     backingNight: Data(try Bytes.fromHex(coin.backingNight, length: 32)), mtIndex: UInt64(coin.mtIndex))
}

func coinOf(_ q: LedgerDustOutput) -> DustCoin {
    DustCoin(initialValue: q.initialValue, nonce: q.nonce, seq: q.seq, ctime: q.ctime, backingNight: Bytes.hex(q.backingNight), mtIndex: Int(q.mtIndex))
}

/// The first coin of a first-coin record for the wallet's key (`dust/first-coins.md`, "Settling a candidate").
public func firstCoinOf(owner: [UInt8], record: [UInt8]) throws -> DustCoin {
    let parts = try firstCoinRecordParts(record)
    return DustCoin(initialValue: parts.initialValue.description, nonce: Data(try RustDust.firstNonce(backingNight: parts.initialNonce, owner: owner)),
                    seq: 0, ctime: parts.creationTime, backingNight: Bytes.hex(parts.initialNonce), mtIndex: Int(parts.position))
}

/// What a chain's last coin is worth at `now` (seconds), in specks: the ledger's `updatedValue`.
public func chainValue(owner: [UInt8], chain: DustChain, now: UInt64, parameters: LedgerDustParameters) throws -> String {
    try RustDust.updatedValue(ctime: chain.last.ctime, initialValue: chain.last.initialValue,
                              generation: try generationInfo(owner: owner, record: [UInt8](chain.record)), now: now, parameters: parameters)
}

// MARK: - The walk

/// What the walk takes from the ledger for one chain: a coin's nullifier's first 4 bytes as a little-endian word, the
/// coin a spend of it makes, and its commitment. The sync's is the Rust library's; a test may give its own.
protocol DustDerivation {
    func nullifierWord(_ coin: DustCoin) throws -> UInt32
    func successor(_ coin: DustCoin, declaredTime: Int, fee: Unsigned128, position: Int) throws -> DustCoin
    func commitment(_ coin: DustCoin) throws -> [UInt8]
}

/// The ledger's derivation for a chain of the wallet's: its key, the chain's generation record, the parameters.
struct LedgerDerivation: DustDerivation {
    let owner: [UInt8]
    let keys: WalletKeys
    let generation: LedgerGenerationInfo
    let parameters: LedgerDustParameters

    func nullifierWord(_ coin: DustCoin) throws -> UInt32 {
        let n = try RustDust.nullifier(try qualified(coin, owner: owner), keys)
        return UInt32(n[0]) | UInt32(n[1]) << 8 | UInt32(n[2]) << 16 | UInt32(n[3]) << 24
    }

    func successor(_ coin: DustCoin, declaredTime: Int, fee: Unsigned128, position: Int) throws -> DustCoin {
        coinOf(try RustDust.successor(try qualified(coin, owner: owner), now: UInt64(declaredTime), fee: fee.description, position: UInt64(position),
                                      generation: generation, keys: keys, parameters: parameters))
    }

    func commitment(_ coin: DustCoin) throws -> [UInt8] {
        try RustDust.commitment(try qualified(coin, owner: owner))
    }
}

/// A coin the walk reached: the commitment the wallet computes for it, and the coins derived from it.
final class Reached {
    let coin: DustCoin
    let commitment: [UInt8]
    let next: [Reached]
    /// Spends from the walk's start coin.
    let depth: Int
    /// Its group's record, when the sync's call read it.
    var record: [UInt8]?

    init(coin: DustCoin, commitment: [UInt8], next: [Reached], depth: Int) {
        self.coin = coin
        self.commitment = commitment
        self.next = next
        self.depth = depth
    }

    /// The coins from this one, breadth first: the order they are put in the sync's call.
    var inOrder: [Reached] {
        var out: [Reached] = []
        var queue = [self]
        var at = 0
        while at < queue.count {
            let coin = queue[at]
            at += 1
            out.append(coin)
            queue += coin.next
        }
        return out
    }
}

/// A walk deeper than any real chain of fees is a loop of chance matches: it stops there.
let walkDepthLimit = 100_000

/// The walk of one chain from `start` through the spend entries held: every entry after a coin's position whose 4 bytes
/// are the coin's nullifier's opens a branch. No request is made. `searched` is told of each search: the coin, its
/// word, and the first entry looked at.
func walk(_ spends: SpendColumns, from start: DustCoin, _ derive: DustDerivation,
          searched: ((DustCoin, UInt32, Int) -> Void)? = nil) throws -> Reached {
    struct Frame {
        let coin: DustCoin
        let depth: Int
        let word: UInt32
        var from: Int
        var next: [Reached] = []
    }
    func frame(_ coin: DustCoin, _ depth: Int) throws -> Frame {
        let word = try derive.nullifierWord(coin)
        let from = spends.firstAbove(coin.mtIndex)
        searched?(coin, word, from)
        return Frame(coin: coin, depth: depth, word: word, from: depth < walkDepthLimit ? from : spends.count)
    }
    var stack = [try frame(start, 0)]
    while true {
        let top = stack.count - 1
        if let i = spends.index(of: stack[top].word, from: stack[top].from) {
            stack[top].from = i + 1
            let successor = try derive.successor(stack[top].coin, declaredTime: spends.declaredTimes[i], fee: spends.fees[i], position: spends.positions[i])
            stack.append(try frame(successor, stack[top].depth + 1))
            continue
        }
        let done = stack.removeLast()
        let node = Reached(coin: done.coin, commitment: try derive.commitment(done.coin), next: done.next, depth: done.depth)
        if stack.isEmpty { return node }
        stack[stack.count - 1].next.append(node)
    }
}

/// Whether a coin passed the check: its group was read and its slot holds the commitment the wallet computed.
func passed(_ coin: Reached) -> Bool {
    guard let record = coin.record else { return false }
    let slot = coin.coin.mtIndex % groupSize
    return Array(record[(slot * nodeBytes)..<((slot + 1) * nodeBytes)]) == coin.commitment
}

/// Where a position's group lies in a group table: the group, and its record's table and row.
struct GroupPlace: Hashable {
    let group: Int
    let table: Int
    let row: Int
}

/// The coins of the walks the sync's one call to `paths` reads, in order (each walk breadth first), and their groups in
/// the order first met: every coin below the tree's size whose row fits the call (`room` rows a table).
func coinsForCall(_ roots: [Reached], leaves: Int, room: Int, place: (Int) throws -> GroupPlace) throws -> (coins: [Reached], groups: [Int]) {
    var taken: [Int: Set<Int>] = [:]
    var coins: [Reached] = []
    var groups: [Int] = []
    var seen = Set<Int>()
    for root in roots {
        for coin in root.inOrder {
            if coin.coin.mtIndex >= leaves { continue }
            let p = try place(coin.coin.mtIndex)
            var rows = taken[p.table] ?? []
            if !rows.contains(p.row) && rows.count >= room { continue }
            rows.insert(p.row)
            taken[p.table] = rows
            if !seen.contains(p.group) {
                seen.insert(p.group)
                groups.append(p.group)
            }
            coins.append(coin)
        }
    }
    return (coins, groups)
}

/// Where a chain whose start coin passed ends: the last coin reached through coins that passed, from which no single
/// coin passed (two coins derived from one coin both passing would be two spends of one coin: the chain stays where it
/// is); and its status.
func chainEnd(_ root: Reached, leaves: Int) -> (at: Reached, status: DustChainStatus) {
    var at = root
    while true {
        let next = at.next.filter(passed)
        if Set(next.map(\.coin.mtIndex)).count > 1 { break }
        guard let first = next.first else { break }
        at = first
    }
    let unread = at.next.filter { $0.record == nil }
    let status: DustChainStatus = unread.isEmpty ? .checked : unread.contains { $0.coin.mtIndex >= leaves } ? .notCheckable : .waiting
    return (at, status)
}

// MARK: - The sync

/// One sync of the wallet's Dust half.
public func syncDust(_ ctx: SyncContext, _ wallet: DustWallet) async throws -> DustSummary {
    guard ctx.keys.hasDust(), ctx.keys.dustPublicKey() != nil else {
        throw WalletError("this wallet has no Dust key (it was opened from a Zswap seed)")
    }
    return try await withRestarts(reset: { _ in wallet.reset() }, once: { try await dustSyncOnce(ctx, wallet) }, log: ctx.log)
}

private func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

private func dustSyncOnce(_ ctx: SyncContext, _ wallet: DustWallet) async throws -> DustSummary {
    let (client, meter, keys, options) = (ctx.client, ctx.meter, ctx.keys, ctx.options)
    let owner = [UInt8](keys.dustPublicKey()!)
    let copy = wallet.state.manifest
    let first = copy == nil

    var m = try await meter.phase("dust · manifest") { note in
        let manifest = try await client.latestManifest()
        try checkGenesis(manifest, expected: options.expectedGenesis)
        note("height \(manifest.height), era from \(manifest.eraFirstHeight.map(String.init) ?? "undefined")")
        return manifest
    }
    guard let era = m.eraFirstHeight else { throw WalletError("the mod-dust manifest names no ledger era") }
    if let copy, copy.genesis != m.genesis { throw SyncRestart(why: .genesis, message: "the server's genesis is not the copy's") }
    if let copy, copy.eraFirstHeight != era { throw SyncRestart(why: .era, message: "a new ledger era starts at \(era)") }
    for name in ["spends", "paths", "first-coins", "first-coins-changes", "generation-paths"] where m.names[name] == nil {
        throw WalletError("the server's mod-dust serves no \(name): Dust cannot be synced from it")
    }
    wallet.state.genesis = m.genesis
    wallet.state.eraFirstHeight = era

    // A wallet with a start date, at its first sync: the date map, read whole, gives where each file starts.
    if first, let date = options.startDate, let dateMap = m.names["date-map"], wallet.map.isEmpty, wallet.spends.count == 0 {
        try await meter.phase("dust · date map") { note in
            let map = try decodeDateMap(try await client.fileWhole("date-map", etag: dateMap.etag))
            let (spends, firstCoins) = try startPointer(map, date: date, stepBackDays: options.stepBackDays)
            // The spend file is read from the start of the chunk holding the pointer's entry.
            let chunkStart = spends / spendChunkEntries * spendChunkEntries
            wallet.state.start = (chunkStart, firstCoins)
            wallet.state.scanned = firstCoins
            wallet.spends.first = chunkStart
            note("\(map.pointers.count) days; start at spends \(spends) (chunk from \(chunkStart)), first coins \(firstCoins)")
        }
    }

    // The public files, from the counts held.
    let mapBefore = wallet.mapHeld
    let spendsBefore = wallet.spendsHeld
    var changeRange: [UInt8] = []
    m = try await meter.phase("dust · files") { note in
        let done = try await withCurrentManifest(client, m) { now in
            let fc = now.names["first-coins"]!
            wallet.map += try await client.fileRange("first-coins", start: wallet.mapHeld * firstCoinMapEntryBytes,
                                                     end: fc.entries! * firstCoinMapEntryBytes, etag: fc.etag, align: firstCoinMapEntryBytes)
            // The change log: only a wallet that holds a count reads it, from that count.
            let changes = now.names["first-coins-changes"]!
            if let held = wallet.state.changesHeld, changes.entries! > held + changeRange.count / firstCoinChangeBytes {
                let from = held * firstCoinChangeBytes + changeRange.count
                changeRange += try await client.fileRange("first-coins-changes", start: from, end: changes.entries! * firstCoinChangeBytes,
                                                          etag: changes.etag, align: firstCoinChangeBytes)
            }
            try await readSpends(client, wallet, now)
            let full = try now.groupsOf("paths").fullGroups
            wallet.roots += try await client.fileRange("paths", start: wallet.roots.count, end: full * nodeBytes, etag: now.names["paths"]!.etag,
                                                       align: nodeBytes)
            try await readGenerationRoots(client, wallet, copy, now)
        }
        var checks: [String] = []
        if wallet.state.start.firstCoins == 0 { checks.append(try etagCheck("first-coins", wallet.map, done.names["first-coins"]!.etag)) }
        checks.append(try etagCheck("paths", wallet.roots, done.names["paths"]!.etag))
        checks.append(try etagCheck("generation-paths", wallet.generationRoots, done.names["generation-paths"]!.etag))
        note("first coins \(mapBefore) → \(wallet.mapHeld), spends \(spendsBefore) → \(wallet.spendsHeld), change log +\(changeRange.count / firstCoinChangeBytes), "
             + "group roots \(wallet.roots.count / nodeBytes) and \(wallet.generationRoots.count / nodeBytes); etag checked: \(checks.joined(separator: ", "))")
        return done
    }
    let manifest = m
    let parameters = try dustParameters(manifest)

    // The map's new entries against the wallet's key; the change log's entries of its own records.
    let newCandidates = try await meter.phase("dust · scan") { note in
        let from = (wallet.state.scanned - wallet.state.start.firstCoins) * firstCoinMapEntryBytes
        let matches = try firstCoinMatches(Array(wallet.map[from...]), keys: [owner], first: wallet.state.scanned)
        let known = Set(wallet.state.candidates.map(\.index) + wallet.state.chains.map(\.index))
        let added = matches.filter { !known.contains($0.index) }
        wallet.state.candidates += added.map { DustCandidate(index: $0.index, tries: 0) }
        let scanned = wallet.mapHeld - wallet.state.scanned
        wallet.state.scanned = wallet.mapHeld
        let mine = try firstCoinChangesOf(changeRange, indexes: Set(wallet.state.chains.map(\.index)))
        for change in mine {
            let i = wallet.state.chains.firstIndex { $0.index == change.index }!
            wallet.state.chains[i].record = Data(try withSpentTime([UInt8](wallet.state.chains[i].record), spentTime: change.spentTime))
        }
        if let held = wallet.state.changesHeld { wallet.state.changesHeld = held + changeRange.count / firstCoinChangeBytes }
        note("\(scanned) map entries: \(plural(added.count, "candidate")); \(plural(mine.count, "change")) to the wallet's Night records")
        return added.count
    }

    try await meter.phase("dust · masks") { note in
        let parts = try masksToRead(copy, manifest, wallet)
        try await downloadMasks(client, manifest, parts, into: &wallet.masks)
        note("\(plural(parts.count, "block")) at height \(manifest.height)")
    }

    // The candidates' first-coin records, in the sync's call to `first-coins`.
    let candidateRecords = try await meter.phase("dust · read first coins") { note in
        let read = try await readRecords(client, manifest, masks: wallet.masks, name: "first-coins", keys: wallet.state.candidates.map(\.index),
                                         recordBytes: firstCoinRecordBytes, options: ReadOptions(padding: options.padding, maxCalls: options.maxCalls))
        // Records read by PIR at this height are current: the change log counts from this manifest on.
        if wallet.state.changesHeld == nil { wallet.state.changesHeld = manifest.names["first-coins-changes"]!.entries! }
        note("\(describeCalls(calls: read.calls, requests: read.requests)), \(read.rows) of its rows the wallet's")
        return read.records
    }

    // The walk: every chain from the coin its last sync ended at; every candidate from its first coin.
    let leaves = manifest.names["paths"]!.leaves!
    struct Walked {
        /// Index in `state.chains`, or nil for a candidate.
        let chain: Int?
        /// Index in `state.candidates`, or nil for a chain.
        let candidate: Int?
        let record: [UInt8]
        let root: Reached
    }
    var walked: [Walked] = []
    try await meter.phase("dust · walk") { note in
        for (i, chain) in wallet.state.chains.enumerated() {
            let derive = LedgerDerivation(owner: owner, keys: keys, generation: try generationInfo(owner: owner, record: [UInt8](chain.record)),
                                          parameters: parameters)
            walked.append(Walked(chain: i, candidate: nil, record: [UInt8](chain.record), root: try walk(wallet.spends, from: chain.last, derive)))
        }
        for (i, candidate) in wallet.state.candidates.enumerated() {
            guard let record = candidateRecords[candidate.index] else { continue }
            let start: DustCoin
            let derive: LedgerDerivation
            do {
                start = try firstCoinOf(owner: owner, record: record)
                derive = LedgerDerivation(owner: owner, keys: keys, generation: try generationInfo(owner: owner, record: record), parameters: parameters)
            } catch {
                // Cells that are no record: read again inside the next syncs' calls.
                wallet.state.candidates[i].tries += 1
                continue
            }
            walked.append(Walked(chain: nil, candidate: i, record: record, root: try walk(wallet.spends, from: start, derive)))
        }
        let reached = walked.reduce(0) { $0 + $1.root.inOrder.count }
        note("\(plural(walked.count, "chain")) through \(wallet.spends.count) spend entries: \(plural(reached, "coin")) reached, no request")
    }

    // One padded call to `paths` settles every coin the walk reached.
    let hash = RustTreeHash()
    var moved = 0
    var newChains = 0
    try await meter.phase("dust · check chains") { note in
        let pathsEntry = manifest.names["paths"]!
        let room = try manifest.profile.requestsPerTable(tables: pathsEntry.tables!)
        // Chains that waited at the last sync are taken first.
        let waiting = walked.filter { $0.chain.map { wallet.state.chains[$0].status == .waiting } ?? false }
        let others = walked.filter { !($0.chain.map { wallet.state.chains[$0].status == .waiting } ?? false) }
        let (inCall, groups) = try coinsForCall((waiting + others).map(\.root), leaves: leaves, room: room) { position in
            let p = try manifest.pathOf("paths", position: position)
            return GroupPlace(group: p.group, table: p.place.table, row: p.place.row)
        }
        // One call a sync, whatever the chains did: what does not fit waits for the next sync.
        let read = try await readRecords(client, manifest, masks: wallet.masks, name: "paths", keys: groups, recordBytes: groupSize * nodeBytes,
                                         options: ReadOptions(padding: options.padding, maxCalls: 1))
        for coin in inCall {
            if let record = read.records[coin.coin.mtIndex / groupSize] { coin.record = record }
        }
        let roots = GroupRoots(size: leaves, closedRoots: wallet.roots, openRoot: try Bytes.fromHex(pathsEntry.openRoot!, length: 32))
        let expectedRoot = try Bytes.fromHex(pathsEntry.root!, length: 32)
        let memo = try wallet.memo()
        var failedPaths = 0
        for w in walked {
            let root = w.root
            if !passed(root) {
                if let c = w.candidate, root.record != nil { wallet.state.candidates[c].tries += 1 }
                // A chain whose own last coin was not read, or failed, stays where it was until the next sync.
                if let c = w.chain, root.record == nil { wallet.state.chains[c].status = .waiting }
                continue
            }
            let (at, status) = chainEnd(root, leaves: leaves)
            // The path of the chain's last coin, which a fee takes: it must lead to the manifest's root.
            var pathHeight: Int?
            var siblings: [Data]?
            do {
                siblings = try merklePath(hash, roots: roots, position: at.coin.mtIndex, record: at.record!,
                                          options: PathOptions(expectedRoot: expectedRoot, memo: memo, tree: wallet.tree)).siblings.map { Data($0) }
                pathHeight = manifest.height
            } catch {
                failedPaths += 1
                ctx.log("dust commitment path of position \(at.coin.mtIndex): \(errorMessage(error))")
            }
            if let c = w.chain {
                if at.depth > 0 {
                    moved += 1
                    wallet.state.chains[c].sentIn = nil
                    // The path held is the coin's before: a fee waits for this coin's own.
                    wallet.state.chains[c].commitmentPath = nil
                    wallet.state.chains[c].commitmentPathHeight = nil
                }
                wallet.state.chains[c].last = at.coin
                wallet.state.chains[c].steps += at.depth
                wallet.state.chains[c].status = status
                if let pathHeight {
                    wallet.state.chains[c].commitmentPathHeight = pathHeight
                    wallet.state.chains[c].commitmentPath = siblings
                }
            } else if let pathHeight, let c = w.candidate {
                // A candidate is the wallet's once its first coin's commitment is the tree's, on a path to the manifest's root.
                wallet.state.chains.append(DustChain(index: wallet.state.candidates[c].index, record: Data(w.record), first: root.coin, last: at.coin,
                                                     steps: at.depth, status: status, commitmentPathHeight: pathHeight, generationPathHeight: nil,
                                                     commitmentPath: siblings, generationPath: nil, sentIn: nil))
                newChains += 1
            } else if let c = w.candidate {
                wallet.state.candidates[c].tries += 1
            }
        }
        let settled = Set(wallet.state.chains.map(\.index))
        wallet.state.candidates = wallet.state.candidates.filter { !settled.contains($0.index) && $0.tries < 3 }
        wallet.state.chains.sort { $0.index < $1.index }
        note("\(describeCalls(calls: read.calls, requests: read.requests)) reading \(plural(groups.count, "group")) for \(plural(inCall.count, "coin")): "
             + "\(newChains) new chain\(newChains == 1 ? "" : "s"), \(moved) moved" + (failedPaths > 0 ? "; \(plural(failedPaths, "path")) failed their check" : ""))
    }

    // One padded call to `generation-paths`: the groups of the chains' generation records.
    try await meter.phase("dust · generation paths") { note in
        let entry = manifest.names["generation-paths"]!
        let size = manifest.names["first-coins"]!.entries!
        let room = try manifest.profile.requestsPerTable(tables: entry.tables!)
        var taken: [Int: Set<Int>] = [:]
        var groups: [Int] = []
        for chain in wallet.state.chains {
            if chain.index >= size { continue }
            let place = try manifest.pathOf("generation-paths", position: chain.index)
            var rows = taken[place.place.table] ?? []
            if !rows.contains(place.place.row) && rows.count >= room { continue }
            rows.insert(place.place.row)
            taken[place.place.table] = rows
            if !groups.contains(place.group) { groups.append(place.group) }
        }
        let read = try await readRecords(client, manifest, masks: wallet.masks, name: "generation-paths", keys: groups, recordBytes: groupSize * nodeBytes,
                                         options: ReadOptions(padding: options.padding, maxCalls: 1))
        let roots = GroupRoots(size: size, closedRoots: wallet.generationRoots, openRoot: try Bytes.fromHex(entry.openRoot!, length: 32))
        let expectedRoot = try Bytes.fromHex(entry.root!, length: 32)
        var checked = 0
        var failed = 0
        for i in wallet.state.chains.indices {
            let chain = wallet.state.chains[i]
            guard let record = read.records[chain.index / groupSize] else { continue }
            do {
                let leaf = try RustDust.generationValue(try generationInfo(owner: owner, record: [UInt8](chain.record)))
                let slot = chain.index % groupSize
                if Array(record[(slot * nodeBytes)..<((slot + 1) * nodeBytes)]) != leaf {
                    throw WalletError("the group's slot does not hold the leaf of the wallet's Night record")
                }
                let path = try merklePath(hash, roots: roots, position: chain.index, record: record,
                                          options: PathOptions(expectedRoot: expectedRoot, tree: wallet.generationTree))
                wallet.state.chains[i].generationPath = path.siblings.map { Data($0) }
                wallet.state.chains[i].generationPathHeight = manifest.height
                checked += 1
            } catch {
                failed += 1
                ctx.log("dust generation path of index \(chain.index): \(errorMessage(error))")
            }
        }
        note("\(describeCalls(calls: read.calls, requests: read.requests)) reading \(plural(groups.count, "group")): \(plural(checked, "path")) lead to the root of height "
             + "\(manifest.height)" + (failed > 0 ? "; \(failed) failed their check" : ""))
    }

    wallet.state.manifest = manifest
    try await meter.phase("dust · save") { _ in try wallet.save() }
    return DustSummary(height: manifest.height, blockTime: manifest.blockTime, eraFirstHeight: era, firstCoins: manifest.names["first-coins"]!.entries!,
                       spends: manifest.names["spends"]!.entries!, leaves: leaves, newCandidates: newCandidates, newChains: newChains, moved: moved,
                       pending: wallet.state.candidates.count, first: first)
}

private func etagCheck(_ name: String, _ bytes: [UInt8], _ etag: String) throws -> String {
    let digest = Bytes.sha256Hex(bytes)
    if digest != etag { throw WalletError("file/\(name) as read does not hash to the manifest's etag (\(digest) against \(etag))") }
    return name
}

/// Brings the spend entries held to the manifest's count: the index's entry of the chunk holding the next entry, then
/// `file/spends` from that chunk's start to the end, the entries already held skipped.
private func readSpends(_ client: ModuleClient, _ wallet: DustWallet, _ m: Manifest) async throws {
    let entries = m.names["spends"]!.entries!
    let held = wallet.spendsHeld
    if entries <= held { return }
    let chunk = held / spendChunkEntries
    let chunks = (entries + spendChunkEntries - 1) / spendChunkEntries
    // The index has no etag: its first ⌈entries / 4,096⌉ entries are the manifest's, and a chunk's start never changes.
    // Only the entry of the chunk read from is needed: a little-endian u64.
    let index = try await client.fileRange("spends-chunks", start: chunk * spendIndexEntryBytes, end: chunks * spendIndexEntryBytes, etag: nil,
                                           align: spendIndexEntryBytes)
    let start = Bytes.readLittleEndian(index, at: 0, count: 8)
    if start > UInt64(maxSafeInteger) || (chunk == 0) != (start == 0) { throw WalletError("file/spends-chunks gives chunk \(chunk) the start \(start)") }
    // The file's length is not in the manifest: each range is asked to the end, and a `416` ends the read.
    let bytes = try await client.fileFrom("spends", start: Int(start), etag: m.names["spends"]!.etag)
    for c in try decodeSpendChunks(bytes, chunk: chunk) {
        let skip = Swift.max(0, held - c.first)
        if skip >= c.count { continue }
        var words: [UInt32] = []
        words.reserveCapacity(c.count - skip)
        for i in skip..<c.count {
            let at = i * spendPrefixBytes
            words.append(UInt32(c.prefixes[at]) | UInt32(c.prefixes[at + 1]) << 8 | UInt32(c.prefixes[at + 2]) << 16 | UInt32(c.prefixes[at + 3]) << 24)
        }
        wallet.spends.append(prefixes: words, declaredTimes: Array(c.declaredTimes[skip...]), positions: Array(c.positions[skip...]),
                             fees: Array(c.fees[skip...]))
    }
    if wallet.spendsHeld != entries { throw WalletError("file/spends gave \(wallet.spendsHeld) entries where the manifest names \(entries)") }
}

/// The generation tree's full groups' roots at the manifest's height. Its entries change in place, so a wallet with no
/// copy reads the file whole; a returning one reads the new entries and those of every changed unit, as `changesSince`
/// lists them.
private func readGenerationRoots(_ client: ModuleClient, _ wallet: DustWallet, _ copy: Manifest?, _ m: Manifest) async throws {
    let entry = m.names["generation-paths"]!
    let full = try m.groupsOf("generation-paths").fullGroups
    // Every range is read under one etag: a `412` in the middle starts the whole read again with the next manifest's.
    var roots = [UInt8](repeating: 0, count: full * nodeBytes)
    let changes = copy == nil || wallet.masks.isEmpty ? nil : try changesSince(copy: copy!, now: m)
    let listed = changes?.restart == nil ? changes?.names.first { $0.name == "generation-paths" } : nil
    if copy == nil || changes == nil || changes?.restart != nil || listed?.why == .new || listed?.why == .rebuilt {
        let bytes = try await client.fileRange("generation-paths", start: 0, end: roots.count, etag: entry.etag, align: nodeBytes)
        roots.replaceSubrange(0..<bytes.count, with: bytes)
    } else {
        let keep = Swift.min(wallet.generationRoots.count, roots.count)
        roots.replaceSubrange(0..<keep, with: wallet.generationRoots[0..<keep])
        if let file = listed?.file {
            guard case let .entries(_, bytes, _) = file else { throw WalletError("a read of kind \(file) of generation-paths") }
            for range in bytes {
                let read = try await client.fileRange("generation-paths", start: range.lowerBound, end: range.upperBound, etag: entry.etag, align: nodeBytes)
                roots.replaceSubrange(range.lowerBound..<(range.lowerBound + read.count), with: read)
            }
        }
    }
    wallet.generationRoots = roots
}

/// The masks a sync downloads: every block served at a first sync; after it, the blocks `changesSince` lists.
private func masksToRead(_ copy: Manifest?, _ now: Manifest, _ wallet: DustWallet) throws -> [MaskPart] {
    guard let copy, !wallet.masks.isEmpty else { return try now.masksToDownload() }
    let changes = try changesSince(copy: copy, now: now)
    if let restart = changes.restart {
        throw SyncRestart(why: restart == .genesis ? .genesis : .era, message: "a new \(restart.rawValue)")
    }
    for name in changes.dropped {
        for key in wallet.masks.keys where key.hasPrefix("\(name)/") { wallet.masks[key] = nil }
    }
    return changes.names.flatMap(\.masks)
}
