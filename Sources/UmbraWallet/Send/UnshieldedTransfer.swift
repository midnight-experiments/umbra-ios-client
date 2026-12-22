// An unshielded transfer (NIGHT or another unshielded token) from what the wallet holds of its unshielded outputs, up to
// the unproved transaction: the web wallet's `draftTransfer` for a transfer of kind "unshielded" (`src/send/transfer.ts`
// and `src/send/unshielded.ts`, `umbra-web-client` 3573ee0). Swift gathers what the transfer takes, all of it public
// (`unshieldedTransferInputs`); the Rust library's `draftUnshieldedTransfer` chooses the outputs, builds the intent,
// signs each input with the wallet's unshielded key, pays the fee from an intent of its own and gives the transfer's
// figures (`UnshieldedTransferReview`).
//
// 1. **Outputs**: the rows of the token type that are unspent and not marked by a transfer already sent
//    (`UnshieldedWallet.spendable`), in the order held, and the height they are synced to. The library spends the
//    smallest that holds the amount, else the largest first; `chooseOutputs` makes the same choice for the Send form's
//    review, before the draft.
// 2. **Fee in Dust**: as for a shielded transfer (`Transfer.swift`): every chain that can pay now, each with its coin
//    and its two paths, their one declared time checked against the grace period with a minute in hand; the ledger
//    parameters the last sync read. The library chooses which chains pay (spec 00105, F1).
// 3. **The transaction**: `draftUnshieldedTransfer` of the Rust library; each output its review says it spends is then
//    checked to be one of the rows given, once, with its value.
//
// After the proofs the app checks the finished transaction as the web wallet does before a submission: the Rust
// library's `checkWellFormed`, against a blank ledger state that holds the parameters in force, with balancing,
// signatures and limits enforced (`Sending.swift`). A NIGHT transfer of several outputs can cost more to dismiss than
// the ledger allows: the Rust library's draft refuses it before any proof, with any amount one transfer can send
// (spec 00099, decision 3), and that check stays as the last guard.
//
// **The unproved transaction is a secret**: its Dust spend's proof inputs hold the Dust secret key.
// `DraftedUnshieldedTransfer` holds its bytes as `DraftedTransfer` holds a shielded transfer's: for the prover only,
// inside a closure, never written to storage or a log, zeroed when cleared or released. The copies the bindings make on
// the way (the Rust side's buffer, freed after Swift copies it) are freed without being zeroed, as a shielded draft's
// are. Nothing is proved or sent here.

import Foundation
import PsClient
import UmbraClient

/// An unshielded output with what the output choice reads: its value in base units (decimal), the height that made it,
/// its number among its intent's outputs. The wallet's rows and the screens' output rows both are.
public protocol ValuedOutput {
    var intentHash: String { get }
    var outputNo: Int { get }
    /// Base units, decimal.
    var value: String { get }
    var height: Int { get }
}

extension UnshieldedRow: ValuedOutput {}
extension UnshieldedOutputView: ValuedOutput {}

/// The outputs that pay `amount` (base units, decimal), as the Rust library's `draftUnshieldedTransfer` and the web
/// wallet's `chooseOutputs` take them: the smallest one that holds it, or, when none does, the largest first until they
/// do. Outputs of the same value are ordered by height, then by number, then as given. Throws, in the library's words,
/// for an amount that is not positive or that the outputs do not hold.
public func chooseOutputs<Output: ValuedOutput>(_ outputs: [Output], amount: String) throws -> [Output] {
    guard isDecimal(amount), compareDecimal(amount, "0") > 0 else { throw WalletError("the amount must be positive") }
    // A stable sort, as the library's and the web wallet's: equal outputs keep the order given.
    let byValue = outputs.enumerated().sorted { a, b in
        let c = compareDecimal(a.element.value, b.element.value)
        if c != 0 { return c < 0 }
        if a.element.height != b.element.height { return a.element.height < b.element.height }
        if a.element.outputNo != b.element.outputNo { return a.element.outputNo < b.element.outputNo }
        return a.offset < b.offset
    }.map(\.element)
    if let one = byValue.first(where: { compareDecimal($0.value, amount) >= 0 }) { return [one] }
    var chosen: [Output] = []
    var sum = "0"
    for output in byValue.reversed() {
        chosen.append(output)
        sum = addDecimal(sum, output.value)
        if compareDecimal(sum, amount) >= 0 { return chosen }
    }
    throw WalletError("the outputs that can be spent now hold \(sum), less than \(amount)")
}

