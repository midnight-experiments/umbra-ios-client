// The transfers a wallet sent, in public values, kept with its data, and what becomes of their coins afterwards: the web
// wallet's `SentTransfer` record, the marking in `submitSend` and `#settleSent` (`src/wallet.ts`, `umbra-web-client`
// 3ba6dfb), ported.
//
// - **The record** (`SentTransfer`): the transaction's hash, when it was sent, its kind (`unshielded`, or absent for a
//   shielded transfer: the records kept before unshielded transfers existed read as shielded), the token, the amount
//   and the recipient, the fee and the Dust chains that paid it, until when the chain takes it (`goodUntil`), the node's
//   verdict (`submitted`, `in block`, `finalized`, `refused`, or `unknown` when the node did not say), the blocks that
//   took it with the times from the submission, and the reason of a failure. A transaction built for a dApp and handed
//   back to its page unsubmitted (spec 00099, Part 4) is kept too, with the page's origin (`dapp`) and the verdict
//   `returned` until the page has the wallet submit it: a transfer the page asked for (`makeTransfer`), or the fee of
//   the page's own transaction (kind `fee`, which spends Dust chains and no coin). Beside the web wallet's fields it keeps
//   the coins it spends (their positions) or, for an unshielded transfer, its outputs (as the web wallet keeps them),
//   the change, which Details shows, and what settling found (`settled`). The records are JSON at
//   `<wallet prefix>/transfers.json` (the web wallet's `<prefix>/transfers`), so Logout, which deletes everything under
//   `wallet/<wallet identifier>/`, deletes them with the rest. A record kept when a fee took one chain (`feeChain`) is
//   read as a list of one (spec 00105, F1).
// - **Marking** (`markSent`): the coins, the unshielded outputs and the Dust chains a transfer spends carry its hash
//   (`sentIn`) from the moment the node takes it (its first status), so they are not offered again; a refusal or a
//   drop takes the mark off. The marks are saved with what they mark, so they survive a restart.
// - **Settling** (`settleSent`): a coin or an output a transfer marked is unmarked once it is seen spent (it then shows
//   spent; the change is a coin or an output of the wallet's that the same read found); when the transfer is past
//   `goodUntil`, every coin, output and chain it marked is unmarked, spent or not: a transfer that never reached a block
//   frees them, and its record says so. At the end of every sync that passed every mark is looked at; after a read of
//   the unshielded routes and after a frame of their topic, the outputs' alone (`SettleScope.unshielded`), as the web
//   wallet's `#settleSent("unshielded")`.
//
// Nothing here is secret: a hash, positions, outputs, amounts, an address; the transaction itself is not kept.

import Foundation
import UmbraClient

/// What the node said of a transfer: the web wallet's `SentTransfer.status`.
public enum SentStatus: String, Codable, Sendable {
    case submitted
    case inBlock = "in block"
    case finalized
    case refused
    case unknown
    /// Built for a dApp and handed back to its page, not submitted by the wallet.
    case returned
}

/// A block that took a transfer.
public struct SentBlock: Codable, Equatable, Sendable {
    public let hash: String
    public let height: Int

    public init(hash: String, height: Int) {
        self.hash = hash
        self.height = height
    }
}

