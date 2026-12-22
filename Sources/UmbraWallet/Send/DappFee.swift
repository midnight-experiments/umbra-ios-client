// Paying the Dust fee of a dApp's transaction (spec 00099, Part 4; the web wallet's `src/send/balance.ts`): the dApp's
// proven, unbound transaction is read, its fee drafted as an intent of its own at the lowest free segment from the Dust
// chains that can pay now, chosen among them as midnight-wallet chooses (spec 00105, F1), and priced with the 5-block
// margin (the Rust library's `draftDappFee`, which refuses in the web wallet's words and with its codes). The app shows the draft's figures for approval, then proves the
// fee intent (`proveUnsealed`), merges and binds it (`sealDappBalance`) and checks the result (`checkDappBalance`).
//
// The Dust the dApp's transaction carries (its own Dust spends, its registrations' allowances) counts toward the fee,
// as midnight-wallet nets it (spec 00105, Decision 6): the library takes chains for the fee less that Dust (`carried`),
// and none when it covers the fee. Such a draft has no intent: nothing is proved or held, and the dApp's transaction is
// sealed alone (`proves` false). It needs no chain of this wallet, so none needs to be synced for it (spec 00105,
// Decision 8): the draft before any sync (`draftDappBalanceBeforeSync`) offers no chain while one is not synced, and
// only a fee that then takes a chain waits for the syncs for the Dust's paths. When those leave something not synced,
// the fee is priced once more against the carried Dust alone, under the parameters the syncs read, before the refusal
// stands (`draftDappFeeSyncing`).
//
// A Dust registration in the dApp's transaction may let its NIGHT pay part of the fee (an allowance). The library
// counts that NIGHT from this wallet's unshielded rows (`nightOutputs`: every unspent NIGHT row, and whether it already
// generates Dust), at the draft and at the check, from the same rows (spec 00105, Decisions 10 and 11), and refuses
// `InvalidRequest` an allowance of another key, one whose rows do not say whether the NIGHT generates Dust, and one
// above what the NIGHT generated. A row the wallet holds without its block time (a topic's frame gives none) or without
// that flag (stored before the wallet kept it) is read from `changes` before the draft when the draft counts it, as the
// web wallet reads the rows its transaction registers (`withNightRows`). The library lists no registered input, so the
// wallet asks its draft: a probe with no chain offered, the lacking rows' flags taken away, is refused for the flag
// exactly when it counts one of them (`countsNightOf`). A read that fails refuses `InternalError`, in the web wallet's
// words. Refused above what the NIGHT generated, the wallet reads its routes once as a catch-up (NIGHT a frame missed)
// and drafts again when its rows changed.
//
// The fee intent's unproved bytes hold the Dust spend's secret: they are reached only inside `withTransaction`, the
// prover's bridge, and zeroed by `clear()` or when the draft is released, as a transfer's are. The dApp's transaction is
// the page's own and public.

import Foundation
import PsClient
import UmbraClient

/// A dApp's transaction with its fee drafted: the figures the approval shows, and the fee intent to prove.
public final class DraftedDappBalance: UnprovedTransaction {
    public let review: DappFeeReview
    /// The dApp's proven, unbound transaction, as the page gave it.
    public let transaction: Data
    public let network: String
    /// The ledger parameters in force, the ledger's tagged serialization.
    public let ledgerParameters: Data
    /// Whether this wallet's Dust pays part of the fee: an intent of its own, to prove before the seal. False when the
    /// Dust the dApp's transaction carries pays the whole fee (the library's draft has no intent): no chain is taken,
    /// nothing is proved, and the dApp's transaction is sealed alone.
    public let proves: Bool
    /// The wallet's keys, and its NIGHT rows the draft counted toward the transaction's allowances: the check counts the
    /// same (spec 00105, Decision 10).
    let keys: WalletKeys
    public let night: [NightOutput]
    private var balancing: Data
    private let lock = NSLock()

