// The Dust half's part of an update against `mod-dust` at one target height T, as the client documents give it (UmbraDB
// `07fe2633`, `docs/private-sync/common/public-files.md`, "Every file at one height"). Ported from the web wallet's
// `src/sync/dust.ts`:
//
// 1. the public files, each's missing bytes as of T (`GET /dust/<T>/file/<name>`), at the same time: the first-coins
//    map, its change log (a returning wallet), the spend file from the chunk holding its next entry with the index
//    `spends-chunks`, the commitment tree's group roots; each copy held from byte 0 checked against T's `ETag` of the
//    answer that reached its end (`FileCheck.swift`); at a first sync with a start date, the date map first;
// 2. the map scanned with the wallet's Dust public key (every match a candidate, found at T), and the change log's
//    entries of the wallet's own Night records applied;
// 3. for a private read (a sync, or what was found due after the wallet's delay), or a wallet that knows no chain yet:
//    the manifest of T, its genesis and ledger era checked (a new era drops everything held), each file's count its
//    count and each file held from byte 0 checked against its etag;
// 4. for a private read: `generation-paths` as of T, with its etag in If-Match; the masks that changed at T; one padded
//    call to `first-coins` for the candidates' records; the walk, with no call: from each chain's coin through the spend
//    entries, every entry whose 4 bytes are the coin's nullifier's opening a branch, every coin reached kept; one padded
//    call to `paths` for the groups of every coin kept (a coin passes when its slot holds the commitment the wallet
//    computed; each chain ends at the last coin that passed, whose path is checked against T's root); one padded call
//    to `generation-paths` for the groups of the chains' generation records, each slot checked against the leaf the
//    wallet hashes from its own record and key, each path against T's root.
//
// In the sync a spend runs for the Dust that pays its fee (`UpdateHow.allPaths`, Decision 8 of spec 00105), each of the
// three is as many padded calls as what it reads takes.
//
// The three calls are sent at every private read, whatever the wallet found, so their number and time say nothing of
// it. A module whose files a topic message brought to T skips 1 and 2, and reads as of T, for a private read, the group
// roots and the spend file's bytes, which a message does not carry (its spend entries are held in memory only). No
// update reads the latest manifest.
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

/// A change-log entry of one of the wallet's Night records: the record takes the Night's spent time, and the chain's
/// generation path is dropped. The path was read for the record before; its leaf is another now, so the path no longer
/// leads to the generation tree's root, and the chain counts as not synced until a sync reads its path again (Decision
/// 8 of spec 00105). Both the sync's scan and the topic's messages apply the change log through this.
func changeRecord(_ chain: inout DustChain, spentTime: UInt64?) throws {
    changeRecord(&chain, to: Data(try withSpentTime([UInt8](chain.record), spentTime: spentTime)))
}

/// `changeRecord` with the changed record already made (`withSpentTime`).
func changeRecord(_ chain: inout DustChain, to record: Data) {
    chain.record = record
    chain.generationPath = nil
    chain.generationPathHeight = nil
}

/// Why a chain the wallet would pay a fee with is not synced at the height of its last Dust sync, or nil when it is:
/// its last coin checked (no later coin waiting for its path), the last coin's commitment path and the Night record's
/// generation path both read at that height. A spend syncs such a chain before its draft (Decision 8 of spec 00105).
public func chainNotSynced(_ chain: DustChain, height: Int) -> String? {
    if chain.status == .waiting { return "a later coin of the chain waits for its path" }
    if chain.status == .notCheckable { return "a later coin of the chain lies past the tree the sync read" }
    if chain.commitmentPath == nil || chain.commitmentPathHeight != height { return "its last coin has no path at the sync's height" }
    if chain.generationPath == nil || chain.generationPathHeight != height { return "its Night record has no generation path at the sync's height" }
    return nil
}

/// The calls a group table (`paths`, `generation-paths`) takes at a sync: one, or in a spend's sync as many as its groups
/// take.
private func callsOf(_ how: UpdateHow) -> Int { how.allPaths ? Int.max : 1 }

/// A map index that matched the wallet's key and is not settled yet.
public struct DustCandidate: Codable, Hashable, Sendable {
    public let index: Int
    /// Syncs whose read did not settle it.
    public var tries: Int
    /// The height it was found at, as `ShieldedCandidate.foundHeight`.
    public var foundHeight: Int? = nil
}

/// What the Dust half holds besides its files.
public struct DustState: Sendable {
    public var genesis = ""
    public var eraFirstHeight = -1
    /// The manifest of the last private read, whose masks the wallet holds: the wallet's copy.
    public var manifest: Manifest?
    /// The height every file is at: the target height of the last update, or of the last topic message applied.
    public var filesHeight: Int?
    /// The height the files were last read as of, every one of them, the group roots and the spend file's bytes included
    /// (a topic message does not carry them). In memory only.
    public var readAt: Int?
    /// The date map a first sync read before it knew its chain, kept to be checked against its answer's `ETag` once the
    /// manifest of T gave the genesis and era. In memory only.
    public var uncheckedDateMap: FileTail?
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
    /// The layout of what the Dust half stores: 2 keeps `file/spends` as its bytes. A store without it (an earlier
    /// build's, which kept the spend entries decoded) is dropped when the wallet is opened, and the Dust half read again.
    static let currentFormat = 2
    var format: Int?
    var genesis: String
    var eraFirstHeight: Int
    /// The manifest copy's canonical text.
    var manifest: String?
    var start: [Int]
    var scanned: Int
    var changesHeld: Int?
    var candidates: [DustCandidate]
    var chains: [DustChain]
    /// The byte of `file/spends` its stored bytes begin at: the start of the chunk holding entry `start[0]`.
    var spendsFileStart: Int?
    /// The height the files are at.
    var filesHeight: Int?
}

