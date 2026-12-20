// Paying the Dust fee of a dApp's transaction (spec 00099, Part 4; the web wallet's `src/send/balance.ts`): the dApp's
// proven, unbound transaction is read, its fee drafted as an intent of its own at the lowest free segment from the most
// valuable Dust chain that can pay now, and priced with the 5-block margin (the Rust library's `draftDappFee`, which
// refuses in the web wallet's words and with its codes). The app shows the draft's figures for approval, then proves the
// fee intent (`proveUnsealed`), merges and binds it (`sealDappBalance`) and checks the result (`checkDappBalance`).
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
    private var balancing: Data
    private let lock = NSLock()

    init(review: DappFeeReview, transaction: Data, network: String, ledgerParameters: Data, balancing: Data) {
        self.review = review
        self.transaction = transaction
        self.network = network
        self.ledgerParameters = ledgerParameters
        self.balancing = balancing
    }

    /// Hands the fee intent's unproved bytes to `body` (the prover's bridge), which must not keep, log or store them.
    public func withTransaction<T>(_ body: (Data) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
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

    deinit { clear() }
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

/// The fee of the dApp's `transaction`, drafted from the wallet's last sync at `now` (seconds since 1970), paid by the
/// most valuable Dust chain that can pay now (none: the library refuses `InsufficientFunds`). `parameters` is the core's
/// parameters route as the last sync read it. Throws a `ConnectorError`.
public func draftDappBalance(keys: WalletKeys, dust: DustWallet?, network: String, parameters: JSONValue?, transaction: Data,
                             now: UInt64) throws -> DraftedDappBalance {
    guard let hex = parameters?["parameters"]?.string, let ledgerParameters = try? Bytes.fromHex(hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex) else {
        throw ConnectorError(.internalError, "the server gave no ledger parameters: the fee cannot be priced")
    }
    do {
        var fee: DustFee?
        if let dust, let from = try feeChains(keys: keys, wallet: dust).first { fee = try dustFee(keys: keys, wallet: dust, from: from) }
        var draft = try ledgerDraftDappFee(keys, transaction, network, fee, Data(ledgerParameters), now)
        // The bytes move into the holder alone, so that clearing it zeroes the one buffer that holds them.
        let balancing = draft.balancing
        draft.balancing = Data()
        return DraftedDappBalance(review: draft.review, transaction: transaction, network: network, ledgerParameters: Data(ledgerParameters),
                                  balancing: balancing)
    } catch {
        throw connectorError(error)
    }
}

extension Wallet {
    /// The fee of a dApp's `transaction` from this wallet's last sync, at `now` (seconds since 1970).
    public func draftDappBalance(_ transaction: Data, now: UInt64) throws -> DraftedDappBalance {
        try UmbraWallet.draftDappBalance(keys: keys, dust: dust, network: network, parameters: parameters, transaction: transaction, now: now)
    }
}

// The bindings' `draftDappFee`, reached from file scope under a name of its own.
private func ledgerDraftDappFee(_ keys: WalletKeys, _ transaction: Data, _ network: String, _ dust: DustFee?, _ parameters: Data,
                                _ now: UInt64) throws -> DappFeeDraft {
    try draftDappFee(keys: keys, transaction: transaction, networkId: network, dust: dust, ledgerParameters: parameters, now: now)
}
