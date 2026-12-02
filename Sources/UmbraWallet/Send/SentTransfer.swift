// The transfers a wallet sent, in public values, kept with its data, and what becomes of their coins afterwards: the web
// wallet's `SentTransfer` record, the marking in `submitSend` and `#settleSent` (`src/wallet.ts`, `umbra-web-client`
// 3ba6dfb), ported.
//
// - **The record** (`SentTransfer`): the transaction's hash, when it was sent, the token, the amount and the recipient,
//   the fee and the Dust chain that paid it, until when the chain takes its Dust spend (`goodUntil`), the node's verdict
//   (`submitted`, `in block`, `finalized`, `refused`, or `unknown` when the node did not say), the blocks that took it
//   with the times from the submission, and the reason of a failure. Beside the web wallet's fields it keeps the
//   coins it spends (their positions) and the change, which Details shows, and what settling found (`settled`). The
//   records are JSON at `<wallet prefix>/transfers.json` (the web wallet's `<prefix>/transfers`), so Logout, which
//   deletes everything under `wallet/<wallet identifier>/`, deletes them with the rest.
// - **Marking** (`markSent`): the coins and the Dust chain a transfer spends carry its hash (`sentIn`) from the moment the
//   node takes it (its first status), so they are not offered again; a refusal or a drop takes the mark off.
// - **Settling** (`settleSent`, at the end of every sync that passed): a coin a transfer marked is unmarked once a sync
//   sees it spent (it then shows spent; the change is a coin of the wallet's that the same sync found); when the
//   transfer's Dust spend is past `goodUntil`, every coin and the chain it marked are unmarked, spent or not: a transfer
//   that never reached a block frees them, and its record says so.
//
// Nothing here is secret: a hash, positions, amounts, an address; the transaction itself is not kept.

import Foundation
import UmbraClient

/// What the node said of a transfer: the web wallet's `SentTransfer.status`.
public enum SentStatus: String, Codable, Sendable {
    case submitted
    case inBlock = "in block"
    case finalized
    case refused
    case unknown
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
    /// The token type, hex.
    public let type: String
    /// Base units, decimal.
    public let amount: String
    public let to: String
    /// Specks, decimal.
    public let fee: String
    /// The Dust chain that paid the fee, by its generation index.
    public let feeChain: Int?
    /// Until when the chain takes its Dust spend: after that, the coins it did not spend are free again.
    public let goodUntil: String
    public var status: SentStatus
    public var inBlock: SentBlock?
    public var finalized: SentBlock?
    public var toInBlockMs: Double?
    public var toFinalizedMs: Double?
    public var error: String?
    /// The positions of the coins it spends.
    public let positions: [Int]
    /// Base units back to the wallet; nil when the coins held the amount exactly.
    public let change: String?
    /// What settling found: `spent`, once a sync saw every coin it marked spent; `expired`, when the chain could no
    /// longer take it and the coins it marked were freed. Nil until then.
    public var settled: String?

    public init(hash: String, at: String, type: String, amount: String, to: String, fee: String, feeChain: Int?, goodUntil: String,
                status: SentStatus, positions: [Int], change: String?) {
        self.hash = hash
        self.at = at
        self.type = type
        self.amount = amount
        self.to = to
        self.fee = fee
        self.feeChain = feeChain
        self.goodUntil = goodUntil
        self.status = status
        self.positions = positions
        self.change = change
    }

    /// The height of the block that holds it, finalized or not.
    public var height: Int? { finalized?.height ?? inBlock?.height }
}