    init(review: DappFeeReview, transaction: Data, network: String, ledgerParameters: Data, balancing: Data, keys: WalletKeys,
         night: [NightOutput]) {
        self.review = review
        self.transaction = transaction
        self.network = network
        self.ledgerParameters = ledgerParameters
        self.proves = !balancing.isEmpty
        self.balancing = balancing
        self.keys = keys
        self.night = night
    }

    /// Hands the fee intent's unproved bytes to `body` (the prover's bridge), which must not keep, log or store them.
    public func withTransaction<T>(_ body: (Data) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if !proves { throw WalletError("the Dust the dApp's transaction carries pays its fee: there is nothing to prove") }
        if balancing.isEmpty { throw WalletError("the fee's unproved intent was cleared: ask again") }
        return try body(balancing)
    }

    /// Zeroes the fee intent's bytes and drops them.
    public func clear() {
        lock.withLock {
            let count = balancing.count
            if count > 0 {
                balancing.withUnsafeMutableBytes { raw in
                    if let base = raw.baseAddress { _ = memset_s(base, count, 0, count) }
                }
            }
            balancing = Data()
        }
    }

    /// The finished transaction (`sealDappBalance`): `provedFee`, the fee intent proved without sealing, merged with the
    /// dApp's transaction and bound, a binding drawn again while the draft's fee does not cover the whole's. A draft that
    /// proves nothing takes none (nil): the dApp's transaction is bound alone, under the same check of the fee. Empty bytes
    /// are no proof: the bindings would bind the dApp's transaction alone.
    public func seal(provedFee: Data?) throws -> SealedBalance {
        switch (proves, provedFee) {
        case (true, nil), (true, .some(Data())): throw WalletError("the fee's intent was not proved: ask again")
        case (false, .some): throw WalletError("the Dust the dApp's transaction carries pays its fee: there is no proved intent to add")
        default: break
        }
        return try sealDappBalance(transaction: transaction, provedFee: provedFee ?? Data(), fee: review.fee, networkId: network,
                                   ledgerParameters: ledgerParameters)
    }

    /// The check of the finished transaction before it goes back to the page (`checkDappBalance`): well formed at `now`
    /// (seconds since 1970) under the ledger parameters the fee was priced with, the contracts' proofs not verified,
    /// against a state that holds the NIGHT of this wallet the draft counted (`night`), at its block times.
    public func check(_ sealed: SealedBalance, now: UInt64) throws {
        try checkDappBalance(keys: keys, proved: sealed.transaction, night: night, networkId: network, ledgerParameters: ledgerParameters, now: now)
    }

    deinit { clear() }
}

/// Specks as DUST, as the web wallet's connector writes a fee: up to 15 decimals, the zeros at the end cut.
public func dappDustText(_ specks: String) -> String {
    guard !specks.isEmpty, specks.allSatisfy({ $0.isASCII && $0.isNumber }) else { return "0" }
    let padded = String(repeating: "0", count: max(0, 16 - specks.count)) + specks
    let whole = padded.dropLast(15).drop(while: { $0 == "0" })
    var fraction = String(padded.suffix(15))
    while fraction.hasSuffix("0") { fraction.removeLast() }
    return (whole.isEmpty ? "0" : String(whole)) + (fraction.isEmpty ? "" : ".\(fraction)")
}

/// The fee and what the Dust the dApp's transaction carries pays of it (specks), as numbers.
private func feeParts(_ review: DappFeeReview) -> (fee: Unsigned128, carried: Unsigned128)? {
    guard let fee = Unsigned128(decimal: review.fee), let carried = Unsigned128(decimal: review.carried) else { return nil }
    return (fee, carried)
}

