// The wallet's unshielded part: the outputs of its unshielded address, as `mod-unshielded` serves them. Ported from the
// web wallet's `src/sync/unshielded.ts`.
//
// Unshielded tokens (NIGHT and others) are plain outputs: a value, an owner address, a token type, the hash of the
// intent that made it and its number among that intent's outputs. There is no commitment, nullifier or tree, so there
// is nothing to scan and nothing to read privately: the wallet asks for the rows of its address, which is public on
// chain, and the server sees which address it asks for.
//
// - First read: every page of `outputs`. The first page's height is the height the rows are of. Then `changes` since
//   that height, for what changed while the pages were read.
// - Later reads: `changes` since the height the wallet is synced to. Each row replaces the wallet's copy of the same
//   intent hash and output number, which also drops a row the server gives twice in one pass. A row may add a spend to
//   an output; one that changes what made the output, or takes back or moves a spend, refuses the whole pass.
// - The topic (`unshielded.changes`, filtered by the address): a frame of the next height applies with no request: its
//   created rows are added, its spent rows marked. A frame that is not the next height, one whose message is incomplete
//   (`incompleteResponse`), or one that does not fit the rows held (an output created twice, a spend of an output not
//   held or already spent), applies nothing: `changes` is read.
// - Balances are the sums, by token type, of the rows with no spent height. An output used in a transfer this wallet
//   sent is marked with that transfer's hash until a row shows it spent: it stays in the balance and is left out of
//   what can be spent.
//
// A read is applied only when every page of it came, each was of the routes' shape and of the first page's height and
// hash, no row is above that height, and no row contradicts another; and it is saved before it counts:
// one that fails part way, or whose rows cannot be saved, leaves the rows, the height and the marks as they were, in
// memory and in storage. The state is the third member of the wallet's record (`WalletRecord.unshielded`), written with
// the same lock as the two halves' parts.

import Foundation
import UmbraClient

/// A row the wallet holds: the server's, and the wallet's own mark.
public struct UnshieldedOutput: Hashable, Sendable, Codable {
    public var row: UnshieldedRow
    /// The hash of a transfer this wallet sent that spends it, until a row shows it spent.
    public var sentIn: String?

    public init(row: UnshieldedRow, sentIn: String? = nil) {
        self.row = row
        self.sentIn = sentIn
    }
}

/// What the wallet stores of its unshielded outputs.
public struct UnshieldedStored: Hashable, Sendable, Codable {
    public static let currentFormat = 1
    public var format = UnshieldedStored.currentFormat
    /// The address the rows are of, as the server takes it: Bech32m text of the wallet's network.
    public var address: String
    /// The height the rows are synced to, and its block hash; nil before the first read.
    public var height: Int?
    public var hash: String?
    /// In creation order.
    public var outputs: [UnshieldedOutput] = []

    public init(address: String) {
        self.address = address
    }
}

/// What one read of the routes did.
public struct UnshieldedRead: Hashable, Sendable, Codable {
    /// `outputs`: every row, then the changes since; `changes`: the changes since the synced height.
    public let kind: String
    public let pages: Int
    /// Rows the answers held, and how many of them were new or differed from the wallet's copy.
    public let rows: Int
    public let changed: Int
    public let height: Int

    public init(kind: String, pages: Int, rows: Int, changed: Int, height: Int) {
        self.kind = kind
        self.pages = pages
        self.rows = rows
        self.changed = changed
        self.height = height
    }
}

/// A sync's read of the unshielded outputs: what the server answered, or why there is nothing.
public struct UnshieldedSummary: Hashable, Sendable, Codable {
    /// Whether the server serves `mod-unshielded`; nil when the read failed before that was known.
    public let served: Bool?
    public let read: UnshieldedRead?
    public let error: String?

    public init(served: Bool?, read: UnshieldedRead? = nil, error: String? = nil) {
        self.served = served
        self.read = read
        self.error = error
    }
}

/// What became of a frame's height for the unshielded rows (`UnshieldedWallet.applyFrame`).
public enum UnshieldedFrameOutcome: Sendable {
    case applied, alreadyHeld, gap, incomplete, outOfStep
}