/// A transfer this wallet sent, in public values: kept with the wallet's data.
public struct SentTransfer: Codable, Equatable, Sendable {
    /// The transaction's hash (`transactionHash`), hex.
    public let hash: String
    /// When it was submitted, as `toISOString` writes it.
    public let at: String
    /// `unshielded` for a transfer of unshielded outputs; nil for a shielded one, as the web wallet writes it (a record
    /// kept before unshielded transfers existed has none, and reads as shielded); `fee` for the fee of a dApp's
    /// transaction.
    public let kind: String?
    /// The token type, hex.
    public let type: String
    /// Base units, decimal.
    public let amount: String
    public let to: String
    /// Specks, decimal.
    public let fee: String
    /// The Dust chains that paid the fee, by generation index, in the order the draft took them. A record stored when a
    /// fee took one chain (`feeChain`) reads as a list of one.
    public let feeChains: [Int]?
    /// Until when the chain takes it (its Dust spend's limit, and for an unshielded transfer its intent's time to live
    /// if that is earlier): after that, the coins and outputs it did not spend are free again.
    public let goodUntil: String
    public var status: SentStatus
    public var inBlock: SentBlock?
    public var finalized: SentBlock?
    public var toInBlockMs: Double?
    public var toFinalizedMs: Double?
    public var error: String?
    /// The positions of the coins it spends; none for an unshielded transfer.
    public let positions: [Int]
    /// The unshielded outputs it spends, each "intent hash/output number" (`UnshieldedRow.key`); nil for a shielded
    /// transfer.
    public let outputs: [String]?
    /// Base units back to the wallet; nil when the coins or outputs held the amount exactly.
    public let change: String?
    /// What settling found: `spent`, once every coin or output it marked was seen spent; `expired`, when the chain could
    /// no longer take it and the coins or outputs it marked were freed. Nil until then.
    public var settled: String?
    /// The origin of the dApp's page it was built for; nil for a transfer from the Send sheet.
    public var dapp: String?

    public init(hash: String, at: String, kind: String? = nil, type: String, amount: String, to: String, fee: String, feeChains: [Int]?,
                goodUntil: String, status: SentStatus, positions: [Int], outputs: [String]? = nil, change: String?) {
        self.hash = hash
        self.at = at
        self.kind = kind
        self.type = type
        self.amount = amount
        self.to = to
        self.fee = fee
        self.feeChains = feeChains
        self.goodUntil = goodUntil
        self.status = status
        self.positions = positions
        self.outputs = outputs
        self.change = change
    }

    /// The height of the block that holds it, finalized or not.
    public var height: Int? { finalized?.height ?? inBlock?.height }

    /// Whether it spends unshielded outputs: its token is an unshielded token.
    public var isUnshielded: Bool { kind == "unshielded" }

    /// Whether it is the fee of a dApp's transaction: it spends Dust chains alone.
    public var isFee: Bool { kind == "fee" }

    /// A record as stored: its fee's chains in `feeChains`, or, kept when a fee took one chain, that one in `feeChain`.
    private enum Stored: String, CodingKey { case feeChain }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hash = try c.decode(String.self, forKey: .hash)
        at = try c.decode(String.self, forKey: .at)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        type = try c.decode(String.self, forKey: .type)
        amount = try c.decode(String.self, forKey: .amount)
        to = try c.decode(String.self, forKey: .to)
        fee = try c.decode(String.self, forKey: .fee)
        feeChains = try c.decodeIfPresent([Int].self, forKey: .feeChains)
            ?? decoder.container(keyedBy: Stored.self).decodeIfPresent(Int.self, forKey: .feeChain).map { [$0] }
        goodUntil = try c.decode(String.self, forKey: .goodUntil)
        status = try c.decode(SentStatus.self, forKey: .status)
        inBlock = try c.decodeIfPresent(SentBlock.self, forKey: .inBlock)
        finalized = try c.decodeIfPresent(SentBlock.self, forKey: .finalized)
        toInBlockMs = try c.decodeIfPresent(Double.self, forKey: .toInBlockMs)
        toFinalizedMs = try c.decodeIfPresent(Double.self, forKey: .toFinalizedMs)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        positions = try c.decode([Int].self, forKey: .positions)
        outputs = try c.decodeIfPresent([String].self, forKey: .outputs)
        change = try c.decodeIfPresent(String.self, forKey: .change)
        settled = try c.decodeIfPresent(String.self, forKey: .settled)
        dapp = try c.decodeIfPresent(String.self, forKey: .dapp)
    }
}