extension SentTransfer {
    /// As the web wallet's view writes a record: its keys in the order the record is built, absent fields left out.
    public var json: JSONValue {
        func block(_ b: SentBlock) -> JSONValue { .object([("hash", .string(b.hash)), ("height", .number(JSONNumber(b.height)))]) }
        var m: [(String, JSONValue)] = [("hash", .string(hash)), ("at", .string(at)), ("type", .string(type)), ("amount", .string(amount)),
                                        ("to", .string(to)), ("fee", .string(fee))]
        if let feeChain { m.append(("feeChain", .number(JSONNumber(feeChain)))) }
        m += [("goodUntil", .string(goodUntil)), ("status", .string(status.rawValue))]
        if let inBlock { m.append(("inBlock", block(inBlock))) }
        if let finalized { m.append(("finalized", block(finalized))) }
        if let toInBlockMs { m.append(("toInBlockMs", .number(JSONNumber(toInBlockMs)))) }
        if let toFinalizedMs { m.append(("toFinalizedMs", .number(JSONNumber(toFinalizedMs)))) }
        if let error { m.append(("error", .string(error))) }
        m += [("positions", .array(positions.map { .number(JSONNumber($0)) })), ("change", change.map(JSONValue.string) ?? .null)]
        if let settled { m.append(("settled", .string(settled))) }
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
    /// Keeps `transfer`: a new record is added at the end, one with the same hash replaced. Written at once.
    public func record(_ transfer: SentTransfer) throws {
        if let i = transfers.firstIndex(where: { $0.hash == transfer.hash }) { transfers[i] = transfer } else { transfers.append(transfer) }
        try saveTransfers()
    }

    func saveTransfers() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try shielded.storage.write(transfersKey(storagePrefix), try encoder.encode(transfers))
    }

    /// Writes both halves as they are held in memory, as a sync that passed leaves them (the app's transfer fixture, in
    /// its UI tests, writes its made-up chain this way).
    public func saveHalves() throws {
        try shielded.save()
        try dust?.save()
    }

    /// Marks the coins at `positions` and the Dust chain `chain` as spent by the transfer `hash`, or, with `hash` nil,
    /// takes the marks off them: the web wallet's `mark` in `submitSend`. Both halves are saved.
    public func markSent(_ hash: String?, positions: [Int], chain: Int?) throws {
        for i in shielded.state.coins.indices where positions.contains(shielded.state.coins[i].position) {
            shielded.state.coins[i].sentIn = hash
        }
        if let dust, let chain {
            for i in dust.state.chains.indices where dust.state.chains[i].index == chain { dust.state.chains[i].sentIn = hash }
        }
        try shielded.save()
        try dust?.save()
    }

    /// After a sync: a coin a transfer marked is unmarked once it is seen spent; once the chain can no longer take the
    /// transfer (`now` past its `goodUntil`, milliseconds since 1970), every coin and the chain it marked are unmarked.
    /// The web wallet's `#settleSent`; the records say what was found (`settled`). Returns whether anything changed.
    @discardableResult
    public func settleSent(now: Int64 = currentMilliseconds()) throws -> Bool {
        var changed = false
        var recordsChanged = false
        for r in transfers.indices {
            let hash = transfers[r].hash
            let coins = shielded.state.coins.indices.filter { shielded.state.coins[$0].sentIn == hash }
            let chains = dust?.state.chains.indices.filter { dust!.state.chains[$0].sentIn == hash } ?? []
            if coins.isEmpty && chains.isEmpty { continue }
            let expired = (try? millisecondsOf(iso: transfers[r].goodUntil)).map { now > $0 } ?? false
            var allSpent = true
            for i in coins {
                if shielded.state.coins[i].isSpent || expired {
                    shielded.state.coins[i].sentIn = nil
                    changed = true
                }
                if !shielded.state.coins[i].isSpent { allSpent = false }
            }
            if expired, let dust {
                for i in chains { dust.state.chains[i].sentIn = nil }
                changed = true
            }
            // The first finding stays: a chain still marked after its coins were seen spent expires later.
            let found = !coins.isEmpty && allSpent ? "spent" : expired ? "expired" : nil
            if let found, transfers[r].settled == nil {
                transfers[r].settled = found
                recordsChanged = true
            }
        }
        if changed {
            try shielded.save()
            try dust?.save()
        }
        if recordsChanged { try saveTransfers() }
        return changed || recordsChanged
    }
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