public final class UnshieldedWallet {
    /// Settable, as the shielded and Dust halves' states are, for the app's transfer fixture in its UI tests.
    public var state: UnshieldedStored
    /// Whether the server serves the module: nil until a read was answered or refused `404`. Not stored.
    public internal(set) var served: Bool?
    /// Why the last read failed; nil when it passed, and when the server does not serve the module.
    public internal(set) var problem: String?
    /// The last read that passed, and when it ended (`toISOString`). Not stored.
    public internal(set) var lastRead: (read: UnshieldedRead, at: String)?
    /// The wallet's unshielded address as the server takes and gives it: Bech32m text of the wallet's network.
    public let address: String
    let stateFile: WalletStateFile
    /// Whether the state holds something the property list does not.
    private var unsaved = false

    init(address: String, stateFile: WalletStateFile) {
        self.address = address
        self.stateFile = stateFile
        state = UnshieldedStored(address: address)
    }

    /// Takes what an earlier session stored: a value of another format or another address counts as none.
    func load() {
        if let stored = stateFile.record.unshielded, stored.format == UnshieldedStored.currentFormat, stored.address == address {
            state = stored
        }
    }

    func save() throws {
        let next = state
        try stateFile.update { $0.unshielded = next }
        unsaved = false
    }

    /// Saves the height the frames moved the rows to, when there is one to save.
    func saveIfChanged() throws {
        if unsaved && state.height != nil { try save() }
    }

    /// Drops everything held in memory; the property list is the wallet's to delete.
    func reset() {
        state = UnshieldedStored(address: address)
        served = nil
        lastRead = nil
        problem = nil
        unsaved = false
    }

    /// The sum of the rows with no spent height, by token type, in the order the types first appear.
    public func balances() -> [(type: String, value: String)] {
        var out: [(type: String, value: String)] = []
        for o in state.outputs where o.row.spentHeight == nil {
            if let i = out.firstIndex(where: { $0.type == o.row.tokenType }) {
                out[i].value = addDecimal(out[i].value, o.row.value)
            } else {
                out.append((o.row.tokenType, o.row.value))
            }
        }
        return out
    }

    /// The outputs of `type` a transfer may spend: unspent, and not in a transfer this wallet already sent.
    public func spendable(type: String) -> [UnshieldedOutput] {
        state.outputs.filter { $0.row.tokenType == type && $0.row.spentHeight == nil && $0.sentIn == nil }
    }

    /// Each row replaces the wallet's copy of the same intent hash and output number, which keeps its mark; a row it did
    /// not hold is added, in creation order. Returns how many rows were new or differed.
    @discardableResult
    func apply(_ rows: [UnshieldedRow]) -> Int {
        var at: [String: Int] = [:]
        for (i, o) in state.outputs.enumerated() { at[o.row.key] = i }
        var changed = 0
        var added = false
        for row in rows {
            guard let index = at[row.key] else {
                at[row.key] = state.outputs.count
                state.outputs.append(UnshieldedOutput(row: row))
                changed += 1
                added = true
                continue
            }
            let held = state.outputs[index].row
            if held == row { continue }
            var next = row
            // A row a frame brought has no block time: a route's row never takes one away, nor whether the output
            // generates Dust.
            next.blockTime = row.blockTime ?? held.blockTime
            next.registeredForDustGeneration = row.registeredForDustGeneration ?? held.registeredForDustGeneration
            if next == held { continue }
            state.outputs[index].row = next
            changed += 1
        }
        // By the block and the transaction that created them; rows of one transaction stay in the order they came in.
        if added {
            state.outputs = state.outputs.enumerated().sorted { a, b in
                if a.element.row.height != b.element.row.height { return a.element.row.height < b.element.row.height }
                if a.element.row.txIndex != b.element.row.txIndex { return a.element.row.txIndex < b.element.row.txIndex }
                return a.offset < b.offset
            }.map(\.element)
        }
        if changed > 0 { unsaved = true }
        return changed
    }

