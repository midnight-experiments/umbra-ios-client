// The Merkle library with a stand-in hash (a leaf is its value's bytes 0 to 30, a node the SHA-256 of its two
// children), as UmbraDB's `test/private-sync/merkle/path.test.ts` tests it with its own stand-in: every position's path,
// from its group's record and the groups' roots, leads to the root of the whole tree computed apart; the memo keeps
// nodes only for its own tree and only from a checked path; a stale open root or a wrong sibling is found. The ledger's
// own hash joins in phase 3, where the vectors' roots are checked with it.

import UmbraClient
import XCTest

/// The stand-in tree hash: the ledger's leaf rule, and SHA-256 of the two children for a node.
struct StandInTreeHash: TreeHash {
    func leaf(_ value: [UInt8]) throws -> [UInt8] { try degrade(value) }
    func node(_ left: [UInt8], _ right: [UInt8]) throws -> [UInt8] { Bytes.sha256(left + right) }
}

final class MerkleLibraryTests: XCTestCase {
    private let tree = StandInTreeHash()

    /// The value stored at position i of a test tree.
    private func value(_ i: Int) -> [UInt8] { Bytes.sha256(Bytes.ascii("value \(i)")) }

    /// The root of the subtree at `level` and `index` of a tree of `n` positions, computed whole, apart from the library.
    private func naive(_ level: Int, _ index: Int, _ n: Int) throws -> [UInt8] {
        if index << level >= n { return zeroNode() }
        if level == 0 { return try tree.leaf(value(index)) }
        return try tree.node(try naive(level - 1, 2 * index, n), try naive(level - 1, 2 * index + 1, n))
    }

    private func roots(_ n: Int) throws -> GroupRoots {
        let full = n / groupSize
        let closed = try (0..<full).flatMap { try naive(groupDepth, $0, n) }
        return GroupRoots(size: n, closedRoots: closed, openRoot: n % groupSize == 0 ? zeroNode() : try naive(groupDepth, full, n))
    }

    private func record(_ group: Int, _ n: Int) -> [UInt8] {
        (0..<groupSize).flatMap { s -> [UInt8] in
            let p = group * groupSize + s
            return p < n ? value(p) : zeroNode()
        }
    }

    func testEveryPositionsPathLeadsToTheRoot() throws {
        for n in [1, 255, 256, 257, 511, 512, 700] {
            let root = try naive(treeDepth, 0, n)
            let given = try roots(n)
            XCTAssertEqual(try rootFromGroups(tree, roots: given), root, "\(n)")
            let id = TreeId(name: "test \(n)")
            let memo = try UpperMemo(tree: id)
            for position in 0..<n {
                let path = try merklePath(tree, roots: given, position: position, record: record(position / groupSize, n),
                                          options: PathOptions(expectedRoot: root, memo: memo, tree: id))
                XCTAssertEqual(path.root, root)
                XCTAssertEqual(path.goesLeft, try directions(position))
                XCTAssertEqual(try rootFromPath(tree, leaf: path.leaf, position: position, siblings: path.siblings), root)
                XCTAssertEqual(path.siblings[0], position ^ 1 < n ? try tree.leaf(value(position ^ 1)) : zeroNode())
            }
        }
    }

    func testTheGroupsRootAndLowerSiblingsFromItsRecord() throws {
        let n = 300
        let given = try roots(n)
        for group in 0..<2 {
            let filled = Swift.min(groupSize, n - group * groupSize)
            let root = try groupRootOf(tree, record: record(group, n), filled: filled)
            XCTAssertEqual(root, group == 0 ? Array(given.closedRoots[0..<nodeBytes]) : given.openRoot)
            let lower = try lowerSiblings(tree, record: record(group, n), slot: 3, filled: filled)
            XCTAssertEqual(lower.root, root)
            XCTAssertEqual(lower.siblings.count, groupDepth)
        }
        XCTAssertEqual(try rootFromGroups(tree, roots: GroupRoots(size: 0, closedRoots: [], openRoot: zeroNode())), zeroNode())
    }