/// What an unshielded transfer takes, all of it public: the request, the rows it may spend and the height they are
/// synced to, the chains that can pay and their paths, the ledger parameters and the time. What the Rust library's
/// `draftUnshieldedTransfer` is given.
public struct UnshieldedTransferInputs {
    public let network: String
    /// The genesis of the chain the Dust state was synced from (its manifest's): what the node is checked against.
    public let genesis: String
    public let request: TransferRequest
    /// The rows of the token type that can be spent now (unspent, not marked by a transfer sent), in the order held.
    public let outputs: [UnshieldedRow]
    /// The same rows and the height they are synced to, as `draftUnshieldedTransfer` takes them.
    public let unshielded: UnshieldedSpend
    /// The chains that can pay, in ascending generation index, each with its value at the declared time; and, in the
    /// same order, each one's coin with both paths and roots. The draft's review names those that pay (`feeChains`).
    public let feeChains: [FeeChain]
    public let dust: [DustFee]
    /// Until when the chain takes the Dust spends: their declared time plus the grace period, seconds since 1970. The
    /// transfer's own limit (`UnshieldedTransferReview.goodUntil`) is the earlier of this and its intent's time to live.
    public let dustGoodUntil: UInt64
    /// The ledger parameters in force, the ledger's tagged serialization (the core's parameters route).
    public let ledgerParameters: [UInt8]
    /// Seconds since 1970; the intent is valid for 30 minutes from it.
    public let now: UInt64
}

/// What an unshielded transfer of `request` takes from the wallet's last read of its unshielded outputs and its last
/// sync, at `now` (seconds since 1970): the web wallet's checks before it drafts one. `parameters` is the core's
/// parameters route as the last sync read it. `unshielded` is nil for a wallet that does not read its unshielded tokens:
/// one opened from a Zswap seed (no unshielded key), or one whose reading of them is off. Throws the first refusal.
public func unshieldedTransferInputs(keys: WalletKeys, unshielded: UnshieldedWallet?, dust: DustWallet?, network: String, parameters: JSONValue?,
                                     request: TransferRequest, now: UInt64) throws -> UnshieldedTransferInputs {
    guard let hex = parameters?["parameters"]?.string else {
        throw WalletError("the server gave no ledger parameters: the fee cannot be priced")
    }
    guard let dust else { throw WalletError("the wallet has no Dust key: it cannot pay a fee") }
    guard let half = unshielded else {
        if try keys.addresses(network: network).unshielded == nil {
            throw WalletError("the wallet has no unshielded key: it was opened from a Zswap seed")
        }
        throw WalletError("this wallet does not read its unshielded tokens: their reading must be turned on before one is sent")
    }
    // The web wallet's checks of the half: served, read without a failure since, read at all.
    if half.served == false {
        throw WalletError("the server does not serve unshielded tokens (mod-unshielded): the wallet cannot tell which outputs are unspent")
    }
    if let problem = half.problem { throw WalletError("the unshielded outputs could not be read: \(problem)") }
    guard let height = half.state.height else { throw WalletError("the wallet's unshielded outputs are not synced yet") }
    guard let dustManifest = dust.state.manifest else { throw WalletError("the wallet has not synced yet") }

    // The outputs, in the order held: the library chooses among them.
    let rows = half.spendable(type: Bytes.hex(request.tokenType)).map(\.row)
    let spend = UnshieldedSpend(
        outputs: try rows.map { row in
            // The routes give numbers up to 2^53 - 1; the ledger's are 32 bits.
            guard let outputNo = UInt32(exactly: row.outputNo) else {
                throw WalletError("the server gave the output \(row.key) a number the ledger does not hold")
            }
            return SpendableOutput(intentHash: Data(try Bytes.fromHex(row.intentHash, length: 32)), outputNo: outputNo,
                                   tokenType: Data(try Bytes.fromHex(row.tokenType, length: 32)), value: row.value, height: UInt64(row.height))
        },
        height: UInt64(height))

    // The fee: every Dust chain that can pay now, as a shielded transfer's; the library chooses among them.
    let pool = try feeChains(keys: keys, wallet: dust)
    guard let first = pool.first else {
        throw WalletError("no Dust coin of this wallet can pay a fee now: it holds none, or each pays a transfer already sent")
    }
    guard let grace = dustManifest.parameters?.dustGracePeriodSeconds else { throw WalletError("the mod-dust manifest has no Dust parameters") }
    let (goodUntil, beyond) = first.ctime.addingReportingOverflow(grace)
    if beyond { throw WalletError("the mod-dust manifest's grace period, \(grace) s, is beyond what a time holds") }
    // A minute in hand for the proof and the block.
    if now > goodUntil || goodUntil - now < 60 {
        throw WalletError("the Dust paths are of \(isoString(milliseconds: Int64(first.ctime) * 1000)), too old for the chain to take a spend dated then: sync again")
    }
    let fees = try dustFees(keys: keys, wallet: dust, pool: pool)
    let ledgerParameters = try Bytes.fromHex(hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex)
    return UnshieldedTransferInputs(network: network, genesis: dustManifest.genesis, request: request, outputs: rows, unshielded: spend,
                                    feeChains: pool, dust: fees, dustGoodUntil: goodUntil, ledgerParameters: ledgerParameters, now: now)
}