    /// A frame of the topic at `height`, with the message of this wallet's address when the block changed something of
    /// it. Every subscriber gets one frame a committed height, so a frame with no message is a height with no change.
    ///
    /// - `applied`: the height follows the synced one; its created rows are added and its spent rows marked.
    /// - `alreadyHeld`: a height at or below the synced one.
    /// - `outOfStep`: nothing was read yet. `gap`: a height was missed, or the message does not fit the rows held: it
    ///   creates an output the wallet holds, or spends one it does not hold, one of another type or value, or one already
    ///   spent. `incomplete`: the message says its rows are not in it. For these three nothing is applied and the wallet
    ///   reads `changes`.
    func applyFrame(height: Int, hash: String?, message: UnshieldedChanges?) -> (outcome: UnshieldedFrameOutcome, changed: Int) {
        guard let held = state.height else { return (.outOfStep, 0) }
        if height <= held { return (.alreadyHeld, 0) }
        if height > held + 1 { return (.gap, 0) }
        if message?.incompleteResponse == true { return (.incomplete, 0) }
        var changed = 0
        if let message {
            let created = message.created.map { c in
                UnshieldedRow(intentHash: c.intentHash, outputNo: c.outputNo, tokenType: c.tokenType, value: c.value, height: height, txIndex: c.txIndex,
                              blockTime: c.blockTime, spentHeight: nil, spentTxIndex: nil, registeredForDustGeneration: c.registeredForDustGeneration)
            }
            var known: [String: UnshieldedRow] = [:]
            for o in state.outputs { known[o.row.key] = o.row }
            for row in created {
                // An output is created once: one the wallet holds, or one the message names twice, is not this block's.
                if known[row.key] != nil { return (.gap, 0) }
                known[row.key] = row
            }
            var spent: [UnshieldedRow] = []
            for s in message.spent {
                // The ledger took the spend, so the output exists unspent: the wallet's rows are behind, or the message
                // is not of this block.
                guard var output = known[s.key], output.tokenType == s.tokenType, output.value == s.value, output.spentHeight == nil else {
                    return (.gap, 0)
                }
                output.spentHeight = height
                output.spentTxIndex = s.txIndex
                known[s.key] = output
                spent.append(output)
            }
            // The created rows first: an output created and spent in one block is added, then marked.
            changed = apply(created) + apply(spent)
        }
        state.height = height
        state.hash = hash
        unsaved = true
        return (.applied, changed)
    }
}

/// The server gave the same cursor twice in one pass.
public struct UnshieldedPagesDoNotEnd: Error, CustomStringConvertible, Sendable {
    public var description: String { "the server gave the same cursor twice: the pages do not end" }
}

/// A pass that cannot be applied: a page that states another height or hash than the first, a row created or spent
/// above the pass's height, changes at a height below the one they were asked since, or a row that contradicts another
/// of the same output (`unshieldedConflict`).
public struct UnshieldedPassInvalid: Error, CustomStringConvertible, Sendable {
    public let reason: String
    public var description: String { "the pass cannot be applied: \(reason)" }
}

/// Why `next` cannot follow `held`, a row of the same output: what made an output (its token type, value, block and
/// transaction) never changes, and a spend is never taken back or moved. Nil when it can: the same row, or one that
/// adds the spend, the block time or whether it generates Dust.
func unshieldedConflict(_ held: UnshieldedRow, _ next: UnshieldedRow) -> String? {
    let output = "output \(held.outputNo) of intent \(held.intentHash.prefix(12))…"
    if held.tokenType != next.tokenType || held.value != next.value || held.height != next.height || held.txIndex != next.txIndex {
        return "\(output) is given with another type, value or creation than before"
    }
    if let spent = held.spentHeight, next.spentHeight != spent || next.spentTxIndex != held.spentTxIndex {
        return "\(output), spent at \(spent), is given \(next.spentHeight.map { "spent at \($0)" } ?? "unspent")"
    }
    return nil
}

/// The first contradiction among `rows`, taken in order after `held` (the rows the wallet holds, or none); nil when
/// every row fits those before it.
func unshieldedConflict(in rows: [UnshieldedRow], after held: [UnshieldedRow]) -> String? {
    var known: [String: UnshieldedRow] = [:]
    for row in held { known[row.key] = row }
    for row in rows {
        if let before = known[row.key], let reason = unshieldedConflict(before, row) { return reason }
        known[row.key] = row
    }
    return nil
}