    func testTheMemoKeepsNodesOnlyForItsTreeAndOnlyFromACheckedPath() throws {
        let n = 1200
        let root = try naive(treeDepth, 0, n)
        let given = try roots(n)
        let id = TreeId.dustCommitments(genesis: String(repeating: "ab", count: 32), eraFirstHeight: 3)
        let memo = try UpperMemo(tree: id)
        // With no expected root, the memo is read and nothing is added to it.
        _ = try merklePath(tree, roots: given, position: 1100, record: record(4, n), options: PathOptions(memo: memo, tree: id))
        XCTAssertEqual(memo.size, 0)
        let path = try merklePath(tree, roots: given, position: 1100, record: record(4, n), options: PathOptions(expectedRoot: root, memo: memo, tree: id))
        XCTAssertGreaterThan(memo.size, 0)
        // A refreshed path reads its kept nodes and gives the same siblings.
        let again = try merklePath(tree, roots: given, position: 1100, record: record(4, n), options: PathOptions(expectedRoot: root, memo: memo, tree: id))
        XCTAssertEqual(again, path)
        // A memo given for another tree, or with no tree named, or for a tree whose leaves change in place, is refused.
        let other = TreeId.zswapCommitments(genesis: String(repeating: "ab", count: 32))
        XCTAssertThrowsError(try merklePath(tree, roots: given, position: 1100, record: record(4, n), options: PathOptions(memo: memo, tree: other)))
        XCTAssertThrowsError(try merklePath(tree, roots: given, position: 1100, record: record(4, n), options: PathOptions(memo: memo)))
        let generations = TreeId.dustGenerations(genesis: String(repeating: "ab", count: 32), eraFirstHeight: 3)
        XCTAssertThrowsError(try UpperMemo(tree: generations))
        XCTAssertThrowsError(try merklePath(tree, roots: given, position: 1100, record: record(4, n), options: PathOptions(memo: memo, tree: generations)))
    }

    func testAStaleOpenRootAWrongSiblingAndAWrongRecordAreFound() throws {
        let n = 700
        let root = try naive(treeDepth, 0, n)
        let given = try roots(n)
        let stale = try roots(n - 1)
        XCTAssertThrowsError(try merklePath(tree, roots: GroupRoots(size: n, closedRoots: given.closedRoots, openRoot: stale.openRoot), position: 600,
                                            record: record(2, n), options: PathOptions(expectedRoot: root)))
        XCTAssertThrowsError(try merklePath(tree, roots: given, position: 600, record: record(1, n)))
        let path = try merklePath(tree, roots: given, position: 600, record: record(2, n), options: PathOptions(expectedRoot: root))
        for level in [0, 7, 8, 9, 31] {
            var siblings = path.siblings
            siblings[level][0] ^= 1
            XCTAssertNotEqual(try rootFromPath(tree, leaf: path.leaf, position: 600, siblings: siblings), root, "level \(level)")
        }
        XCTAssertThrowsError(try merklePath(tree, roots: given, position: n, record: record(2, n)))
    }

    func testTheThreeTreesIdentifiers() {
        let genesis = String(repeating: "ab", count: 32)
        XCTAssertEqual(TreeId.zswapCommitments(genesis: genesis), TreeId(name: "\(genesis)/zswap-commitments"))
        XCTAssertEqual(TreeId.dustCommitments(genesis: genesis, eraFirstHeight: 3348434), TreeId(name: "\(genesis)/era-3348434/dust-commitments"))
        XCTAssertEqual(TreeId.dustGenerations(genesis: genesis, eraFirstHeight: 3348434), TreeId(name: "\(genesis)/era-3348434/dust-generations", inPlace: true))
    }

    /// A stand-in of the ledger's functions that keeps the atoms it was given.
    private final class Recording: LedgerHashFunctions {
        var atoms: [[UInt8]] = []
        func transientHash(_ atoms: [[UInt8]]) throws -> [UInt8] {
            self.atoms = atoms
            return fieldAtomOf(Bytes.sha256(atoms.flatMap { $0 }))
        }
        func degradeToTransient(_ value: [UInt8]) throws -> [UInt8] { fieldAtomOf(Array(value[0..<31])) }
        private func fieldAtomOf(_ bytes: [UInt8]) -> [UInt8] {
            var out = Array(bytes.prefix(31))
            while out.last == 0 { out.removeLast() }
            return out
        }
    }

    func testTheLedgerHashShapesItsInputsAsTheTypeScriptDoes() throws {
        let ledger = Recording()
        let tree = LedgerTreeHash(ledger: ledger)
        var left = zeroNode(), right = zeroNode()
        left[0] = 5
        right[3] = 7
        _ = try tree.node(left, right)
        XCTAssertEqual(ledger.atoms, [[5], [0, 0, 0, 7]], "a node hashes two field atoms, trailing zeros trimmed")
        var value = Bytes.sha256(Bytes.ascii("a stored value"))
        value[31] = 0xff
        XCTAssertEqual(try tree.leaf(value), try degrade(value), "a leaf is the value's bytes 0 to 30")
        let nonce = (0..<32).map { UInt8($0 + 1) }
        var owner = zeroNode()
        owner[0] = 9
        let stored = try generationValue(ledger, record: GenerationRecord(value: Unsigned128(256), owner: owner, nonce: nonce, dtime: nil))
        XCTAssertEqual(ledger.atoms, [[0, 1], [9], [32], Array(nonce[0..<31]), Array(repeating: 0xff, count: 8)],
                       "value, owner, the nonce's byte 31, its bytes 0 to 30, dtime (u64 max while unspent)")
        XCTAssertEqual(stored[31], 0)
        XCTAssertThrowsError(try generationValue(ledger, record: GenerationRecord(value: 1, owner: [UInt8](repeating: 0xff, count: 32), nonce: nonce, dtime: 1)))
    }
}
