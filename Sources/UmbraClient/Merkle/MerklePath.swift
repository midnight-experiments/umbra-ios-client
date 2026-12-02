// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The wallet's half of the Merkle library: a position's path, from what layout C′ serves, with no hash but the one
// given. Ported from UmbraDB's `src/private-sync/merkle/path.ts`.
//
// A path is the leaf and 32 siblings, each with a direction bit: the sibling at level l is the root of the 2^l
// positions next to the path's node there (the neighbouring leaf at level 0), and `goesLeft[l]` says the path's node is
// the left child (bit l of the position is 0). Hashing the leaf up through the siblings gives the root.
//
// - The lower 8 siblings come from the position's group record (256 values, zero where a position is not filled),
//   hashed with the tree's size, which says which positions are filled.
// - The upper 24 come from the groups' roots: the full groups' roots (the public file), the open group's root
//   (`openRoot`) where the open group is, and 0 for an empty subtree.
// - The root is checked against the root the server published for that height.
//
// In the two commitment trees a sibling to the left of the path is a subtree of full groups, whose root never changes:
// `UpperMemo` keeps those between calls. A memo belongs to one such tree of one chain and era, named when it is made
// (`TreeId`). In the generation tree a full group's root changes when one of its leaves is rewritten: that tree takes
// no memo. A memo keeps only the nodes of a path (or root) that led to the expected root.

/// What the server publishes for a height, besides a group's record.
public struct GroupRoots: Sendable {
    /// The tree's size: its first free position.
    public let size: Int
    /// The full groups' roots, 32 bytes each: at least ⌊size / 256⌋ of them (more are not read).
    public let closedRoots: [UInt8]
    /// The root of the group still filling, group ⌊size / 256⌋ (zero when the size is a multiple of 256).
    public let openRoot: [UInt8]

    public init(size: Int, closedRoots: [UInt8], openRoot: [UInt8]) {
        self.size = size
        self.closedRoots = closedRoots
        self.openRoot = openRoot
    }
}

/// A position's path.
public struct MerklePath: Hashable, Sendable {
    public let position: Int
    /// The position's leaf (the leaf of its stored value).
    public let leaf: [UInt8]
    /// The 32 siblings, from the leaf's level up.
    public let siblings: [[UInt8]]
    /// `goesLeft[l]`: the path's node at level l is a left child (bit l of the position is 0).
    public let goesLeft: [Bool]
    /// The root the path leads to.
    public let root: [UInt8]
}

/// The tree a call is for, as a wallet tells its trees apart.
public struct TreeId: Hashable, Sendable {
    /// A name for the tree, its chain and its era, compared as given.
    public let name: String
    /// The tree's leaves are rewritten in place (the generation tree), so its full groups' roots change: it takes no
    /// memo.
    public let inPlace: Bool

    public init(name: String, inPlace: Bool = false) {
        self.name = name
        self.inPlace = inPlace
    }

    /// The Zswap commitment tree of the chain of `genesis`, as the web wallet names it: `<genesis>/zswap-commitments`.
    public static func zswapCommitments(genesis: String) -> TreeId {
        TreeId(name: "\(genesis)/zswap-commitments")
    }

    /// The Dust commitment tree of an era: `<genesis>/era-<first height>/dust-commitments`.
    public static func dustCommitments(genesis: String, eraFirstHeight: Int) -> TreeId {
        TreeId(name: "\(genesis)/era-\(eraFirstHeight)/dust-commitments")
    }

    /// The Dust generation tree of an era, whose leaves change in place: `<genesis>/era-<first height>/dust-generations`.
    public static func dustGenerations(genesis: String, eraFirstHeight: Int) -> TreeId {
        TreeId(name: "\(genesis)/era-\(eraFirstHeight)/dust-generations", inPlace: true)
    }
}

/// What a call of the wallet's half takes besides the roots.
public struct PathOptions {
    /// The root the path, the siblings or the groups' roots must lead to: the root published for the height.
    public var expectedRoot: [UInt8]?
    /// Nodes kept from earlier calls for this tree; needs `tree`.
    public var memo: UpperMemo?
    /// The tree this call is for: needed with a memo, which must be this tree's.
    public var tree: TreeId?

    public init(expectedRoot: [UInt8]? = nil, memo: UpperMemo? = nil, tree: TreeId? = nil) {
        self.expectedRoot = expectedRoot
        self.memo = memo
        self.tree = tree
    }
}

/// Roots of subtrees of full groups of one append-only tree (the Zswap or the Dust commitment tree) of one chain and
/// era, by level and index, kept between calls.
public final class UpperMemo {
    /// The name of the tree it belongs to.
    public let tree: String
    fileprivate var kept: [String: [UInt8]] = [:]

    public init(tree: TreeId) throws {
        if tree.name.isEmpty { throw Failure("a memo's tree needs a name") }
        if tree.inPlace { throw Failure("the tree \(tree.name) changes its leaves in place, so its full groups' roots change: it takes no memo") }
        self.tree = tree.name
    }