/// The unproved transaction of an unshielded transfer and its figures. The transaction's bytes are a secret (see the
/// file's description): they are reached only inside `withTransaction`, and zeroed by `clear()` or when this is released.
public final class DraftedUnshieldedTransfer {
    /// The public figures: the outputs spent, the payment and the change, the fee and the chains that pay it, the limits.
    public let review: UnshieldedTransferReview
    /// What the transfer was built from, all public.
    public let inputs: UnshieldedTransferInputs
    /// The transaction's length in bytes, kept after it is cleared.
    public let size: Int
    private var transaction: Data
    private let lock = NSLock()

    init(review: UnshieldedTransferReview, inputs: UnshieldedTransferInputs, transaction: Data) {
        self.review = review
        self.inputs = inputs
        self.transaction = transaction
        size = transaction.count
    }

    /// The outputs it spends by their names in the wallet ("intent hash/output number", `UnshieldedRow.key`): what is
    /// marked once the node takes it.
    public var outputKeys: [String] { review.outputs.map { "\(Bytes.hex($0.intentHash))/\($0.outputNo)" } }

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

/// Builds the unproved transaction of `inputs` with the Rust library (`draftUnshieldedTransfer` of the bindings), then
/// checks that each output its review spends is one of the rows given, once, with the row's value. The secret keys stay
/// in `keys`.
public func draftUnshieldedTransfer(keys: WalletKeys, inputs: UnshieldedTransferInputs) throws -> DraftedUnshieldedTransfer {
    var draft = try ledgerDraftUnshieldedTransfer(keys, inputs)
    // The bytes move into the holder alone, so that clearing it zeroes the one Swift buffer that holds them (the
    // bindings' own copies are described in the file's header).
    let transaction = draft.transaction
    draft.transaction = Data()
    let drafted = DraftedUnshieldedTransfer(review: draft.review, inputs: inputs, transaction: transaction)
    let given = inputs.outputs.reduce(into: [String: String]()) { $0[$1.key] = $1.value }
    var spent = Set<String>()
    if drafted.review.outputs.isEmpty {
        drafted.clear()
        throw WalletError("the transaction spends no output")
    }
    for (key, output) in zip(drafted.outputKeys, drafted.review.outputs) {
        guard let value = given[key], compareDecimal(value, output.value) == 0, spent.insert(key).inserted else {
            drafted.clear()
            throw WalletError("the transaction spends the output \(key), which is not one of the outputs given once with its value")
        }
    }
    return drafted
}

extension Wallet {
    /// What an unshielded transfer of `request` takes from this wallet, at `now` (seconds since 1970).
    public func unshieldedTransferInputs(_ request: TransferRequest, now: UInt64) throws -> UnshieldedTransferInputs {
        try UmbraWallet.unshieldedTransferInputs(keys: keys, unshielded: unshielded, dust: dust, network: network, parameters: parameters,
                                                 request: request, now: now)
    }

    /// The unproved transaction of an unshielded transfer of `request` from this wallet, at `now` (seconds since 1970).
    public func draftUnshielded(_ request: TransferRequest, now: UInt64) throws -> DraftedUnshieldedTransfer {
        try UmbraWallet.draftUnshieldedTransfer(keys: keys, inputs: try unshieldedTransferInputs(request, now: now))
    }
}

// The bindings' `draftUnshieldedTransfer`, reached from file scope under a name of its own.
private func ledgerDraftUnshieldedTransfer(_ keys: WalletKeys, _ inputs: UnshieldedTransferInputs) throws -> UnshieldedTransferDraft {
    try draftUnshieldedTransfer(keys: keys, unshielded: inputs.unshielded, dust: inputs.dust, networkId: inputs.network, request: inputs.request,
                                ledgerParameters: Data(inputs.ledgerParameters), now: inputs.now)
}