/// The spend file's entries held, one column a value, from entry `first`: decoded from the file's bytes the wallet
/// keeps (`DustWallet.spendsFile`), at each start and after each read of the file, then the entries the topic's
/// messages bring, in memory only. Never stored.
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

    /// The entries of decoded chunks appended at the end, the first chunk's first entry being the next one.
    mutating func append(chunks: [SpendChunk]) throws {
        for chunk in chunks {
            if chunk.first != first + count { throw WalletError("a spend chunk begins at entry \(chunk.first), not \(first + count)") }
            var words: [UInt32] = []
            words.reserveCapacity(chunk.count)
            for i in 0..<chunk.count {
                let at = i * spendPrefixBytes
                words.append(UInt32(chunk.prefixes[at]) | UInt32(chunk.prefixes[at + 1]) << 8 | UInt32(chunk.prefixes[at + 2]) << 16
                    | UInt32(chunk.prefixes[at + 3]) << 24)
            }
            append(prefixes: words, declaredTimes: chunk.declaredTimes, positions: chunk.positions, fees: chunk.fees)
        }
    }

    /// Keeps the first `n` entries.
    mutating func keep(_ n: Int) {
        if n >= count { return }
        prefixes.removeSubrange(n...)
        declaredTimes.removeSubrange(n...)
        positions.removeSubrange(n...)
        fees.removeSubrange(n...)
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
        let end = prefixes.count
        if from >= end { return nil }
        return prefixes.withUnsafeBufferPointer { p in
            var i = Swift.max(0, from)
            while i < end {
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

extension DustSummary {
    /// The same summary with the candidates found over a whole sync or update, its passes added, and the chains an
    /// `earlier` private read of the run added and moved (spec 00105, B3).
    func over(candidates: Int, earlier: DustSummary? = nil) -> DustSummary {
        DustSummary(height: height, blockTime: blockTime, eraFirstHeight: eraFirstHeight, firstCoins: firstCoins, spends: spends, leaves: leaves,
                    newCandidates: candidates, newChains: newChains + (earlier?.newChains ?? 0), moved: moved + (earlier?.moved ?? 0),
                    pending: pending, first: earlier?.first ?? first)
    }
}

/// The wallet's Dust half: what it holds, kept in storage between sessions.
public final class DustWallet {
    public var state = DustState()
    /// `file/first-coins` from entry `start.firstCoins`.
    public var map: [UInt8] = []
    /// `file/spends` as read from the server, from the start of the chunk holding entry `start.spends`: what is stored.
    public internal(set) var spendsFile: [UInt8] = []
    /// The byte of `file/spends` that `spendsFile` begins at (0 for a wallet that reads the file from its first entry).
    public internal(set) var spendsFileStart = 0
    /// The entries `spendsFile` holds.
    public internal(set) var spendsFileEntries = 0
    /// Changed at each change of `spendsFile`, so a save writes it only then.
    private var spendsFileVersion = 0
    /// The entries held, decoded from `spendsFile` at each start and after each read of the file, then the entries the
    /// topic's messages brought (in memory only).
    public var spends = SpendColumns()
    /// `file/paths`: the Dust commitment tree's full groups' roots.
    public var roots: [UInt8] = []
    /// `file/generation-paths`: the generation tree's full groups' roots, as at the copy's height.
    public var generationRoots: [UInt8] = []
    public var masks: MaskStore = [:]
    /// The running content hashes of the files held from byte 0: the first-coins map (when not held from a date's
    /// pointer), the group roots of the commitment tree, and the spend file's full chunks (its bytes up to the chunk a
    /// read begins at, which never change after).
    var mapHash = RunningHash()
    var rootsHash = RunningHash()
    var spendsHash = RunningHash()
    /// The height since which a chain waits for a sync's check (it moved in spend entries the last sync did not walk, or
    /// its last check left a coin unread): something to read privately, as a candidate. In memory only; a sync that
    /// passed clears it, and the next update finds a chain still to check again.
    public internal(set) var toCheckSince: Int?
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
    /// Full groups' roots held of the commitment tree.
    public var rootsHeld: Int { roots.count / nodeBytes }
    /// Entries held in memory: of the file read, and of the topic's messages since.
    public var spendsHeld: Int { spends.first + spends.count }
    /// Entries of the file's bytes held: where the next read of the file goes on from.
    public var spendsFileHeld: Int { state.start.spends + spendsFileEntries }

    /// The height every file is at (`DustState.filesHeight`).
    public var filesHeight: Int? { state.filesHeight }

    /// Puts the bytes of `file/spends` read from the start of chunk `k` (`from`, a byte of the file) in place of what the
    /// copy holds from there, and the entries they hold in place of those in memory from chunk `k`'s first entry. The
    /// chunks are decoded first: bytes that are not whole chunks from `k` change nothing.
    func replaceSpends(fromChunk k: Int, at from: Int, bytes: [UInt8]) throws {
        let chunks = try decodeSpendChunks(bytes, chunk: k)
        let firstEntry = k * spendChunkEntries
        let local = from - spendsFileStart
        guard firstEntry >= state.start.spends, local >= 0, local <= spendsFile.count else {
            throw WalletError("file/spends from chunk \(k) at byte \(from) is not within the wallet's copy")
        }
        let entries = firstEntry - state.start.spends + chunks.reduce(0) { $0 + $1.count }
        if entries < spendsFileEntries {
            throw WalletError("file/spends holds \(state.start.spends + entries) entries, fewer than the \(spendsFileHeld) of the wallet's copy")
        }
        var columns = spends
        columns.keep(firstEntry - columns.first)
        try columns.append(chunks: chunks)
        spendsFile.removeSubrange(local...)
        spendsFile += bytes
        spendsFileEntries = entries
        spendsFileVersion += 1
        spends = columns
    }

    public var tree: TreeId { TreeId.dustCommitments(genesis: state.genesis, eraFirstHeight: state.eraFirstHeight) }

    /// The `etag` context of one of `mod-dust`'s files: the wallet's genesis and ledger era.
    func context(_ name: String) -> FileEtagContext {
        FileEtagContext(genesis: state.genesis, era: state.eraFirstHeight, module: SyncModule.dust.rawValue, name: name)
    }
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
        let spendsFile: [UInt8]
        let spendsFileStart: Int, spendsFileEntries: Int, spendsFileVersion: Int
        let spends: SpendColumns
        let masks: MaskStore
        let hashes: [RunningHash]
        let memo: UpperMemo?
        let written: [String: String]
        /// Kept with the rest: a pass that fails goes back to the height a chain waits from (spec 00105, B6).
        let toCheckSince: Int?
    }

    func snapshot() -> Snapshot {
        Snapshot(state: state, map: map, roots: roots, generationRoots: generationRoots, spendsFile: spendsFile, spendsFileStart: spendsFileStart,
                 spendsFileEntries: spendsFileEntries, spendsFileVersion: spendsFileVersion, spends: spends, masks: masks,
                 hashes: [mapHash, rootsHash, spendsHash], memo: memoHeld, written: written, toCheckSince: toCheckSince)
    }

    func restore(_ s: Snapshot) {
        state = s.state
        map = s.map
        roots = s.roots
        generationRoots = s.generationRoots
        spendsFile = s.spendsFile
        spendsFileStart = s.spendsFileStart
        spendsFileEntries = s.spendsFileEntries
        spendsFileVersion = s.spendsFileVersion
        spends = s.spends
        masks = s.masks
        (mapHash, rootsHash, spendsHash) = (s.hashes[0], s.hashes[1], s.hashes[2])
        memoHeld = s.memo
        written = s.written
        toCheckSince = s.toCheckSince
    }

    /// Reads what an earlier session stored, and decodes the spend file's chunks into memory. A store of an earlier
    /// layout is dropped: the next sync reads the Dust half again.
    func load() throws {
        guard let stored = stateFile.record.dust else { return }
        if stored.format != DustStored.currentFormat {
            try forget()
            return
        }
        state.genesis = stored.genesis
        state.eraFirstHeight = stored.eraFirstHeight
        state.manifest = try stored.manifest.map { try parseManifest(.dust, $0) }
        state.filesHeight = stored.filesHeight
        state.start = (stored.start[0], stored.start[1])
        state.scanned = stored.scanned
        state.changesHeld = stored.changesHeld
        state.candidates = stored.candidates
        state.chains = stored.chains
        map = [UInt8](try storage.read("\(prefix)/map") ?? Data())
        spendsFile = [UInt8](try storage.read("\(prefix)/spends-file") ?? Data())
        spendsFileStart = stored.spendsFileStart ?? 0
        spends = try spendColumns(file: spendsFile, first: state.start.spends)
        spendsFileEntries = spends.count
        roots = [UInt8](try storage.read("\(prefix)/roots") ?? Data())
        generationRoots = [UInt8](try storage.read("\(prefix)/generation-roots") ?? Data())
        written = ["map": signature(map), "spends-file": spendsSignature, "roots": signature(roots), "generation-roots": Bytes.sha256Hex(generationRoots)]
        masks = [:]
        for key in try storage.keys(prefix: "\(prefix)/masks/") {
            let name = String(key.dropFirst("\(prefix)/masks/".count))
            if let bytes = try storage.read(key) { masks[name] = [UInt8](bytes) }
        }
    }

    private func signature(_ bytes: [UInt8]) -> String { String(bytes.count) }
    private var spendsSignature: String { "\(spendsFileVersion)" }

    /// Writes the files that changed, every block of masks, then the state. The appended files are compared by length;
    /// the generation roots, which change in place, by their digest.
    func save() throws {
        try writeFiles(generationRoots: true)
        let held = Set(masks.keys.map { "\(prefix)/masks/\($0)" })
        for key in try storage.keys(prefix: "\(prefix)/masks/") where !held.contains(key) { try storage.delete(key) }
        for (name, bytes) in masks { try storage.write("\(prefix)/masks/\(name)", Data(bytes)) }
        try writeState()
    }

    /// Between private reads: writes the files the topic's messages or the tail reads grew (the spend file changes only by
    /// a read of it: the entries a message brings stay in memory), then the state (the height the files are at, the
    /// entries scanned, the candidates, the change log's count and the Night records it changed go with them). Nothing
    /// before the wallet knows its chain.
    func saveFiles() throws {
        guard !state.genesis.isEmpty else { return }
        try writeFiles(generationRoots: false)
        try writeState()
    }

    /// A file read whole again in place of the copy: the next save writes it, though its length may be the copy's (spec
    /// 00105, B7).
    func replaced(_ name: String) {
        written[name] = nil
    }

    private func writeFiles(generationRoots withGenerationRoots: Bool) throws {
        var files: [(String, String, () -> [UInt8])] = [
            ("map", signature(map), { self.map }),
            ("spends-file", spendsSignature, { self.spendsFile }),
            ("roots", signature(roots), { self.roots }),
        ]
        if withGenerationRoots { files.append(("generation-roots", Bytes.sha256Hex(generationRoots), { self.generationRoots })) }
        for (name, sign, bytes) in files where written[name] != sign {
            try storage.write("\(prefix)/\(name)", Data(bytes()))
            written[name] = sign
        }
    }

    private func writeState() throws {
        let stored = DustStored(format: DustStored.currentFormat, genesis: state.genesis, eraFirstHeight: state.eraFirstHeight,
                                manifest: try state.manifest.map { try writeManifest($0) }, start: [state.start.spends, state.start.firstCoins],
                                scanned: state.scanned, changesHeld: state.changesHeld, candidates: state.candidates, chains: state.chains,
                                spendsFileStart: spendsFileStart, filesHeight: state.filesHeight)
        try stateFile.update { $0.dust = stored }
    }

    /// Whether a chain waits for a sync's check: its last check left a coin unread (`waiting`, `not-checkable`), or the
    /// nullifier of its last coin is the 4 bytes of a spend entry the last sync's walk did not take (it moved, or a chance
    /// match: either way a sync's walk and call settle it). No request.
    func chainsToCheck(keys: WalletKeys) throws -> Bool {
        if state.chains.contains(where: { $0.status != .checked }) { return true }
        guard let m = state.manifest, let walked = m.names["spends"]?.entries, let owner = keys.dustPublicKey().map({ [UInt8]($0) }),
              !state.chains.isEmpty else { return false }
        let parameters = try dustParameters(m)
        let from = walked - spends.first
        for chain in state.chains {
            let derive = LedgerDerivation(owner: owner, keys: keys, generation: try generationInfo(owner: owner, record: [UInt8](chain.record)),
                                          parameters: parameters)
            let word = try derive.nullifierWord(chain.last)
            if spends.index(of: word, from: Swift.max(from, spends.firstAbove(chain.last.mtIndex))) != nil { return true }
        }
        return false
    }

    /// Drops everything held in memory: a new chain, or a new ledger era. The next save writes over what is stored.
    func reset() {
        toCheckSince = nil
        state = DustState()
        map = []
        spendsFile = []
        spendsFileStart = 0
        spendsFileEntries = 0
        spendsFileVersion += 1
        spends = SpendColumns()
        roots = []
        generationRoots = []
        masks = [:]
        (mapHash, rootsHash, spendsHash) = (RunningHash(), RunningHash(), RunningHash())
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

/// The entries of `file/spends`'s bytes as a wallet keeps them, from the start of the chunk holding entry `first` (a
/// multiple of 4,096), decoded into columns.
public func spendColumns(file: [UInt8], first: Int) throws -> SpendColumns {
    var columns = SpendColumns(first: first)
    if file.isEmpty { return columns }
    try columns.append(chunks: try decodeSpendChunks(file, chunk: first / spendChunkEntries))
    return columns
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
/// are the coin's nullifier's opens a branch. No request is made. `searched` is told of each search: the coin, its word,
/// and the first entry looked at.
func walk(_ spends: SpendColumns, from start: DustCoin, _ derive: DustDerivation, searched: ((DustCoin, UInt32, Int) -> Void)? = nil) throws -> Reached {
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

/// A chain's step to where its check ends (`at`, `status`, from `chainEnd`), given the path of `at`'s commitment at
/// `height`, nil when it failed its check. The chain moves on only when that path leads to the root; else it stays where
/// it was and waits for the next sync (spec 00105, B2). Whether it moved.
func stepChain(_ chain: inout DustChain, to at: Reached, status: DustChainStatus, path: [Data]?, height: Int) -> Bool {
    if at.depth > 0 && path == nil {
        chain.status = .waiting
        return false
    }
    if at.depth > 0 {
        chain.sentIn = nil
        // The path held is the coin's before: a fee waits for this coin's own.
        chain.commitmentPath = nil
        chain.commitmentPathHeight = nil
    }
    chain.last = at.coin
    chain.steps += at.depth
    chain.status = status
    if let path {
        chain.commitmentPathHeight = height
        chain.commitmentPath = path
    }
    return at.depth > 0
}

// MARK: - The sync

/// The Dust half's part of an update at the target height T (`UpdateHow`), again from nothing after a new chain or
/// ledger era.
public func updateDust(_ ctx: SyncContext, _ wallet: DustWallet, _ how: UpdateHow) async throws -> ModuleUpdate<DustSummary> {
    guard ctx.keys.hasDust(), ctx.keys.dustPublicKey() != nil else {
        throw WalletError("this wallet has no Dust key (it was opened from a Zswap seed)")
    }
    return try await withRestarts(target: how.target, reset: { _ in wallet.reset() }, once: { try await dustOnce(ctx, wallet, how) }, log: ctx.log)
}

private func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

private func dustOnce(_ ctx: SyncContext, _ wallet: DustWallet, _ how: UpdateHow) async throws -> ModuleUpdate<DustSummary> {
    let (client, meter, keys, options) = (ctx.client, ctx.meter, ctx.keys, ctx.options)
    let owner = [UInt8](keys.dustPublicKey()!)
    let target = how.target
    let copy = wallet.state.manifest
    let first = copy == nil
    let before = (wallet.mapHeld, wallet.spendsHeld, wallet.state.changesHeld ?? 0)
    var newCandidates = 0
    let scannedBefore = wallet.state.scanned

    // (1) Every file's missing bytes as of T, at the same time (`spends` after its entry of `spends-chunks`), and (2) the
    // scan of the map's new entries and the change log's entries of the wallet's own Night records, on the device. A
    // module whose files are at T already (a topic message in step brought them) skips both.
    let readsFiles = how.tails || wallet.state.filesHeight != target
    if readsFiles {
        // A wallet with a start date, at its first sync: the date map, read whole as of T, gives where each file starts;
        // it is checked once the manifest of T gave the genesis and era. A server with no date map: from entry 0.
        if first, wallet.state.genesis.isEmpty, let date = options.startDate, wallet.map.isEmpty, wallet.spends.count == 0 {
            wallet.state.uncheckedDateMap = try await meter.phase("dust · date map") { note in
                let read: FileTail
                do {
                    read = try await client.fileTail("date-map", from: 0, height: target)
                } catch where isNotFound(error) {
                    note("not served: the files are read from their first entry")
                    return nil
                }
                let map = try decodeDateMap(read.bytes)
                let (spends, firstCoins) = try startPointer(map, date: date, stepBackDays: options.stepBackDays)
                // The spend file is read from the start of the chunk holding the pointer's entry.
                let chunkStart = spends / spendChunkEntries * spendChunkEntries
                wallet.state.start = (chunkStart, firstCoins)
                wallet.state.scanned = firstCoins
                wallet.spends.first = chunkStart
                note("as of height \(target): \(map.pointers.count) days; start at spends \(spends) (chunk from \(chunkStart)), first coins \(firstCoins); "
                     + "checked against the manifest of \(target)")
                return read
            }
        }
        let changes = try await dustFiles(ctx, wallet, target: target)
        wallet.state.readAt = target
        newCandidates = try await scanMap(ctx, wallet, owner: owner, foundAt: target)
        try applyChanges(ctx, wallet, changes)
    }
    wallet.state.filesHeight = target
    let gained = wallet.mapHeld - before.0 + Swift.max(0, wallet.spendsHeld - before.1) + (wallet.state.changesHeld ?? 0) - before.2
    let scanned = wallet.state.scanned - scannedBefore

    // No private read: no manifest, no masks, no call. A wallet with no genesis yet reads the manifest of T all the
    // same, unless a private read follows: its files' etags need the genesis and era.
    if !how.privateRead && (!wallet.state.genesis.isEmpty || !how.readsChain) {
        try wallet.saveFiles()
        return ModuleUpdate(summary: nil, gained: gained, scanned: scanned, found: newCandidates)
    }

    // A private read that fails goes back to the files at T, for the update to go on from there.
    let atT = wallet.snapshot()
    do {
        return try await dustPrivate(ctx, wallet, how, copy: copy, gained: gained, scanned: scanned, newCandidates: newCandidates)
    } catch {
        wallet.restore(atT)
        throw error
    }
}

/// (3) The manifest of T, its genesis and ledger era checked (a new era drops everything held), each file's count its
/// count and each file held from byte 0 checked against its etag; (4) for a private read: `generation-paths` as of T,
/// the masks that changed, one padded call to `first-coins`, the walk (no request), one padded call to `paths` and one
/// to `generation-paths`, all at T. A module whose files a topic message brought to T reads first, as of T, the group
/// roots and the spend file's bytes, which a message does not carry (its spend entries are held in memory only).
private func dustPrivate(_ ctx: SyncContext, _ wallet: DustWallet, _ how: UpdateHow, copy: Manifest?, gained: Int, scanned: Int,
                         newCandidates: Int) async throws -> ModuleUpdate<DustSummary> {
    let (client, meter, keys, options) = (ctx.client, ctx.meter, ctx.keys, ctx.options)
    let owner = [UInt8](keys.dustPublicKey()!)
    let target = how.target
    let first = copy == nil
    let identity: () async throws -> Void = { try await dustIdentity(client, wallet, height: target) }
    if wallet.state.readAt != target {
        try await meter.phase("dust · files") { note in
            let before = (wallet.spendsFileHeld, wallet.rootsHeld)
            async let rootsRead = readTail(client, "paths", held: wallet.roots, align: nodeBytes, context: wallet.context("paths"), hash: wallet.rootsHash,
                                           height: target, identity: identity)
            async let spendsRead = readSpends(client, wallet, height: target, identity: identity)
            let (roots, spends) = try await (rootsRead, spendsRead)
            apply(roots, to: &wallet.roots, &wallet.rootsHash)
            if roots.kind == .replace { wallet.replaced("roots") }
            if let spends { try wallet.apply(spends) }
            wallet.state.readAt = target
            let spendsCheck = spends.map { (checked: $0.checked, word: $0.word) } ?? (checked: false, word: "spends: nothing new")
            note("as of height \(target), what a topic message does not carry: spends \(before.0) → \(wallet.spendsFileHeld) (the file's bytes), "
                 + "group roots \(before.1) → \(wallet.rootsHeld); \(checkWords([roots], more: [spendsCheck]))")
        }
    }
    let manifest = try await meter.phase("dust · manifest") { note in
        let m = try await client.manifestAt(target, genesis: wallet.state.genesis.isEmpty ? nil : wallet.state.genesis)
        try checkGenesis(m, expected: options.expectedGenesis)
        guard let era = m.eraFirstHeight else { throw WalletError("the mod-dust manifest names no ledger era") }
        if !wallet.state.genesis.isEmpty {
            if m.genesis != wallet.state.genesis { throw SyncRestart(why: .genesis, message: "the server's genesis is not the copy's") }
            if era != wallet.state.eraFirstHeight { throw SyncRestart(why: .era, message: "a new ledger era starts at \(era)") }
        }
        try servesDust(m)
        if m.height != target { throw WalletError("the manifest of height \(target) is of height \(m.height)") }
        wallet.state.genesis = m.genesis
        wallet.state.eraFirstHeight = era
        note("height \(m.height), era from \(era); the files against its etags: \(try checkDustFiles(wallet, m))")
        return m
    }
    guard how.privateRead else {
        try wallet.saveFiles()
        return ModuleUpdate(summary: nil, gained: gained, scanned: scanned, found: newCandidates)
    }

    // The generation tree's roots as of T, read with the manifest's etag in If-Match: they change in place, and once T's
    // are gone the server refuses them (`410 file-changed`): the update takes a newer T.
    try await meter.phase("dust · generation roots") { note in
        try await readGenerationRoots(client, wallet, copy, manifest, target: target)
        var generation = RunningHash()
        let checked = try checkAgainstManifest("generation-paths", wallet.generationRoots, wallet.context("generation-paths"), &generation, manifest)
        note("as of height \(target): \(wallet.generationRoots.count / nodeBytes) roots; etag checked: \(checked)")
    }
    let parameters = try dustParameters(manifest)

    try await meter.phase("dust · masks") { note in
        let parts = try masksToRead(copy, manifest, wallet)
        try await downloadMasks(client, manifest, parts, into: &wallet.masks)
        note("\(plural(parts.count, "block")) at height \(manifest.height)")
    }

    // The candidates' first-coin records, in the call to `first-coins` at T (in a spend's sync, as many calls as they
    // take: a candidate is a chain that may pay).
    let candidateRecords = try await meter.phase("dust · read first coins") { note in
        let read = try await readRecords(client, manifest, masks: wallet.masks, name: "first-coins", keys: wallet.state.candidates.map(\.index),
                                         recordBytes: firstCoinRecordBytes,
                                         options: ReadOptions(padding: options.padding, maxCalls: how.allPaths ? Int.max : options.maxCalls))
        // Records read by PIR at this height are current: the change log counts from this manifest on.
        if wallet.state.changesHeld == nil { wallet.state.changesHeld = manifest.names["first-coins-changes"]!.entries! }
        note("\(describeCalls(calls: read.calls, requests: read.requests)), \(read.rows) of its rows the wallet's")
        return read.records
    }

    // The walk: every chain from the coin its last sync ended at; every candidate from its first coin; through every
    // spend entry held, all of T's.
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
        // In a spend's sync (`allPaths`), every coin reached, in as many calls as their groups take.
        let room = how.allPaths ? Int.max : try manifest.profile.requestsPerTable(tables: pathsEntry.tables!)
        // Chains that waited at the last sync are taken first.
        let waiting = walked.filter { $0.chain.map { wallet.state.chains[$0].status == .waiting } ?? false }
        let others = walked.filter { !($0.chain.map { wallet.state.chains[$0].status == .waiting } ?? false) }
        let (inCall, groups) = try coinsForCall((waiting + others).map(\.root), leaves: leaves, room: room) { position in
            let p = try manifest.pathOf("paths", position: position)
            return GroupPlace(group: p.group, table: p.place.table, row: p.place.row)
        }
        // One call a sync, whatever the chains did: what does not fit waits for the next sync (but in a spend's sync).
        let read = try await readRecords(client, manifest, masks: wallet.masks, name: "paths", keys: groups, recordBytes: groupSize * nodeBytes,
                                         options: ReadOptions(padding: options.padding, maxCalls: callsOf(how)))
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
                if stepChain(&wallet.state.chains[c], to: at, status: status, path: siblings, height: manifest.height) { moved += 1 }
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

    // One padded call to `generation-paths`: the groups of the chains' generation records (in a spend's sync, as many
    // calls as they take).
    try await meter.phase("dust · generation paths") { note in
        let entry = manifest.names["generation-paths"]!
        let size = manifest.names["first-coins"]!.entries!
        let room = how.allPaths ? Int.max : try manifest.profile.requestsPerTable(tables: entry.tables!)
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
                                         options: ReadOptions(padding: options.padding, maxCalls: callsOf(how)))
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
    wallet.toCheckSince = nil
    try await meter.phase("dust · save") { _ in try wallet.save() }
    return ModuleUpdate(summary: DustSummary(height: manifest.height, blockTime: manifest.blockTime, eraFirstHeight: wallet.state.eraFirstHeight,
                                             firstCoins: manifest.names["first-coins"]!.entries!, spends: manifest.names["spends"]!.entries!, leaves: leaves,
                                             newCandidates: newCandidates, newChains: newChains, moved: moved, pending: wallet.state.candidates.count, first: first),
                        gained: gained, scanned: scanned, found: newCandidates)
}

/// The files as of T against the manifest of T: each count exactly the manifest's (the files are at its height: the
/// map, the spend file's bytes and the entries in memory, the commitment tree's full groups, the change log applied),
/// and each file held from byte 0 hashed to its etag (a first sync's, read before the genesis and era were known, and
/// the map's bytes topic messages appended, checked here first), the date map of a first sync against its own answer's.
/// Returns the names checked; throws `ManifestMismatch` for a file that differs.
func checkDustFiles(_ wallet: DustWallet, _ m: Manifest) throws -> String {
    let fc = m.names["first-coins"]!.entries!, spends = m.names["spends"]!.entries!, full = try m.groupsOf("paths").fullGroups
    let changes = m.names["first-coins-changes"]!.entries!
    if wallet.mapHeld != fc || wallet.spendsFileHeld != spends || wallet.spendsHeld != spends || wallet.rootsHeld != full
        || wallet.state.changesHeld.map({ $0 != changes }) == true {
        throw ManifestMismatch(message: "the Dust files held as of height \(m.height) (first coins \(wallet.mapHeld), spends \(wallet.spendsFileHeld) in the file "
                                   + "and \(wallet.spendsHeld) in memory, group roots \(wallet.rootsHeld), change log \(wallet.state.changesHeld.map(String.init) ?? "not read")) "
                                   + "are not its manifest's counts (\(fc), \(spends), \(full), \(changes))")
    }
    var checked: [String] = []
    do {
        if wallet.state.start.firstCoins == 0 { checked.append(try checkAgainstManifest("first-coins", wallet.map, wallet.context("first-coins"), &wallet.mapHash, m)) }
        checked.append(try checkAgainstManifest("paths", wallet.roots, wallet.context("paths"), &wallet.rootsHash, m))
        if wallet.state.start.spends == 0 {
            var whole = RunningHash()
            checked.append(try checkAgainstManifest("spends", wallet.spendsFile, wallet.context("spends"), &whole, m))
        }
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
    return checked.joined(separator: ", ")
}

/// The phase `dust · files`: the first-coins map, the change log from the count held (not kept, so not checked;
/// returned), `spends` through its entry of `spends-chunks`, and the commitment tree's group roots `file/paths`, each's
/// missing bytes as of T, at the same time (with no manifest to pin them, each file is read on its own); each held from
/// byte 0 checked against T's `ETag` of the answer that reached its end, once the wallet knows its chain and era. Nothing
/// of the wallet changes until all four are in. `generation-paths`, changed in place, is a private read's.
func dustFiles(_ ctx: SyncContext, _ wallet: DustWallet, target: Int) async throws -> [UInt8] {
    let client = ctx.client
    let identity: () async throws -> Void = { try await dustIdentity(client, wallet, height: target) }
    return try await ctx.meter.phase("dust · files") { note in
        let before = (wallet.mapHeld, wallet.spendsFileHeld, wallet.rootsHeld)
        let start = wallet.state.start
        let (heldMap, heldRoots, mapHash, rootsHash) = (wallet.map, wallet.roots, wallet.mapHash, wallet.rootsHash)
        let known = !wallet.state.genesis.isEmpty
        let unchecked = known ? "held from a date" : "checked against the manifest, the chain not known yet"
        let contexts = (known && start.firstCoins == 0 ? wallet.context("first-coins") : nil, known ? wallet.context("paths") : nil)
        async let mapRead = readTail(client, "first-coins", held: heldMap, heldFrom: start.firstCoins * firstCoinMapEntryBytes, align: firstCoinMapEntryBytes,
                                     context: contexts.0, hash: mapHash, height: target, unchecked: unchecked, identity: identity)
        async let changesRead = readChangeLog(client, from: wallet.state.changesHeld, height: target, identity: identity)
        async let spendsRead = readSpends(client, wallet, height: target, identity: identity)
        async let rootsRead = readTail(client, "paths", held: heldRoots, align: nodeBytes, context: contexts.1, hash: rootsHash, height: target,
                                       unchecked: unchecked, identity: identity)
        let (map, changes, spends, roots) = try await (mapRead, changesRead, spendsRead, rootsRead)
        apply(map, to: &wallet.map, &wallet.mapHash)
        if let spends { try wallet.apply(spends) }
        apply(roots, to: &wallet.roots, &wallet.rootsHash)
        for (name, read) in [("map", map), ("roots", roots)] where read.kind == .replace { wallet.replaced(name) }
        // A map read whole again is scanned again from its start.
        if map.kind == .replace { wallet.state.scanned = wallet.state.start.firstCoins }
        let spendsCheck = spends.map { (checked: $0.checked, word: $0.word) } ?? (checked: false, word: "spends: nothing new")
        note("as of height \(target): first coins \(before.0) → \(wallet.mapHeld), spends \(before.1) → \(wallet.spendsFileHeld), "
             + "change log +\(changes.count / firstCoinChangeBytes), group roots \(before.2) → \(wallet.rootsHeld); \(checkWords([map, roots], more: [spendsCheck]))")
        return changes
    }
}

/// Applies change log entries read from the count held on (all of them, to the target height) to the wallet's own Night
/// records, and moves the count on. Nothing for a wallet that holds no count yet.
func applyChanges(_ ctx: SyncContext, _ wallet: DustWallet, _ changes: [UInt8]) throws {
    guard let held = wallet.state.changesHeld, !changes.isEmpty else { return }
    let mine = try firstCoinChangesOf(changes, indexes: Set(wallet.state.chains.map(\.index)))
    for change in mine {
        let i = wallet.state.chains.firstIndex { $0.index == change.index }!
        try changeRecord(&wallet.state.chains[i], spentTime: change.spentTime)
    }
    wallet.state.changesHeld = held + changes.count / firstCoinChangeBytes
    ctx.log("dust change log: \(changes.count / firstCoinChangeBytes) entries applied, \(plural(mine.count, "change")) to the wallet's Night records")
}

/// The first-coins map's entries not scanned yet, against the wallet's key: every match not known is a candidate, found
/// at `foundAt` (the height its bytes are of).
func scanMap(_ ctx: SyncContext, _ wallet: DustWallet, owner: [UInt8], foundAt: Int?) async throws -> Int {
    try await ctx.meter.phase("dust · scan") { note in
        let from = (wallet.state.scanned - wallet.state.start.firstCoins) * firstCoinMapEntryBytes
        let matches = try firstCoinMatches(Array(wallet.map[from...]), keys: [owner], first: wallet.state.scanned)
        let known = Set(wallet.state.candidates.map(\.index) + wallet.state.chains.map(\.index))
        let added = matches.filter { !known.contains($0.index) }
        wallet.state.candidates += added.map { DustCandidate(index: $0.index, tries: 0, foundHeight: foundAt) }
        let scanned = wallet.mapHeld - wallet.state.scanned
        wallet.state.scanned = wallet.mapHeld
        note("\(scanned) map entries: \(plural(added.count, "candidate"))")
        return added.count
    }
}

/// The change log's tail from entry `from`, as of `height` (a wallet that holds a count of it; none else reads it). Not
/// kept, so not checked; a log shorter than the count asks `identity`, then reads nothing.
private func readChangeLog(_ client: ModuleClient, from: Int?, height: Int, identity: () async throws -> Void) async throws -> [UInt8] {
    guard let from else { return [] }
    do {
        return try await client.fileTail("first-coins-changes", from: from * firstCoinChangeBytes, align: firstCoinChangeBytes, height: height).bytes
    } catch is FileShorterThanHeld {
        try await identity()
        return []
    }
}

/// Throws unless a `mod-dust` manifest serves the files a Dust update needs.
private func servesDust(_ m: Manifest) throws {
    for name in ["spends", "paths", "first-coins", "first-coins-changes", "generation-paths"] where m.names[name] == nil {
        throw WalletError("the server's mod-dust serves no \(name): Dust cannot be synced from it")
    }
}

/// A read of `file/spends` (`readSpends`), applied to the wallet by `DustWallet.apply`.
struct SpendsRead {
    /// The chunk the bytes begin at, and the file's byte where it starts.
    let chunk: Int
    let at: Int
    let bytes: [UInt8]
    /// The running hash of the copy's full chunks after the read.
    let hash: RunningHash
    let checked: Bool
    /// For the sync's note.
    let word: String
}

extension DustWallet {
    /// Applies a read of the spend file: its bytes take the copy's place from the chunk it begins at.
    func apply(_ read: SpendsRead) throws {
        if spendsFile.isEmpty && spendsFileHeld == state.start.spends { spendsFileStart = read.at }
        try replaceSpends(fromChunk: read.chunk, at: read.at, bytes: read.bytes)
        spendsHash = read.hash
    }
}

/// Throws `SyncRestart` when the `mod-dust` manifest of the target height is of another chain or ledger era than the
/// wallet's: what a file that does not hash to its `ETag`, or is shorter than held, is first asked. Nothing before the
/// wallet knows its chain.
func dustIdentity(_ client: ModuleClient, _ wallet: DustWallet, height: Int) async throws {
    guard !wallet.state.genesis.isEmpty else { return }
    let m = try await client.manifestAt(height)
    if m.genesis != wallet.state.genesis { throw SyncRestart(why: .genesis, message: "the server's genesis is not the copy's") }
    if m.eraFirstHeight != wallet.state.eraFirstHeight {
        throw SyncRestart(why: .era, message: "a new ledger era starts at \(m.eraFirstHeight.map(String.init) ?? "undefined")")
    }
}

/// Reads `file/spends` as of `height` (the latest state when nil) from the start of the chunk holding the next entry of
/// the copy's bytes (`dust/spend-file.md`): the index `spends-chunks` from that chunk's entry by tail, then the spend
/// file from where the index says the chunk starts to its end, by tail, every range after the first naming the first
/// answer's `ETag`. As of a height the bytes are that height's, or refused `410 file-changed` (a block rewrote the chunk
/// still filling): a `412` there is the same, the update's target height is gone. On the latest route a `412` reads
/// again from the same chunk. A copy held from the file's first entry, of a chain the wallet knows, is checked: its full
/// chunks' running hash and the bytes read give the file's `etag`, compared with the answer's; on a difference
/// `identity` is asked, then the file is read whole again. Nothing of the wallet changes here. Nil when the index has no
/// chunk past the copy, or the server's file is shorter than the copy (nothing new).
func readSpends(_ client: ModuleClient, _ wallet: DustWallet, height: Int? = nil, identity: () async throws -> Void) async throws -> SpendsRead? {
    let held = wallet.spendsFileHeld
    let chunk = held / spendChunkEntries
    let known = !wallet.state.genesis.isEmpty
    let context = known && wallet.state.start.spends == 0 ? wallet.context("spends") : nil
    let unchecked = known ? "held from a date" : "checked against the manifest, the chain not known yet"
    let index: FileTail
    do {
        index = try await client.fileTail("spends-chunks", from: chunk * spendIndexEntryBytes, align: spendIndexEntryBytes, height: height)
    } catch is FileShorterThanHeld {
        try await identity()
        return nil
    }
    if index.bytes.isEmpty {
        // A 416 at the index's entry of the chunk: no chunk past the copy's full ones is opened.
        if held % spendChunkEntries != 0 { throw WalletError("file/spends-chunks has no entry for chunk \(chunk), which the wallet holds part of") }
        return nil
    }
    let start = try spendIndexStarts(index.bytes, firstChunk: chunk)[0]
    // Where the copy holds the chunk: its end when the copy holds no entry of it, else a chunk that begins there.
    let first = wallet.spendsFile.isEmpty && held == wallet.state.start.spends
    let local = start - (first ? start : wallet.spendsFileStart)
    let holdsChunk = held % spendChunkEntries != 0
    let fits = holdsChunk
        ? local >= 0 && local < wallet.spendsFile.count && (try? spendChunkEnd(wallet.spendsFile, at: local).first) == chunk * spendChunkEntries
        : local == wallet.spendsFile.count
    if !fits { throw WalletError("file/spends-chunks gives chunk \(chunk) the start \(start), not where the wallet's copy holds it") }
    func pinnedTail(from: Int) async throws -> FileTail {
        var attempt = 0
        while true {
            do {
                return try await client.fileTail("spends", from: from, pinned: true, height: height)
            } catch is MovedOn where attempt < 8 && height == nil {
                // A block rewrote the chunk between two answers: the read starts again from the chunk.
                attempt += 1
            }
        }
    }
    let tail: FileTail
    do {
        tail = try await pinnedTail(from: start)
    } catch is FileShorterThanHeld {
        try await identity()
        return nil
    }
    if tail.bytes.isEmpty {
        if holdsChunk { throw WalletError("file/spends holds no byte from \(start), where the wallet's copy holds chunk \(chunk)") }
        return nil
    }
    var hash = wallet.spendsHash
    guard let context else { return SpendsRead(chunk: chunk, at: start, bytes: tail.bytes, hash: hash, checked: false, word: "spends not checked (\(unchecked))") }
    guard let etag = tail.etag else { return SpendsRead(chunk: chunk, at: start, bytes: tail.bytes, hash: hash, checked: false, word: "spends not checked (no ETag)") }
    if try fileEtag(context, contentHash: hash.digest(wallet.spendsFile, upTo: local, then: tail.bytes)) == etag {
        return SpendsRead(chunk: chunk, at: start, bytes: tail.bytes, hash: hash, checked: true, word: "spends")
    }
    // A difference: the copy is kept; another chain or era starts the sync again, else the file is read whole again.
    try await identity()
    let whole = try await pinnedTail(from: 0)
    guard let wholeEtag = whole.etag, try fileEtag(context, bytes: whole.bytes) == wholeEtag else {
        throw WalletError("file/spends read whole does not hash to its ETag")
    }
    return SpendsRead(chunk: 0, at: 0, bytes: whole.bytes, hash: RunningHash(), checked: true, word: "spends read whole again (the copy did not hash to the ETag)")
}

/// The generation tree's full groups' roots as of the manifest's height, T. Its entries change in place, so a wallet with
/// no copy reads the file whole; a returning one reads the new entries and those of every changed unit, as
/// `changesSince` lists them.
private func readGenerationRoots(_ client: ModuleClient, _ wallet: DustWallet, _ copy: Manifest?, _ m: Manifest, target: Int) async throws {
    let entry = m.names["generation-paths"]!
    let full = try m.groupsOf("generation-paths").fullGroups
    // Every range is read as of T, under the manifest's etag (specification FR-011): T's bytes are fixed, or the server
    // refuses them once they are gone (`410 file-changed`), and the update takes a newer T.
    var roots = [UInt8](repeating: 0, count: full * nodeBytes)
    let changes = copy == nil || wallet.masks.isEmpty ? nil : try changesSince(copy: copy!, now: m)
    let listed = changes?.restart == nil ? changes?.names.first { $0.name == "generation-paths" } : nil
    if copy == nil || changes == nil || changes?.restart != nil || listed?.why == .new || listed?.why == .rebuilt {
        let bytes = try await client.fileRange("generation-paths", start: 0, end: roots.count, etag: entry.etag, align: nodeBytes, height: target)
        roots.replaceSubrange(0..<bytes.count, with: bytes)
    } else {
        let keep = Swift.min(wallet.generationRoots.count, roots.count)
        roots.replaceSubrange(0..<keep, with: wallet.generationRoots[0..<keep])
        if let file = listed?.file {
            guard case let .entries(_, bytes, _) = file else { throw WalletError("a read of kind \(file) of generation-paths") }
            for range in bytes {
                let read = try await client.fileRange("generation-paths", start: range.lowerBound, end: range.upperBound, etag: entry.etag, align: nodeBytes,
                                                      height: target)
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