/// The approval's first line for a dApp's transaction to balance, in the web wallet's words (`src/connector/service.ts`,
/// `balanceUnsealedTransaction`): the wallet pays the fee, or, when the Dust the transaction carries pays all of it,
/// completes the transaction.
public func dappBalanceRequestText(origin: String, review: DappFeeReview) -> String {
    if let parts = feeParts(review), parts.carried >= parts.fee {
        return "\(origin) asks this wallet to complete a transaction it built, and to hand it back unsubmitted."
    }
    return "\(origin) asks this wallet to pay the fee of a transaction it built, and to hand it back unsubmitted."
}

/// The approval's fee for a dApp's transaction, in the web wallet's words (`src/connector/service.ts`, `feeText`): what
/// the Dust the transaction carries pays of the fee, and what this wallet pays.
public func dappFeeText(_ review: DappFeeReview) -> String {
    let fee = dappDustText(review.fee)
    guard let parts = feeParts(review), parts.carried > .zero else { return "The fee is \(fee) DUST, paid from this wallet." }
    let (whole, carried) = parts
    if carried >= whole { return "The fee is \(fee) DUST, paid by the Dust the transaction carries: none from this wallet." }
    let (low, borrow) = whole.low.subtractingReportingOverflow(carried.low)
    let wallet = Unsigned128(high: whole.high - carried.high - (borrow ? 1 : 0), low: low)
    return "The fee is \(fee) DUST: \(dappDustText(carried.description)) DUST paid by the Dust the transaction carries, "
        + "\(dappDustText(wallet.description)) DUST from this wallet."
}

/// The DApp Connector error of a refusal of the Rust library's balancing.
public func connectorError(_ error: Error) -> ConnectorError {
    switch error {
    case let e as ConnectorError: return e
    case let BalanceError.Refused(code, reason): return ConnectorError(ConnectorErrorCode(rawValue: code) ?? .internalError, reason)
    default: return ConnectorError(.internalError, connectorReason(error))
    }
}

/// An error's words as a refusal's reason gives them to a page: its message alone, with no kind before it (the web
/// wallet's connector reads `error.message`).
public func connectorReason(_ error: Error) -> String {
    switch error {
    case let e as ConnectorError: return e.reason
    case let BalanceError.Refused(_, reason): return reason
    case let PsError.Failed(reason): return reason
    case let e as WalletError: return e.message
    case let e as Failure: return e.message
    default: return String(describing: error)
    }
}

/// This wallet's NIGHT as the library counts it toward a Dust registration's fee allowance (spec 00105, Decisions 10 and
/// 11): each unspent NIGHT row at its block time in milliseconds (the library takes whole seconds, rounded down, as the
/// ledger's creation time), and whether it already generates Dust as held (none: the server did not say). A row without
/// a block time that reads (a topic's message gives none) is given at `now` (seconds since 1970): the library sees it,
/// so a counted row without the flag is refused, and it counts nothing that NIGHT generated, never more than the node
/// counts. With `probing` (row keys), the rows of a probe of the library's draft (`countsNightOf`): the rows of
/// `probing` without their flag, every other row with its flag or false.
public func nightOutputs(_ outputs: [UnshieldedOutput], now: UInt64, probing: Set<String>? = nil) -> [NightOutput] {
    outputs.compactMap { output in
        let row = output.row
        guard row.tokenType == nightTokenType, row.spentHeight == nil, let hash = try? Bytes.fromHex(row.intentHash, length: 32),
              let number = UInt32(exactly: row.outputNo) else { return nil }
        var ms = now * 1000
        if let time = row.blockTime, let read = try? millisecondsOf(iso: time), read >= 0 { ms = UInt64(read) }
        let generates = probing.map { $0.contains(row.key) ? nil : row.registeredForDustGeneration ?? false } ?? row.registeredForDustGeneration
        return NightOutput(intentHash: Data(hash), outputNo: number, value: row.value, blockTimeMs: ms, registeredForDustGeneration: generates)
    }
}

