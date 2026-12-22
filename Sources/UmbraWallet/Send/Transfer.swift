// A shielded transfer from what the wallet's last sync holds, up to the unproved transaction: the first step of the
// web wallet's `draftTransfer` (`src/send/transfer.ts`, `umbra-web-client` 3ba6dfb). Swift gathers what the transfer
// takes, all of it public (`transferInputs`); the Rust library's `draftTransfer` builds the transaction with the ledger
// crate, as the web wallet builds it with the ledger's package, and gives its figures (`TransferReview`).
//
// 1. **Coins and paths**: the coins of the token that can be spent now (`spendable`), the ones that pay the amount
//    (`chooseCoins`), each one's commitment checked and its path to the last sync's root (`coinPath`).
// 2. **Fee in Dust**: every chain that can pay now (`feeChains`), those worth 0 included, each with its coin and its two
//    paths (`dustFee`), their one declared time checked against the grace period with a minute in hand; the ledger
//    parameters the last sync read. The library chooses which chains pay, as midnight-wallet does (spec 00105, F1).
// 3. **The transaction**: `draftTransfer` of the Rust library; each spend's nullifier is then checked against the coin's.
//
// **The unproved transaction is a secret**: the inputs of its proofs hold the coin secret key and the Dust secret key,
// which the prover needs. `DraftedTransfer` holds its bytes in memory for the prover only, hands them out inside a
// closure, never writes them to storage, a log or the pasteboard, and zeroes them when cleared or released. The copies
// the bindings make on the way (the Rust side's buffer, freed after Swift copies it) are freed without being zeroed.
// Nothing is proved or sent here.

import Foundation
import PsClient
import UmbraClient

/// How long the transfer's intent stays valid, as the web wallet's `INTENT_TTL_MS` (the Rust library adds it to `now`).
public let intentTtlSeconds: UInt64 = 30 * 60

/// What a transfer takes, all of it public: the request, the coins chosen and their paths, the chains that can pay and
/// their paths, the ledger parameters and the time. What the Rust library's `draftTransfer` is given.
public struct TransferInputs {
    public let network: String
    public let request: TransferRequest
    /// The coins chosen, in the order they are spent (`chooseCoins`), and each one's path to the last sync's root.
    public let coins: [WalletCoin]
    public let paths: [MerklePath]
    /// The coins with their paths, the root and its height, as `draftTransfer` takes them.
    public let shielded: ShieldedSpend
    /// The chains that can pay, in ascending generation index, each with its value at the declared time; and, in the
    /// same order, each one's coin with both paths and roots. The draft's review names those that pay (`feeChains`).
    public let feeChains: [FeeChain]
    public let dust: [DustFee]
    /// Until when the chain takes the Dust spends: their declared time plus the grace period, seconds since 1970.
    public let goodUntil: UInt64
    /// The ledger parameters in force, the ledger's tagged serialization (the core's parameters route).
    public let ledgerParameters: [UInt8]
    /// Seconds since 1970; the intent is valid for 30 minutes from it.
    public let now: UInt64
}

/// What a transfer takes, from the wallet's last sync: the web wallet's `reviewSend` checks and the steps of
/// `draftTransfer` before the ledger is called. `parameters` is the core's parameters route as the last sync read it.
/// Throws the first refusal, in the web wallet's words.
public func transferInputs(keys: WalletKeys, shielded: ShieldedWallet, dust: DustWallet?, network: String, parameters: JSONValue?,
                           request: TransferRequest, now: UInt64) throws -> TransferInputs {
    guard let hex = parameters?["parameters"]?.string else {
        throw WalletError("the server gave no ledger parameters: the fee cannot be priced")
    }
    guard let dust else { throw WalletError("the wallet has no Dust key: it cannot pay a fee") }
    guard let manifest = shielded.state.manifest, let dustManifest = dust.state.manifest else {
        throw WalletError("the wallet has not synced yet")
    }

    // The coins, their paths.
    let type = Bytes.hex(request.tokenType)
    let coins = try chooseCoins(spendable(shielded, type: type), amount: request.amount)
    var paths: [MerklePath] = []
    let coinPublicKey = keys.coinPublicKey()
    for coin in coins {
        let path = try coinPath(shielded, coin)
        // As `inputOf`: the coin's fields give its commitment.
        let commitment = try RustLibrary.coinCommitment(nonce: try Bytes.fromHex(coin.nonce, length: 32), type: try Bytes.fromHex(coin.type, length: 32),
                                                        value: coin.value, coinPublicKey: coinPublicKey)
        if Bytes.hex(commitment) != coin.commitment { throw WalletError("the coin at position \(coin.position) does not give its commitment") }
        paths.append(path)
    }
    let spend = ShieldedSpend(
        coins: zip(coins, paths).map { coin, path in
            SpendableCoin(coin: ShieldedCoin(nonce: Data((try? Bytes.fromHex(coin.nonce, length: 32)) ?? []), tokenType: request.tokenType, value: coin.value),
                          position: UInt64(coin.position), siblings: path.siblings.map { Data($0) })
        },
        root: Data(paths.last?.root ?? []), height: UInt64(manifest.height))

    // The fee: every Dust chain that can pay now; the library chooses among them.
    let pool = try feeChains(keys: keys, wallet: dust)
    guard let first = pool.first else {
        throw WalletError("no Dust coin of this wallet can pay a fee now: it holds none, or each pays a transfer already sent")
    }
    guard let grace = dustManifest.parameters?.dustGracePeriodSeconds else { throw WalletError("the mod-dust manifest has no Dust parameters") }
    // Every chain's paths are of one height: its block time is the spends' declared time.
    let goodUntil = first.ctime + grace
    // A minute in hand for the proofs and the block.
    if now + 60 > goodUntil {
        throw WalletError("the Dust paths are of \(isoString(milliseconds: Int64(first.ctime) * 1000)), too old for the chain to take a spend dated then: sync again")
    }
    let fees = try dustFees(keys: keys, wallet: dust, pool: pool)
    let ledgerParameters = try Bytes.fromHex(hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex)
    return TransferInputs(network: network, request: request, coins: coins, paths: paths, shielded: spend, feeChains: pool, dust: fees,
                          goodUntil: goodUntil, ledgerParameters: ledgerParameters, now: now)
}