extension SentTransfer {
    /// As the web wallet's view writes a record: its keys in the order the record is built, absent fields left out.
    public var json: JSONValue {
        func block(_ b: SentBlock) -> JSONValue { .object([("hash", .string(b.hash)), ("height", .number(JSONNumber(b.height)))]) }
        var m: [(String, JSONValue)] = [("hash", .string(hash)), ("at", .string(at))]
        if let kind { m.append(("kind", .string(kind))) }
        m += [("type", .string(type)), ("amount", .string(amount)), ("to", .string(to)), ("fee", .string(fee))]
        if let feeChains { m.append(("feeChains", .array(feeChains.map { .number(JSONNumber($0)) }))) }
        m += [("goodUntil", .string(goodUntil)), ("status", .string(status.rawValue))]
        if let inBlock { m.append(("inBlock", block(inBlock))) }
        if let finalized { m.append(("finalized", block(finalized))) }
        if let toInBlockMs { m.append(("toInBlockMs", .number(JSONNumber(toInBlockMs)))) }
        if let toFinalizedMs { m.append(("toFinalizedMs", .number(JSONNumber(toFinalizedMs)))) }
        if let error { m.append(("error", .string(error))) }
        m.append(("positions", .array(positions.map { .number(JSONNumber($0)) })))
        if let outputs { m.append(("outputs", .array(outputs.map(JSONValue.string)))) }
        m.append(("change", change.map(JSONValue.string) ?? .null))
        if let settled { m.append(("settled", .string(settled))) }
        if let dapp { m.append(("dapp", .string(dapp))) }
        return .object(m)
    }
}

/// The storage key of a wallet's records, under its prefix.
func transfersKey(_ prefix: String) -> String { "\(prefix)/transfers.json" }

/// The records a wallet stored under `prefix`, oldest first; none when there is no file.
func loadTransfers(_ storage: Storage, prefix: String) throws -> [SentTransfer] {
    guard let data = try storage.read(transfersKey(prefix)) else { return [] }
    return try JSONDecoder().decode([SentTransfer].self, from: data)
}

extension Wallet {
    /// Keeps `transfer`: a new record is added at the end, one with the same hash replaced, keeping what `settleSent`
    /// found for it (a record is kept before its submission ends, while a sync may settle it). Written at once; when the
    /// write fails, the records in memory stay as they were.
    public func record(_ transfer: SentTransfer) throws {
        var next = transfers
        if let i = next.firstIndex(where: { $0.hash == transfer.hash }) {
            var replacing = transfer
            replacing.settled = replacing.settled ?? next[i].settled
            next[i] = replacing
        } else {
            next.append(transfer)
        }
        try saveTransfers(next)
        transfers = next
    }

    func saveTransfers(_ records: [SentTransfer]? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try shielded.storage.write(transfersKey(storagePrefix), try encoder.encode(records ?? transfers))
    }

    /// Writes both halves, and the unshielded rows once read, as they are held in memory, as a sync that passed leaves
    /// them (the app's transfer fixture, in its UI tests, writes its made-up chain this way).
    public func saveHalves() throws {
        try shielded.save()
        try dust?.save()
        if let half = unshielded, half.state.height != nil { try half.save() }
    }

    /// Marks the coins at `positions`, the unshielded outputs named in `outputs` ("intent hash/output number") and each
    /// Dust chain in `chains` (by generation index) as spent by the transfer `hash`, or, with `hash` nil, takes the marks
    /// off them: the web wallet's `mark` in `submitSend`. Both halves are saved, and the unshielded rows when the
    /// transfer spends some (`unshieldedChanged`). The marks are made in memory first, and stay there when a save fails.
    public func markSent(_ hash: String?, positions: [Int], outputs: [String] = [], chains: [Int]) throws {
        for i in shielded.state.coins.indices where positions.contains(shielded.state.coins[i].position) {
            shielded.state.coins[i].sentIn = hash
        }
        if let half = unshielded, !outputs.isEmpty {
            for i in half.state.outputs.indices where outputs.contains(half.state.outputs[i].row.key) { half.state.outputs[i].sentIn = hash }
        }
        if let dust {
            for i in dust.state.chains.indices where chains.contains(dust.state.chains[i].index) { dust.state.chains[i].sentIn = hash }
        }
        try shielded.save()
        try dust?.save()
        if !outputs.isEmpty { try unshieldedChanged() }
    }

