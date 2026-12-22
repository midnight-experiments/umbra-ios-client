// The web wallet's `test/dust.test.ts`, case for case, with the Rust library's ledger functions and tree hash in place
// of the ledger package and the scan kernel; then the Dust vectors that waited for the ledger's functions (task 2.4 of
// the plan) as far as they hold what the derivations take, and the pieces the Dust sync adds (the walk, the check of
// the chains, the journal a failed sync rolls back, the view's numbers). Needs no server.
//
// What the vectors `dust-spends/walk.json` and `dust-commitment-path/check.json` do not hold: the keys of their test
// wallets (UmbraDB's test chains make them from fixed Dust seeds, `DustSecretKey.fromSeed`, which the Rust library does
// not take: a wallet's keys come from a mnemonic or a Zswap seed) and, for `check.json`, the coins and spend entries
// of its chain. Their derivations (a coin's nullifier, the coin a spend makes, its commitment) are therefore taken
// from the vectors themselves, through `DustDerivation`, and what is checked is the walk and the check: which entries
// each coin's search looks at and matches, which coins one call reads, where each chain ends and its status. The
// ledger's own derivations are checked by phase 1's cross-check against the ledger package and by every comparison
// with the web wallet on the test wallets' real chains.
import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

final class DustTests: XCTestCase {
    // MARK: - test/dust.test.ts, "the Dust steps against the vectors"

    /// "computes a first coin's nonce, commitment and generation leaf from its record and the owner's key".
    func testComputesAFirstCoinsNonceCommitmentAndGenerationLeafFromItsRecordAndTheOwnersKey() throws {
        let vector = try vectorJSON("first-coins/records.json")
        let firsts = try XCTUnwrap(vector["firstCoins"]?.array)
        XCTAssertGreaterThan(firsts.count, 0)
        for first in firsts {
            let owner = try hexBytes(first["owner"])
            let record = try hexBytes(first["record"])
            let at = "first coin \(first["index"]!.int!)"
            XCTAssertEqual(try firstCoinMatches(try hexBytes(first["mapEntry"]), keys: [owner]), [FirstCoinMatch(index: 0, key: 0)], at)
            let coin = try firstCoinOf(owner: owner, record: record)
            XCTAssertEqual(Bytes.hex(coin.nonce), first["nonce"]?.string, at)
            XCTAssertEqual(Bytes.hex(try RustDust.commitment(try qualified(coin, owner: owner))), first["commitment"]?.string, at)
            XCTAssertEqual(Bytes.hex(try RustDust.generationValue(try generationInfo(owner: owner, record: record))), first["generationLeaf"]?.string, at)
        }
        // A Night spent: the change log's entry rewrites the record's spent time, and the leaf follows.
        let s = try XCTUnwrap(vector["spentInPlace"])
        let owner = try hexBytes(s["owner"])
        let changes = try firstCoinChangesOf(try hexBytes(s["change"]), indexes: [s["index"]!.int!])
        XCTAssertEqual(changes.count, 1)
        let before = try hexBytes(s["before"])
        let after = try withSpentTime(before, spentTime: changes[0].spentTime)
        XCTAssertEqual(Bytes.hex(after), s["after"]?.string)
        for (record, leaf) in [(before, s["leafBefore"]), (after, s["leafAfter"])] {
            XCTAssertEqual(Bytes.hex(try RustDust.generationValue(try generationInfo(owner: owner, record: record))), leaf?.string)
        }
    }

    /// "decodes the spend file's chunks".
    func testDecodesTheSpendFilesChunks() throws {
        let vector = try vectorJSON("dust-spends/chunks.json")
        for chunk in try XCTUnwrap(vector["chunks"]?.array) {
            let decoded = try decodeSpendChunk(try hexBytes(chunk["bytes"]))
            XCTAssertEqual(decoded.first, chunk["first"]?.int)
            XCTAssertEqual(decoded.count, chunk["count"]?.int)
            XCTAssertEqual(decoded.firstHeight, chunk["firstHeight"]?.int)
        }
    }

    // MARK: - test/dust.test.ts, "Merkle paths with the kernel's hash" (here the ledger's, from the Rust library)