    /// How many nodes it keeps.
    public var size: Int { kept.count }

    /// The subtrees it keeps, as `level:index` (level 1 is two groups).
    public var keys: [String] { Array(kept.keys) }
}

/// A memo's nodes, read by a call, and what the call hashed that a memo keeps, added once the call is checked.
private final class Kept {
    let memo: UpperMemo
    var added: [String: [UInt8]] = [:]
    init(memo: UpperMemo) { self.memo = memo }
}

private func keptFor(_ options: PathOptions) throws -> Kept? {
    guard let memo = options.memo else { return nil }
    guard let tree = options.tree else { throw Failure("a memo is used with the tree it belongs to: name the tree (this memo is \(memo.tree)'s)") }
    if tree.inPlace { throw Failure("the tree \(tree.name) changes its leaves in place, so its full groups' roots change: it takes no memo") }
    if tree.name != memo.tree { throw Failure("this memo belongs to the tree \(memo.tree), not \(tree.name)") }
    return Kept(memo: memo)
}

private func keep(_ kept: Kept?, _ options: PathOptions) {
    guard let kept, options.expectedRoot != nil else { return }
    for (key, node) in kept.added { kept.memo.kept[key] = node }
}

private let zero = [UInt8](repeating: 0, count: nodeBytes)

/// The direction bits of `position`: true where the path's node is a left child.
public func directions(_ position: Int) throws -> [Bool] {
    try checkIndex("position", position, treeCapacity)
    return (0..<treeDepth).map { (position >> $0) & 1 == 0 }
}

/// The root `leaf` at `position` leads to through `siblings` (32 of them, leaf level first).
public func rootFromPath(_ hash: TreeHash, leaf: [UInt8], position: Int, siblings: [[UInt8]]) throws -> [UInt8] {
    try checkNode("a leaf", leaf)
    if siblings.count != treeDepth { throw RangeError("a path has \(treeDepth) siblings, not \(siblings.count)") }
    let left = try directions(position)
    var node = leaf
    for l in 0..<treeDepth {
        let sibling = siblings[l]
        try checkNode("sibling \(l)", sibling)
        node = left[l] ? try hash.node(node, sibling) : try hash.node(sibling, node)
    }
    return node
}

/// The levels of a group from its record, `filled` of its positions filled: level 0 its 256 leaves (zero where not
/// filled), level 8 its root. `filled` leaves and at most 255 node hashes.
public func groupLevels(_ hash: TreeHash, record: [UInt8], filled: Int) throws -> [[[UInt8]]] {
    if record.count != merkleGroupRecordBytes { throw RangeError("a group record has \(merkleGroupRecordBytes) bytes, not \(record.count)") }
    if filled < 0 || filled > groupSize { throw RangeError("a group holds 0 to \(groupSize) positions, not \(filled)") }
    var levels: [[[UInt8]]] = [
        try (0..<groupSize).map { s in s < filled ? try hash.leaf(Array(record[(s * nodeBytes)..<((s + 1) * nodeBytes)])) : zeroNode() },
    ]
    for l in 1...groupDepth {
        let below = levels[l - 1]
        let width = 1 << l
        levels.append(try (0..<(below.count / 2)).map { j in j * width >= filled ? zeroNode() : try hash.node(below[2 * j], below[2 * j + 1]) })
    }
    return levels
}

/// The root of a group from its record, `filled` of its positions filled (an empty group's root is zero).
public func groupRootOf(_ hash: TreeHash, record: [UInt8], filled: Int) throws -> [UInt8] {
    try groupLevels(hash, record: record, filled: filled)[groupDepth][0]
}

/// The lower 8 siblings of slot `slot`, from its group's levels.
public func siblingsInGroup(_ levels: [[[UInt8]]], slot: Int) throws -> [[UInt8]] {
    try checkIndex("slot", slot, groupSize)
    if levels.count != groupDepth + 1 { throw RangeError("a group has \(groupDepth + 1) levels, not \(levels.count)") }
    return (0..<groupDepth).map { l in levels[l][(slot >> l) ^ 1] }
}

/// The lower 8 siblings of slot `slot` of a group from its record, `filled` of its positions filled, and its root.
public func lowerSiblings(_ hash: TreeHash, record: [UInt8], slot: Int, filled: Int) throws -> (siblings: [[UInt8]], root: [UInt8]) {
    try checkIndex("slot", slot, groupSize)
    let levels = try groupLevels(hash, record: record, filled: filled)
    return (try siblingsInGroup(levels, slot: slot), levels[groupDepth][0])
}

/// Group `g`'s root in `roots`: a full group's from the file, or the open root.
private func groupRootAt(_ roots: GroupRoots, _ g: Int) -> [UInt8] {
    g < roots.size / groupSize ? Array(roots.closedRoots[(g * nodeBytes)..<((g + 1) * nodeBytes)]) : roots.openRoot
}