    /// A coin or an output a transfer marked is unmarked once it is seen spent; once the chain can no longer take the
    /// transfer (`now` past its `goodUntil`, milliseconds since 1970), every coin, output and Dust chain it marked is
    /// unmarked. The web wallet's `#settleSent`; the records say what was found (`settled`). `scope`: the coins and the
    /// chains, after a sync; the unshielded outputs, after a read of their routes or a frame of their topic (the coins
    /// and the chains are a sync's, which may be running). A sync settles before it reads the unshielded routes, on rows
    /// that may be older than a transfer's limit: an unshielded transfer's outputs, and what its record says, are
    /// settled after a read alone. Returns whether anything changed.
    @discardableResult
    public func settleSent(now: Int64 = currentMilliseconds(), scope: SettleScope = .all) throws -> Bool {
        let all = scope == .all
        var changed = false
        var outputsChanged = false
        var recordsChanged = false
        for r in transfers.indices {
            let hash = transfers[r].hash
            let coins = all ? shielded.state.coins.indices.filter { shielded.state.coins[$0].sentIn == hash } : []
            let chains = all ? dust?.state.chains.indices.filter { dust!.state.chains[$0].sentIn == hash } ?? [] : []
            let outputs = all ? [] : unshielded?.state.outputs.indices.filter { unshielded!.state.outputs[$0].sentIn == hash } ?? []
            if coins.isEmpty && chains.isEmpty && outputs.isEmpty { continue }
            let expired = (try? millisecondsOf(iso: transfers[r].goodUntil)).map { now > $0 } ?? false
            var allSpent = true
            for i in coins {
                if shielded.state.coins[i].isSpent || expired {
                    shielded.state.coins[i].sentIn = nil
                    changed = true
                }
                if !shielded.state.coins[i].isSpent { allSpent = false }
            }
            if let half = unshielded {
                for i in outputs {
                    let spent = half.state.outputs[i].row.spentHeight != nil
                    if spent || expired {
                        half.state.outputs[i].sentIn = nil
                        outputsChanged = true
                    }
                    if !spent { allSpent = false }
                }
            }
            if expired, all, let dust {
                for i in chains { dust.state.chains[i].sentIn = nil }
                changed = true
            }
            // The first finding stays: a chain still marked after its coins were seen spent expires later. A sync frees
            // an unshielded transfer's chain at its limit and leaves its record to the read of its outputs.
            let found = !(coins.isEmpty && outputs.isEmpty) && allSpent ? "spent" : expired ? "expired" : nil
            if let found, transfers[r].settled == nil, !(all && transfers[r].isUnshielded) {
                transfers[r].settled = found
                recordsChanged = true
            }
        }
        if changed {
            try shielded.save()
            try dust?.save()
        }
        if outputsChanged { try unshieldedChanged() }
        if recordsChanged { try saveTransfers() }
        return changed || outputsChanged || recordsChanged
    }
}

/// What `settleSent` looks at.
public enum SettleScope: Sendable {
    /// The coins and the Dust chains (after a sync); an unshielded transfer's record is left to `unshielded`.
    case all
    /// The unshielded outputs' marks alone (after a read of the unshielded routes, or a frame of their topic).
    case unshielded
}

/// Specks as DUST with 6 decimals, cut and not rounded, as the web wallet's draft note writes them (one DUST is 10^15
/// specks). Text that is not a whole number of specks gives "0.000000".
public func dustText(specks: String) -> String {
    guard !specks.isEmpty, specks.allSatisfy({ $0.isASCII && $0.isNumber }) else { return "0.000000" }
    // The last 9 digits are below a millionth of a DUST; of what is left, the last 6 are the decimals.
    let padded = String(repeating: "0", count: max(0, 16 - specks.count)) + specks
    let micro = padded.dropLast(9)
    let whole = micro.dropLast(6).drop(while: { $0 == "0" })
    return "\(whole.isEmpty ? "0" : String(whole)).\(micro.suffix(6))"
}