/// Every page of a pass, from the first to the one with no cursor, each asked for at the longest the server gives: each
/// of the first page's height and hash, with no row created or spent above it.
private func everyPage(_ page: (String?, Int) async throws -> UnshieldedPage) async throws -> (height: Int, hash: String, rows: [UnshieldedRow], pages: Int) {
    let first = try await page(nil, unshieldedPageLimit)
    var rows = first.outputs
    var seen: Set<String> = []
    var pages = 1
    var cursor = first.nextCursor
    while let next = cursor {
        if !seen.insert(next).inserted { throw UnshieldedPagesDoNotEnd() }
        let answer = try await page(next, unshieldedPageLimit)
        // The cursor carries the first page's height: every later page is read at it and states it.
        guard answer.height == first.height, answer.hash == first.hash else {
            throw UnshieldedPassInvalid(reason: "page \(pages + 1) is of height \(answer.height), the first of height \(first.height)")
        }
        rows += answer.outputs
        cursor = answer.nextCursor
        pages += 1
    }
    if let above = rows.first(where: { $0.height > first.height || ($0.spentHeight ?? 0) > first.height }) {
        throw UnshieldedPassInvalid(reason: "a row created at height \(above.height)"
            + "\(above.spentHeight.map { ", spent at \($0)" } ?? "") in a pass of height \(first.height)")
    }
    return (first.height, first.hash, rows, pages)
}

/// One read of the routes: every page of `outputs` and the changes since for a wallet that holds nothing, the changes
/// since the synced height otherwise. Nothing is kept of a read that fails part way, or whose rows cannot be saved. A
/// wallet synced above the server's committed height (`since-above-height`: another server behind the same address)
/// keeps its rows and throws `SinceAhead`.
func readUnshielded(_ client: UnshieldedClient, _ wallet: UnshieldedWallet) async throws -> UnshieldedRead {
    let address = wallet.address
    let read: UnshieldedRead
    let before = wallet.state
    if let since = wallet.state.height {
        let got = try await everyPage { try await client.changes(address: address, since: since, cursor: $0, limit: $1) }
        guard got.height >= since else { throw UnshieldedPassInvalid(reason: "changes since \(since) at height \(got.height)") }
        if let reason = unshieldedConflict(in: got.rows, after: wallet.state.outputs.map(\.row)) { throw UnshieldedPassInvalid(reason: reason) }
        let changed = wallet.apply(got.rows)
        if got.height >= (wallet.state.height ?? 0) {
            wallet.state.height = got.height
            wallet.state.hash = got.hash
        }
        read = UnshieldedRead(kind: "changes", pages: got.pages, rows: got.rows.count, changed: changed, height: got.height)
    } else {
        let all = try await everyPage { try await client.outputs(address: address, cursor: $0, limit: $1) }
        let after = try await everyPage { try await client.changes(address: address, since: all.height, cursor: $0, limit: $1) }
        guard after.height >= all.height else { throw UnshieldedPassInvalid(reason: "changes since \(all.height) at height \(after.height)") }
        if let reason = unshieldedConflict(in: all.rows + after.rows, after: []) { throw UnshieldedPassInvalid(reason: reason) }
        // The rows of a first read are the wallet's rows: marks of an earlier state are kept by their key.
        var marks: [String: String] = [:]
        for o in wallet.state.outputs { if let mark = o.sentIn { marks[o.row.key] = mark } }
        wallet.state.outputs = []
        let changed = wallet.apply(all.rows) + wallet.apply(after.rows)
        for i in wallet.state.outputs.indices {
            if let mark = marks[wallet.state.outputs[i].row.key] { wallet.state.outputs[i].sentIn = mark }
        }
        wallet.state.height = after.height
        wallet.state.hash = after.hash
        read = UnshieldedRead(kind: "outputs", pages: all.pages + after.pages, rows: all.rows.count + after.rows.count, changed: changed,
                              height: after.height)
    }
    do {
        try wallet.save()
    } catch {
        wallet.state = before
        throw error
    }
    wallet.lastRead = (read, isoNow())
    return read
}

/// Whether `o` is unspent NIGHT that lacks its block time or does not say whether it generates Dust: a topic's message
/// carries no block time, a row stored before the wallet kept the flag has none, and the changes since the synced
/// height do not give such rows again.
func lacksNightFields(_ o: UnshieldedOutput) -> Bool {
    o.row.tokenType == nightTokenType && o.row.spentHeight == nil && (o.row.blockTime == nil || o.row.registeredForDustGeneration == nil)
}