/// The unproved transaction of a transfer and its figures. The transaction's bytes are a secret (see the file's
/// description): they are reached only inside `withTransaction`, and zeroed by `clear()` or when this is released.
public final class DraftedTransfer {
    /// The public figures: the coins spent, the payment and the change, the root, the fee and the chains that pay it.
    public let review: TransferReview
    /// What the transfer was built from, all public.
    public let inputs: TransferInputs
    /// The transaction's length in bytes, kept after it is cleared.
    public let size: Int
    private var transaction: Data
    private let lock = NSLock()

    init(review: TransferReview, inputs: TransferInputs, transaction: Data) {
        self.review = review
        self.inputs = inputs
        self.transaction = transaction
        size = transaction.count
    }

    /// Hands the unproved transaction's bytes to `body` (the prover's bridge), which must not keep, log or store them.
    /// Throws once the transaction was cleared.
    public func withTransaction<T>(_ body: (Data) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if transaction.isEmpty { throw WalletError("the unproved transaction was cleared: draft the transfer again") }
        return try body(transaction)
    }

    /// Whether the transaction's bytes are still held.
    public var held: Bool { lock.withLock { !transaction.isEmpty } }

    /// Zeroes the transaction's bytes and drops them.
    public func clear() {
        lock.withLock {
            let count = transaction.count
            if count > 0 {
                transaction.withUnsafeMutableBytes { raw in
                    if let base = raw.baseAddress { _ = memset_s(base, count, 0, count) }
                }
            }
            transaction = Data()
        }
    }

    deinit { clear() }
}

/// Builds the unproved transaction of `inputs` with the Rust library (`draftTransfer` of the bindings), then checks,
/// as `inputOf` does, that each spend's nullifier is the coin's. The secret keys stay in `keys`.
public func draftTransfer(keys: WalletKeys, inputs: TransferInputs) throws -> DraftedTransfer {
    var draft = try ledgerDraftTransfer(keys, inputs)
    // The bytes move into the holder alone, so that clearing it zeroes the one buffer that holds them.
    let transaction = draft.transaction
    draft.transaction = Data()
    let drafted = DraftedTransfer(review: draft.review, inputs: inputs, transaction: transaction)
    if drafted.review.inputs.count != inputs.coins.count {
        drafted.clear()
        throw WalletError("the transaction spends \(drafted.review.inputs.count) coins, not the \(inputs.coins.count) chosen")
    }
    for (coin, input) in zip(inputs.coins, drafted.review.inputs) where input.position != UInt64(coin.position) || Bytes.hex(input.nullifier) != coin.nullifier {
        drafted.clear()
        throw WalletError("the spend of position \(coin.position) does not give the coin's nullifier")
    }
    return drafted
}

extension Wallet {
    /// What a transfer of `request` takes from this wallet's last sync, at `now` (seconds since 1970).
    public func transferInputs(_ request: TransferRequest, now: UInt64) throws -> TransferInputs {
        try UmbraWallet.transferInputs(keys: keys, shielded: shielded, dust: dust, network: network, parameters: parameters, request: request, now: now)
    }

    /// The unproved transaction of a transfer of `request` from this wallet's last sync, at `now` (seconds since 1970).
    public func draft(_ request: TransferRequest, now: UInt64) throws -> DraftedTransfer {
        try UmbraWallet.draftTransfer(keys: keys, inputs: try transferInputs(request, now: now))
    }
}

// The bindings' `draftTransfer`, reached from file scope under a name of its own.
private func ledgerDraftTransfer(_ keys: WalletKeys, _ inputs: TransferInputs) throws -> TransferDraft {
    try draftTransfer(keys: keys, shielded: inputs.shielded, dust: inputs.dust, networkId: inputs.network, request: inputs.request,
                      ledgerParameters: Data(inputs.ledgerParameters), now: inputs.now)
}