    /// "assembles the Mainnet Zswap vectors' paths to their roots".
    func testAssemblesTheMainnetZswapVectorsPathsToTheirRoots() throws {
        let hash = RustTreeHash()
        for file in ["merkle-path/full-group.json", "merkle-path/open-group.json"] {
            let v = try vectorJSON(file)
            let (given, computed) = (try XCTUnwrap(v["given"]), try XCTUnwrap(v["computed"]))
            let roots = GroupRoots(size: given["size"]!.int!, closedRoots: try hexBytes(given["closedRoots"]), openRoot: try hexBytes(given["openRoot"]))
            let path = try merklePath(hash, roots: roots, position: given["position"]!.int!, record: try hexBytes(given["record"]),
                                      options: PathOptions(expectedRoot: try hexBytes(given["root"])))
            XCTAssertEqual(Bytes.hex(path.leaf), computed["leaf"]?.string, file)
            XCTAssertEqual(path.siblings.map { Bytes.hex($0) }, computed["siblings"]?.array?.compactMap(\.string), file)
            XCTAssertEqual(path.goesLeft, computed["goesLeft"]?.array?.compactMap(\.bool), file)
            XCTAssertEqual(Bytes.hex(path.root), computed["root"]?.string, file)
        }
    }

    /// "assembles the generation tree's paths, whose leaves change in place".
    func testAssemblesTheGenerationTreesPathsWhoseLeavesChangeInPlace() throws {
        let hash = RustTreeHash()
        let vector = try vectorJSON("dust-generation-path/groups.json")
        var checked = 0
        for height in try XCTUnwrap(vector["heights"]?.array) {
            let manifest = try height["manifest"]!.string.map { try JSON.value($0) } ?? height["manifest"]!
            let size = try XCTUnwrap(manifest["first-coins"]?["entries"]?.int)
            let generation = try XCTUnwrap(manifest["generation-paths"])
            let roots = GroupRoots(size: size, closedRoots: try hexBytes(height["fileGenerationPaths"]), openRoot: try hexBytes(generation["openRoot"]))
            for read in try XCTUnwrap(height["reads"]?.array) {
                let owner = try hexBytes(read["owner"])
                let at = "index \(read["index"]!.int!) at \(height["height"]!.int!)"
                let leaf = try RustDust.generationValue(try generationInfo(owner: owner, record: try hexBytes(read["firstCoinRecord"])))
                XCTAssertEqual(Bytes.hex(leaf), read["leaf"]?.string, at)
                let record = try hexBytes(read["record"])
                let slot = read["slot"]!.int!
                XCTAssertEqual(Bytes.hex(record[(32 * slot)..<(32 * slot + 32)]), read["leaf"]?.string, at)
                let path = try merklePath(hash, roots: roots, position: read["index"]!.int!, record: record,
                                          options: PathOptions(expectedRoot: try hexBytes(generation["root"]),
                                                               tree: TreeId(name: "test/dust-generations", inPlace: true)))
                XCTAssertEqual(path.siblings.map { Bytes.hex($0) }, read["siblings"]?.array?.compactMap(\.string), at)
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 5)
    }

    // MARK: - The vectors left for this phase (task 2.4 of the plan)

    /// `first-coins/records.json`'s Night updates: each change log entry, and the generation leaf of the record it
    /// rewrites.
    func testTheFirstCoinsVectorsNightUpdates() throws {
        let vector = try vectorJSON("first-coins/records.json")
        let updates = try XCTUnwrap(vector["updates"]?.array)
        XCTAssertGreaterThan(updates.count, 0)
        for u in updates {
            let index = u["index"]!.int!
            let spent = UInt64(u["spentTime"]!.string ?? jsString(u["spentTime"]!))!
            XCTAssertEqual(Bytes.hex(try firstCoinChange(index: index, spentTime: spent)), u["change"]?.string, "update of \(index)")
            let generation = LedgerGenerationInfo(value: u["nightValue"].map(jsString)!, owner: Data(try hexBytes(u["owner"])),
                                                  nonce: Data(try hexBytes(u["initialNonce"])), dtime: spent)
            XCTAssertEqual(Bytes.hex(try RustDust.generationValue(generation)), u["generationLeaf"]?.string, "update of \(index)")
        }
    }

    /// `dust-spends/walk.json`: the walk of each chain through the fixture world's spend file, its coins' nullifiers'
    /// 4 bytes given by the vector (`searches`), and the check confirming the kept entries' coins alone.
    func testWalksTheSpendFileAndKeepsTheCandidatesTheCheckConfirms() throws {
        let vector = try vectorJSON("dust-spends/walk.json")
        let chunk = try decodeSpendChunk(try hexBytes(vector["file"]))
        XCTAssertEqual(chunk.count, vector["entries"]?.int)
        var spends = SpendColumns(first: chunk.first)
        spends.append(prefixes: (0..<chunk.count).map { word(Array(chunk.prefixes[(4 * $0)..<(4 * $0 + 4)])) }, declaredTimes: chunk.declaredTimes,
                      positions: chunk.positions, fees: chunk.fees)
        XCTAssertEqual(try XCTUnwrap(vector["prefixes"]?.array).map(\.string), (0..<spends.count).map { Bytes.hex(Bytes.littleEndian(UInt64(spends.prefixes[$0]), count: 4)) })
        var allDropped = Set<Int>()
        for chain in try XCTUnwrap(vector["chains"]?.array) {
            let name = chain["name"]!.string!
            let searches = try XCTUnwrap(chain["searches"]?.array).map { (prefix: $0["prefix"]!.string!, from: $0["from"]!.int!) }
            let kept = try XCTUnwrap(chain["kept"]?.array).map { (entry: $0["entry"]!.int!, position: $0["position"]!.int!) }
            let keptEntries = kept.map { $0.entry }
            let dropped = Set(ints(chain["dropped"]))
            allDropped.formUnion(dropped)
            let derive = VectorWalk(spends: spends, searches: searches, kept: Set(keptEntries))
            var seen: [(prefix: String, from: Int)] = []
            let start = VectorWalk.coin(position: chain["firstCoinPosition"]!.int!, entry: nil)
            let root = try walk(spends, from: start, derive) { _, word, from in seen.append((Bytes.hex(Bytes.littleEndian(UInt64(word), count: 4)), from)) }
            // Each coin's search: its 4 bytes and the first entry looked at, in the vector's order.
            XCTAssertEqual(seen.map { $0.prefix }, searches.map { $0.prefix }, name)
            XCTAssertEqual(seen.map { $0.from }, searches.map { $0.from }, name)
            // Every entry that matched, kept or dropped.
            let matched = Set(root.inOrder.dropFirst().compactMap { VectorWalk.entry(of: $0.coin) })
            XCTAssertEqual(matched, Set(keptEntries).union(dropped), name)
            // The check: every coin read, the kept entries' coins pass; the chain ends at the last kept coin.
            for coin in root.inOrder { coin.record = derive.groupRecord(holding: coin) }
            let (at, status) = chainEnd(root, leaves: Int.max)
            XCTAssertEqual(at.depth, kept.count, name)
            XCTAssertEqual(at.coin.mtIndex, kept.last?.position ?? chain["firstCoinPosition"]!.int!, name)
            XCTAssertEqual(status, .checked, name)
            var path: [Int] = []
            var node = root
            while let next = node.next.first(where: passed) {
                path.append(VectorWalk.entry(of: next.coin)!)
                XCTAssertEqual(next.coin.mtIndex, spends.positions[path.last!], name)
                node = next
            }
            XCTAssertEqual(path, keptEntries, name)
        }
        // The dropped entries are the other owners' entries sharing a wallet coin's 4 bytes.
        XCTAssertEqual(allDropped, Set(try XCTUnwrap(vector["falseMatches"]?.array).map { $0["entry"]!.int! }))
    }

    /// `dust-commitment-path/check.json`: the coins of every walk read in one call (breadth first, the coins past the
    /// tree's size left out), and where each chain ends with its status, at the head and with the paths of an older
    /// height. The walks' trees are the vector's (its `about` names the parent of each dropped coin); a coin passes when
    /// its slot holds its commitment, which here is the vector's for the chain's coins and another for a dropped one.
    func testChecksTheTestChainsDustChainsInOneCall() throws {
        let vector = try vectorJSON("dust-commitment-path/check.json")
        // Each chain's coins in order, and where each dropped coin came from (the vector's `about`: 200 and 773 from
        // another owner's entries sharing A's and A2's 4 bytes, 422 sharing C's).
        let steps: [String: [Int]] = ["A": [10, 261, 523], "B": [50, 524, 774], "C": [90], "D": [771]]
        let droppedFrom = [200: 10, 773: 523, 422: 90]
        for walkName in ["headWalk", "pastLeaves"] {
            let w = try XCTUnwrap(vector[walkName])
            let leaves = w["leaves"]!.int!
            var held: [Int: [UInt8]] = [:]
            for read in try XCTUnwrap(w["reads"]?.array) { held[read["position"]!.int!] = try hexBytes(read["held"]) }
            let chains = try XCTUnwrap(w["chains"]?.array)
            // The trees: a chain's coins, and the dropped coins hung under their parents, children in position order.
            var roots: [Reached] = []
            for chain in chains {
                let name = chain["name"]!.string!
                func node(_ position: Int, depth: Int) -> Reached {
                    var children = steps[name]!.firstIndex(of: position).flatMap { i in i + 1 < steps[name]!.count ? [steps[name]![i + 1]] : nil } ?? []
                    children += droppedFrom.filter { $0.value == position }.map(\.key)
                    let commitment = droppedFrom[position] == nil ? (held[position] ?? [UInt8](repeating: 7, count: 32)) : [UInt8](repeating: 0xff, count: 32)
                    return Reached(coin: VectorWalk.coin(position: position, entry: nil), commitment: commitment,
                                   next: children.sorted().map { node($0, depth: depth + 1) }, depth: depth)
                }
                XCTAssertEqual(chain["first"]?.int, steps[name]![0], walkName)
                roots.append(node(steps[name]![0], depth: 0))
            }
            // One table, a group a row, as at these trees' sizes (`dust-commitment-path/groups.json`).
            let (coins, groups) = try coinsForCall(roots, leaves: leaves, room: 32) { GroupPlace(group: $0 / groupSize, table: 0, row: $0 / groupSize) }
            XCTAssertEqual([coins.map(\.coin.mtIndex)], try XCTUnwrap(w["calls"]?.array).map { ints($0) }, walkName)
            XCTAssertEqual(groups, Array(Set(coins.map { $0.coin.mtIndex / groupSize })).sorted(), walkName)
            for coin in coins {
                var record = [UInt8](repeating: 0, count: groupSize * nodeBytes)
                let slot = coin.coin.mtIndex % groupSize
                record.replaceSubrange((slot * nodeBytes)..<((slot + 1) * nodeBytes), with: try XCTUnwrap(held[coin.coin.mtIndex], "\(walkName) read \(coin.coin.mtIndex)"))
                coin.record = record
            }
            for (chain, root) in zip(chains, roots) {
                let at = "\(walkName) \(chain["name"]!.string!)"
                let (end, status) = chainEnd(root, leaves: leaves)
                XCTAssertEqual(end.coin.mtIndex, chain["position"]?.int, at)
                XCTAssertEqual(status.rawValue, chain["status"]?.string, at)
                XCTAssertEqual(Array(steps[chain["name"]!.string!]!.dropFirst().prefix(end.depth)), ints(chain["steps"]), at)
                let dropped = root.inOrder.filter { $0.record != nil && !passed($0) }.map(\.coin.mtIndex)
                XCTAssertEqual(dropped, ints(chain["dropped"]), at)
                // The chain's last coin's commitment is the one its slot held.
                XCTAssertEqual(held[end.coin.mtIndex].map { Bytes.hex($0) }, chain["commitment"]?.string, at)
            }
        }
    }

    // MARK: - What the Dust sync adds

    /// A walk deeper than a thread's stack: a chain of 20,000 spends, each matching the coin before.
    func testWalksAChainDeeperThanAThreadsStack() throws {
        let n = 20_000
        var spends = SpendColumns()
        spends.append(prefixes: (0..<n).map { UInt32($0 + 1) }, declaredTimes: Array(repeating: 0, count: n), positions: (0..<n).map { $0 + 1 },
                      fees: Array(repeating: .zero, count: n))
        struct Chain: DustDerivation {
            func nullifierWord(_ coin: DustCoin) throws -> UInt32 { UInt32(coin.mtIndex + 1) }
            func successor(_ coin: DustCoin, declaredTime: Int, fee: Unsigned128, position: Int) throws -> DustCoin { VectorWalk.coin(position: position, entry: nil) }
            func commitment(_ coin: DustCoin) throws -> [UInt8] { [] }
        }
        var node = try walk(spends, from: VectorWalk.coin(position: 0, entry: nil), Chain())
        var depth = 0
        while let next = node.next.first {
            XCTAssertEqual(node.next.count, 1)
            node = next
            depth += 1
        }
        XCTAssertEqual(depth, n)
        XCTAssertEqual(node.depth, n)
    }

    /// A chain moves on to its next coin only when that coin's path leads to the manifest's root: with the path failed it
    /// stays where it was, its sent mark and last path kept, and waits; with the path, it moves (spec 00105, B2).
    func testAChainMovesOnOnlyWhenItsNextCoinsPathLeadsToTheRoot() {
        let first = VectorWalk.coin(position: 3, entry: nil)
        let next = Reached(coin: VectorWalk.coin(position: 9, entry: 0), commitment: [], next: [], depth: 1)
        let held = [Data(repeating: 1, count: 32)]
        let chain = DustChain(index: 0, record: Data(count: 64), first: first, last: first, steps: 0, status: .checked, commitmentPathHeight: 5,
                              generationPathHeight: nil, commitmentPath: held, generationPath: nil, sentIn: "aa")
        var failed = chain
        XCTAssertFalse(stepChain(&failed, to: next, status: .checked, path: nil, height: 6))
        XCTAssertEqual(failed.last, first, "not moved on")
        XCTAssertEqual(failed.steps, 0)
        XCTAssertEqual(failed.sentIn, "aa", "its sent mark kept")
        XCTAssertEqual(failed.commitmentPath, held)
        XCTAssertEqual(failed.commitmentPathHeight, 5)
        XCTAssertEqual(failed.status, .waiting, "checked again at the next sync")

        var passed = chain
        let path = [Data(repeating: 2, count: 32)]
        XCTAssertTrue(stepChain(&passed, to: next, status: .checked, path: path, height: 6))
        XCTAssertEqual(passed.last, next.coin)
        XCTAssertEqual(passed.steps, 1)
        XCTAssertNil(passed.sentIn)
        XCTAssertEqual(passed.commitmentPath, path)
        XCTAssertEqual(passed.commitmentPathHeight, 6)
        XCTAssertEqual(passed.status, .checked)
    }

    /// The Dust half's snapshot holds the height a chain waits from: a pass that fails and goes back keeps it (spec 00105,
    /// B6).
    func testTheSnapshotKeepsTheHeightAChainWaitsFrom() throws {
        let wallet = try Wallet.open(server: followServer, secret: followPhrase, storage: MemoryStorage())
        let d = try XCTUnwrap(wallet.dust)
        d.toCheckSince = 100
        let before = d.snapshot()
        // What a private read does before its save, which then fails.
        d.toCheckSince = nil
        d.restore(before)
        XCTAssertEqual(d.toCheckSince, 100)
    }

    /// The journal puts back every key a sync wrote or deleted, byte for byte, and nothing after a commit.
    func testTheJournalPutsStorageBackAfterAFailedSync() throws {
        let base = MemoryStorage()
        try base.write("w/a", Data([1, 2, 3]))
        try base.write("w/b", Data([4]))
        let journal = SyncJournal(base: base)
        journal.begin()
        try journal.write("w/a", Data([9]))
        try journal.write("w/a", Data([8, 8]))
        try journal.delete("w/b")
        try journal.write("w/c", Data([5]))
        try journal.rollback()
        XCTAssertEqual(try base.keys(prefix: "w/"), ["w/a", "w/b"])
        XCTAssertEqual(try base.read("w/a"), Data([1, 2, 3]))
        XCTAssertEqual(try base.read("w/b"), Data([4]))
        journal.begin()
        try journal.write("w/a", Data([9]))
        journal.commit()
        try journal.rollback()
        XCTAssertEqual(try base.read("w/a"), Data([9]))
    }

    /// The view's numbers as the web wallet writes them: a field element in decimal, a time as `toISOString`.
    func testWritesFieldElementsAndTimesAsTheWebWallet() throws {
        XCTAssertEqual(decimalOfLittleEndian([UInt8](repeating: 0, count: 32)), "0")
        XCTAssertEqual(decimalOfLittleEndian([1] + [UInt8](repeating: 0, count: 31)), "1")
        XCTAssertEqual(decimalOfLittleEndian([0, 1]), "256")
        XCTAssertEqual(decimalOfLittleEndian([UInt8](repeating: 0xff, count: 32)),
                       "115792089237316195423570985008687907853269984665640564039457584007913129639935")
        XCTAssertEqual(isoString(milliseconds: 0), "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(isoString(milliseconds: 1_764_553_350_123), "2025-12-01T01:42:30.123Z")
        XCTAssertEqual(try millisecondsOf(iso: "2025-12-01T01:42:30Z"), 1_764_553_350_000)
        XCTAssertEqual(try millisecondsOf(iso: "2025-12-01T01:42:30.123Z"), 1_764_553_350_123)
        XCTAssertEqual(compareDecimal("25005000000000000000", "24995000000000000000"), 1)
        XCTAssertEqual(compareDecimal("9", "10"), -1)
    }
}

/// A little-endian word of 4 bytes.
private func word(_ b: [UInt8]) -> UInt32 { UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24 }

/// The derivations of `dust-spends/walk.json`'s chains, from the vector: a coin is marked with the spend entry that made
/// it (in its nonce); its 4 bytes are those of the search that starts at the entry after it (the first coin's, the first
/// search's); a coin passes the check when the entry that made it is kept.
private struct VectorWalk: DustDerivation {
    let spends: SpendColumns
    let searches: [(prefix: String, from: Int)]
    let kept: Set<Int>

    static func coin(position: Int, entry: Int?) -> DustCoin {
        DustCoin(initialValue: "0", nonce: Data(entry.map { Bytes.littleEndian(UInt64($0 + 1)) } ?? [0]), seq: 0, ctime: 0, backingNight: "", mtIndex: position)
    }

    static func entry(of coin: DustCoin) -> Int? {
        coin.nonce.count == 8 ? Int(Bytes.readLittleEndian([UInt8](coin.nonce), at: 0, count: 8)) - 1 : nil
    }

    func nullifierWord(_ coin: DustCoin) throws -> UInt32 {
        let search = VectorWalk.entry(of: coin).map { e in searches.first { $0.from == e + 1 } } ?? searches.first
        return word(try Bytes.fromHex(try XCTUnwrap(search, "no search for the coin of entry \(String(describing: VectorWalk.entry(of: coin)))").prefix))
    }

    func successor(_ coin: DustCoin, declaredTime: Int, fee: Unsigned128, position: Int) throws -> DustCoin {
        VectorWalk.coin(position: position, entry: try XCTUnwrap(spends.positions.firstIndex(of: position)))
    }

    func commitment(_ coin: DustCoin) throws -> [UInt8] {
        Bytes.littleEndian(UInt64(coin.mtIndex)) + [UInt8](repeating: 1, count: 24)
    }

    /// A group record whose slot holds the coin's commitment when the coin passes, zeros otherwise.
    func groupRecord(holding coin: Reached) -> [UInt8] {
        var record = [UInt8](repeating: 0, count: groupSize * nodeBytes)
        let passes = VectorWalk.entry(of: coin.coin).map { kept.contains($0) } ?? true
        if passes {
            let slot = coin.coin.mtIndex % groupSize
            record.replaceSubrange((slot * nodeBytes)..<((slot + 1) * nodeBytes), with: coin.commitment)
        }
        return record
    }
}