/// The fee of the dApp's `transaction`, drafted from the wallet's last sync at `now` (seconds since 1970): the Dust the
/// transaction carries pays what it can, and the Dust chains the library chooses among every one that can pay now pay
/// the rest (none free: the library refuses `InsufficientFunds`, unless that Dust covers the fee). The chains the
/// transaction spends itself are left out by the library. `parameters` is the core's parameters route as the last sync
/// read it; `night` this wallet's NIGHT rows (`nightOutputs`), which the draft keeps for the check. Throws a
/// `ConnectorError`.
public func draftDappBalance(keys: WalletKeys, dust: DustWallet?, network: String, parameters: JSONValue?, transaction: Data,
                             night: [NightOutput], now: UInt64) throws -> DraftedDappBalance {
    guard let hex = parameters?["parameters"]?.string, let ledgerParameters = try? Bytes.fromHex(hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex) else {
        throw ConnectorError(.internalError, "the server gave no ledger parameters: the fee cannot be priced")
    }
    do {
        let fees = try dust.map { try dustFees(keys: keys, wallet: $0, pool: try feeChains(keys: keys, wallet: $0)) } ?? []
        var draft = try ledgerDraftDappFee(keys, transaction, network, fees, night, Data(ledgerParameters), now)
        // The bytes move into the holder alone, so that clearing it zeroes the one buffer that holds them.
        let balancing = draft.balancing
        draft.balancing = Data()
        return DraftedDappBalance(review: draft.review, transaction: transaction, network: network, ledgerParameters: Data(ledgerParameters),
                                  balancing: balancing, keys: keys, night: night)
    } catch {
        throw connectorError(error)
    }
}

/// The fee of the dApp's `transaction` when the Dust it carries pays all of it, drafted with no chain of this wallet
/// offered, so that none needs to be synced for it (spec 00105, Decisions 6 and 8, as the web wallet's `draftBalance`
/// drafts first); nil when the fee takes a chain (offered none, the library refuses `InsufficientFunds`). Throws a
/// `ConnectorError` for any other refusal.
public func draftCarriedDappBalance(keys: WalletKeys, network: String, parameters: JSONValue?, transaction: Data,
                                    night: [NightOutput], now: UInt64) throws -> DraftedDappBalance? {
    do {
        return try draftDappBalance(keys: keys, dust: nil, network: network, parameters: parameters, transaction: transaction, night: night, now: now)
    } catch let e as ConnectorError where e.code == .insufficientFunds {
        return nil
    }
}

/// The library's refusal of a fee allowance whose NIGHT the rows hold without saying whether it generates Dust (spec
/// 00105, Decision 11), in the web wallet's words.
public let allowanceFlagUnknown = "the server does not say which NIGHT already generates Dust, so this transaction's fee allowance cannot be checked"

/// The start of the library's refusal of a fee allowance above what its NIGHT generated, as the rows give that NIGHT
/// (spec 00105, Decision 10), in the web wallet's words.
public let allowanceAboveGenerated = "this transaction's fee allowance is more than its NIGHT has generated: "

/// Whether `error` is the library's refusal of an allowance above what the NIGHT it counts generated: also what a
/// registered input the wallet does not hold yet gives.
func aboveGenerated(_ error: Error) -> Bool {
    guard let e = error as? ConnectorError else { return false }
    return e.code == .invalidRequest && e.reason.hasPrefix(allowanceAboveGenerated)
}

/// Whether `error` is the library's refusal of an allowance whose NIGHT the rows hold without the flag.
func flagUnknown(_ error: Error) -> Bool {
    guard let e = error as? ConnectorError else { return false }
    return e.code == .invalidRequest && e.reason == allowanceFlagUnknown
}