private func checkRoots(_ roots: GroupRoots) throws {
    if roots.size < 0 || roots.size > treeCapacity { throw RangeError("a tree's size \(roots.size) is out of range") }
    let full = roots.size / groupSize
    if roots.closedRoots.count % nodeBytes != 0 || roots.closedRoots.count < full * nodeBytes {
        throw RangeError("a tree of \(roots.size) positions needs \(full) full groups' roots; \(roots.closedRoots.count) bytes were given")
    }
    try checkNode("the open root", roots.openRoot)
    if roots.size % groupSize == 0 && roots.openRoot != zero { throw Failure("a tree with no open group has a non-zero open root") }
}

/// The root of the subtree at upper level `u`, index `s` (groups s·2^u to (s + 1)·2^u − 1). A subtree of full groups
/// only is read from the memo's nodes, or hashed and set aside for it.
private func upperNode(_ hash: TreeHash, _ roots: GroupRoots, _ u: Int, _ s: Int, _ kept: Kept?) throws -> [UInt8] {
    let first = s << u
    if first * groupSize >= roots.size { return zero }
    if u == 0 { return groupRootAt(roots, s) }
    let closed = (first + (1 << u)) * groupSize <= roots.size
    let key = "\(u):\(s)"
    if closed, let node = kept?.memo.kept[key] { return node }
    let node = try hash.node(try upperNode(hash, roots, u - 1, 2 * s, kept), try upperNode(hash, roots, u - 1, 2 * s + 1, kept))
    if closed { kept?.added[key] = node }
    return node
}

private func upperOf(_ hash: TreeHash, _ roots: GroupRoots, _ group: Int, _ kept: Kept?) throws -> [[UInt8]] {
    try (0..<upperDepth).map { u in try upperNode(hash, roots, u, (group >> u) ^ 1, kept) }
}

/// The upper 24 siblings of group `group` (levels 8 to 31 of its positions' paths), from the groups' roots. With
/// `expectedRoot`, the group's root hashed up through them must lead to it.
public func upperSiblings(_ hash: TreeHash, roots: GroupRoots, group: Int, options: PathOptions = PathOptions()) throws -> [[UInt8]] {
    try checkRoots(roots)
    try checkIndex("group", group, Swift.max(1, (roots.size + groupSize - 1) / groupSize))
    let kept = try keptFor(options)
    let siblings = try upperOf(hash, roots, group, kept)
    if let expected = options.expectedRoot {
        // An empty tree's root is zero; any other is the group's root hashed up through its siblings.
        var node = groupRootAt(roots, group)
        if roots.size > 0 {
            for u in 0..<upperDepth {
                node = (group >> u) & 1 == 0 ? try hash.node(node, siblings[u]) : try hash.node(siblings[u], node)
            }
        }
        if node != expected { throw Failure("group \(group)'s upper siblings do not lead to the expected root") }
    }
    keep(kept, options)
    return siblings
}

/// The tree's root from the groups' roots alone (zero for an empty tree), checked against `expectedRoot` if given.
public func rootFromGroups(_ hash: TreeHash, roots: GroupRoots, options: PathOptions = PathOptions()) throws -> [UInt8] {
    try checkRoots(roots)
    let kept = try keptFor(options)
    let root = try upperNode(hash, roots, upperDepth, 0, kept)
    if let expected = options.expectedRoot, root != expected { throw Failure("the groups' roots do not lead to the expected root") }
    keep(kept, options)
    return root
}

/// The path of `position`, from its group's record and the groups' roots. Refuses a record that does not hash to its
/// group's published root, and, when `expectedRoot` is given, a path that does not lead to it.
public func merklePath(_ hash: TreeHash, roots: GroupRoots, position: Int, record: [UInt8], options: PathOptions = PathOptions()) throws -> MerklePath {
    try checkRoots(roots)
    try checkIndex("position", position, roots.size)
    let kept = try keptFor(options)
    let group = position / groupSize
    let slot = position % groupSize
    let filled = Swift.min(groupSize, roots.size - group * groupSize)
    let lower = try lowerSiblings(hash, record: record, slot: slot, filled: filled)
    if lower.root != groupRootAt(roots, group) { throw Failure("group \(group)'s record does not hash to its published root") }
    let siblings = lower.siblings + (try upperOf(hash, roots, group, kept))
    let leaf = try hash.leaf(Array(record[(slot * nodeBytes)..<((slot + 1) * nodeBytes)]))
    let root = try rootFromPath(hash, leaf: leaf, position: position, siblings: siblings)
    if let expected = options.expectedRoot, root != expected {
        throw Failure("the path of position \(position) does not lead to the expected root")
    }
    keep(kept, options)
    return MerklePath(position: position, leaf: leaf, siblings: siblings, goesLeft: try directions(position), root: root)
}