/// The unspent NIGHT rows the wallet holds without a block time or the flag (`lacksNightFields`), filled from `changes`
/// above the height before `lowest` (every output, from `outputs`, when that is 0), every page; only those two fields
/// are taken, and the rows are saved. Returns how many rows it filled. The web wallet's `readBlockTimes` (spec 00105,
/// Decisions 10 and 11). A read that fails, or a save that fails, keeps nothing.
func fillNightRows(_ client: UnshieldedClient, _ wallet: UnshieldedWallet, lowest: Int) async throws -> Int {
    guard wallet.state.outputs.contains(where: lacksNightFields) else { return 0 }
    let address = wallet.address
    let got = try await everyPage { cursor, limit in
        lowest <= 0 ? try await client.outputs(address: address, cursor: cursor, limit: limit)
            : try await client.changes(address: address, since: lowest - 1, cursor: cursor, limit: limit)
    }
    var given: [String: UnshieldedRow] = [:]
    for row in got.rows { given[row.key] = row }
    let before = wallet.state
    var filled = 0
    for i in wallet.state.outputs.indices where lacksNightFields(wallet.state.outputs[i]) {
        guard let row = given[wallet.state.outputs[i].row.key] else { continue }
        var next = wallet.state.outputs[i].row
        next.blockTime = next.blockTime ?? row.blockTime
        next.registeredForDustGeneration = next.registeredForDustGeneration ?? row.registeredForDustGeneration
        if next == wallet.state.outputs[i].row { continue }
        wallet.state.outputs[i].row = next
        filled += 1
    }
    if filled > 0 {
        do {
            try wallet.save()
        } catch {
            wallet.state = before
            throw error
        }
    }
    return filled
}

/// The block time and the flag of the NIGHT rows a dApp's transaction counts toward a fee allowance, where the wallet
/// lacks them, read before the draft (spec 00105, Decisions 10 and 11; the web wallet's `draftBalance`, which reads them
/// for the inputs its transaction registers). `counted` tells whether the library's draft counts any row of a set (their
/// keys; `countsNightOf`): nothing is read when it counts none of the rows that lack a field. Otherwise they are read
/// from `changes` above the height before the lowest row it counts (`fillNightRows`), found by halving the rows in height
/// order. A read that fails, or cannot be saved, keeps nothing and refuses `InternalError`, in the web wallet's words:
/// the creation time when a counted row lacks its block time, else whether its NIGHT generates Dust.
func readNightFields(_ client: UnshieldedClient, _ wallet: UnshieldedWallet,
                     counted: (Set<String>) -> Bool) async -> (changed: Bool, refusal: ConnectorError?) {
    let lacking = wallet.state.outputs.filter(lacksNightFields).sorted { $0.row.height < $1.row.height }
    func keys(_ rows: ArraySlice<UnshieldedOutput>) -> Set<String> { Set(rows.map(\.row.key)) }
    if lacking.isEmpty || !counted(keys(lacking[...])) { return (false, nil) }
    // The shortest run from the lowest that holds a counted row ends at the lowest counted row.
    var low = 0
    var high = lacking.count - 1
    while low < high {
        let middle = (low + high) / 2
        if counted(keys(lacking[...middle])) { high = middle } else { low = middle + 1 }
    }
    let failure: Error
    do {
        return (try await fillNightRows(client, wallet, lowest: lacking[low].row.height) > 0, nil)
    } catch {
        failure = error
    }
    // The web wallet names an error by its class; whatever the failure's text holds, the page is never told the address.
    let described: String
    switch failure {
    case let e as UnshieldedNotServed: described = "NotServed: \(e.description)"
    case let e as SinceAhead: described = "SinceAhead: \(e.description)"
    default: described = describeError(failure)
    }
    let reason = described.replacingOccurrences(of: wallet.address, with: "…")
    let timeless = lacking.filter { $0.row.blockTime == nil }
    if !timeless.isEmpty && counted(keys(timeless[...])) {
        return (false, ConnectorError(.internalError, "the creation time of this wallet's NIGHT the transaction registers could not be read: \(reason)"))
    }
    return (false, ConnectorError(.internalError, "whether this wallet's NIGHT the transaction registers already generates Dust could not be read: \(reason)"))
}