/// Whether the library's draft of the dApp's `transaction` counts any of this wallet's NIGHT rows `probed` (their keys)
/// toward a fee allowance: a draft with no chain offered, given `outputs`' NIGHT with the flags of `probed` taken away
/// and every other row's flag given (`nightOutputs(_:now:probing:)`), is refused for a counted row without the flag.
/// The library refuses that after another key's allowance and before it counts what the NIGHT generated or looks at any
/// Dust, so nothing else of the probe changes what it tells; the probe is dropped.
public func countsNightOf(keys: WalletKeys, network: String, parameters: JSONValue?, transaction: Data, outputs: [UnshieldedOutput],
                          probed: Set<String>, now: UInt64) -> Bool {
    do {
        try draftCarriedDappBalance(keys: keys, network: network, parameters: parameters, transaction: transaction,
                                    night: nightOutputs(outputs, now: now, probing: probed), now: now)?.clear()
        return false
    } catch {
        return flagUnknown(error)
    }
}

/// What a read of the NIGHT rows a dApp's fee counts did (`Wallet.readNightRows`).
public struct NightRowsRead: Equatable, Sendable {
    /// Whether this wallet's NIGHT rows differ from those the read was asked against, or, with none asked against, the
    /// read gave a row its block time or its flag.
    public let changed: Bool
    /// The refusal of a read that failed, `InternalError` in the web wallet's words; nil when it passed or read nothing.
    public let refusal: ConnectorError?
    /// This wallet's NIGHT rows after the read, spent or not: what a later read compares with.
    public let rows: [UnshieldedRow]

    public init(changed: Bool, refusal: ConnectorError?, rows: [UnshieldedRow]) {
        self.changed = changed
        self.refusal = refusal
        self.rows = rows
    }
}

/// A dApp's fee drafted by `draft` with this wallet's NIGHT rows read first where the draft counts one that lacks its
/// block time or its flag (`read(nil, false)`, `Wallet.readNightRows`), as the web wallet's `draftBalance` reads the rows
/// of the inputs its transaction registers; a read that failed refuses. Refused above what the NIGHT generated (also what
/// an input the wallet does not hold yet gives), the routes are read once more as a catch-up (`read` with the rows the
/// first read left, and `catchUp`), and the fee drafted again when the rows differ from those, whatever changed them
/// meanwhile (a frame the follower applied); otherwise the refusal stands as the library gave it. Refused for a row
/// without its flag, the same with no read of the routes: a row a frame brought after the first read has its fields read,
/// and a server that gives no flag is asked nothing more. Drafted again once at most. `read` gives nil for a wallet that
/// reads no unshielded rows; any other refusal of `draft` stands, with nothing read again.
public func withNightRows<T>(_ draft: () async throws -> T,
                             read: (_ since: [UnshieldedRow]?, _ catchUp: Bool) async throws -> NightRowsRead?) async throws -> T {
    guard let first = try await read(nil, false) else { return try await draft() }
    if let refusal = first.refusal { throw refusal }
    let refused: Error
    do {
        return try await draft()
    } catch let e where aboveGenerated(e) || flagUnknown(e) {
        refused = e
    }
    guard let again = try await read(first.rows, aboveGenerated(refused)) else { throw refused }
    if let refusal = again.refusal { throw refusal }
    guard again.changed else { throw refused }
    return try await draft()
}

/// The syncs for the Dust's paths one dApp fee has run, across its drafts (`draftDappFeeSyncing`): they count against the
/// one bound (`Wallet.pathSyncs`), as a transfer's step Paths' count in its step Build's.
public final class PathSyncs {
    public fileprivate(set) var count = 0
    public init() {}
}

/// A dApp's fee drafted as the connector drafts it (spec 00105, Decisions 6 and 8): first before any sync
/// (`beforeSync`: nil when the fee takes a chain while something is not synced), then with the syncs for the paths it
/// needs (`synced`, given the syncs `syncs` already ran for the same fee; it gives how many ran in all and the draft, or
/// its refusal, after them). When those throw `NotSynced`, the fee is priced once more before any sync, which offers
/// only the Dust the transaction carries while something is not synced, under the parameters the syncs read: the
/// refusal stands only when that does not cover the fee either.
public func draftDappFeeSyncing<T>(_ syncs: PathSyncs, beforeSync: () async throws -> T?,
                                   synced: (_ after: Int) async throws -> (syncs: Int, value: Result<T, Error>)) async throws -> T {
    if let first = try await beforeSync() { return first }
    do {
        let done = try await synced(syncs.count)
        syncs.count = done.syncs
        return try done.value.get()
    } catch let refused as NotSynced {
        syncs.count = refused.syncs
        if let again = try await beforeSync() { return again }
        throw refused
    }
}

/// A dApp's fee as the connector's `balanceUnsealedTransaction` drafts it (spec 00105, Decisions 6, 8, 10 and 11):
/// `draftDappFeeSyncing` inside `withNightRows`, the syncs of every draft counted against the one bound. A `NotSynced`
/// that stands refuses `InternalError` with what it counts (`forPage`); every other error is a `ConnectorError`.
public func draftConnectorDappFee<T>(beforeSync: () async throws -> T?, synced: (_ after: Int) async throws -> (syncs: Int, value: Result<T, Error>),
                                     read: (_ since: [UnshieldedRow]?, _ catchUp: Bool) async throws -> NightRowsRead?) async throws -> T {
    let syncs = PathSyncs()
    return try await withNightRows({
        do {
            return try await draftDappFeeSyncing(syncs, beforeSync: beforeSync, synced: synced)
        } catch let e as NotSynced {
            throw ConnectorError(.internalError, "this wallet's Dust could not be synced to pay the fee: \(e.forPage)")
        } catch {
            throw connectorError(error)
        }
    }, read: { since, catchUp in
        do {
            return try await read(since, catchUp)
        } catch {
            throw connectorError(error)
        }
    })
}

extension Wallet {
    /// This wallet's unspent NIGHT as the library's dApp fee takes it at `now` (seconds since 1970; `nightOutputs`); none
    /// for a wallet that does not read its rows.
    public func nightOutputs(now: UInt64) -> [NightOutput] { unshielded.map { UmbraWallet.nightOutputs($0.state.outputs, now: now) } ?? [] }

    /// The fee of a dApp's `transaction` from this wallet's last sync, at `now` (seconds since 1970).
    public func draftDappBalance(_ transaction: Data, now: UInt64) throws -> DraftedDappBalance {
        try UmbraWallet.draftDappBalance(keys: keys, dust: dust, network: network, parameters: parameters, transaction: transaction,
                                         night: nightOutputs(now: now), now: now)
    }

    /// The fee of a dApp's `transaction` drafted before any sync for the paths (spec 00105, Decisions 6 and 8, as the
    /// web wallet's `draftBalance`): as `draftDappBalance` when the Dust is synced (`notSynced(nil)` empty); else only
    /// when the Dust the transaction carries pays the whole fee, which takes no chain (`draftCarriedDappBalance`). Nil
    /// when the fee takes a chain while something is not synced: the caller syncs (`syncFor(nil)`) and drafts again.
    public func draftDappBalanceBeforeSync(_ transaction: Data, now: UInt64) throws -> DraftedDappBalance? {
        if notSynced(nil).isEmpty { return try draftDappBalance(transaction, now: now) }
        return try draftCarriedDappBalance(keys: keys, network: network, parameters: parameters, transaction: transaction, night: nightOutputs(now: now), now: now)
    }
}

// The bindings' `draftDappFee`, reached from file scope under a name of its own.
private func ledgerDraftDappFee(_ keys: WalletKeys, _ transaction: Data, _ network: String, _ dust: [DustFee], _ night: [NightOutput],
                                _ parameters: Data, _ now: UInt64) throws -> DappFeeDraft {
    try draftDappFee(keys: keys, transaction: transaction, networkId: network, dust: dust, night: night, ledgerParameters: parameters, now: now)
}
