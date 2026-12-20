// A transfer from the Send sheet, once its review is accepted (Send now): the web wallet's steps, in its order
// (`reviewSend`, then the draft's `finish`, then `submitSend`; `src/wallet.ts` and `src/send/transfer.ts`,
// `umbra-web-client` 3ba6dfb), each shown with its state and its time:
//
// 1. **Sync**, only when the wallet's last sync is more than 3 minutes old or read no ledger parameters (the web
//    wallet's `SYNC_FRESH_MS`). Opening Send starts a sync already (`AppModel.openSend`, specification 00072,
//    FR-013), and Review waits for it: this step runs when that sync failed, or the sheet stayed open over 3 minutes.
//    The parameters are not stored between launches: the fee is priced and the Dust spend dated from a sync this
//    recent.
// 2. **Build**: the coins and their paths, the payment and the change, the fee in Dust; the unproved transaction
//    (`OpenWallet.draft`, in the wallet's line of requests). For an unshielded transfer (NIGHT or another unshielded
//    token), the outputs that can be spent now, the payment and the change, signed with the wallet's unshielded key,
//    and the fee in Dust (`OpenWallet.draftUnshielded`). A NIGHT transfer that costs more to dismiss than the ledger
//    allows is refused here, before any proof, with the draft's reason: any amount one transfer can send (spec 00099,
//    decision 3).
// 3. **Root against the node**: the node's chain is the wallet's and its Zswap root after the last sync's block is the
//    one the coins' paths lead to. An unshielded transfer states no root: **Chain against the node** compares the
//    genesis alone.
// 4. **Prove**, on this device, by the app's one prover (`ProverModel`), the transfer's proofs (an unshielded transfer
//    has one, its Dust spend's). A proof cannot be stopped: Cancel discards its result when it ends, and nothing is
//    submitted.
// 5. **Check**, for an unshielded transfer: the web wallet's check before a submission, the Rust library's
//    `checkWellFormed` (balanced, signed, within the ledger's limits), on this device. A refusal ends the transfer with
//    the ledger's reason, the node not asked. It is the last guard of the ledger's limit the draft checks.
// 6. **Node's verdict**, asked without submitting.
// 7. **Submit**: the coins, or the unshielded outputs, and the Dust chain are marked as spent by the transfer as soon as
//    the node takes it, and it is followed into a block and to finality; the record is kept with the wallet's data
//    (`SentTransfer`).
//
// Then the outcome: accepted (finalized, or in a block), refused (by the node's verdict or at the submission: no coin
// or output stays marked), a failure before the submission (nothing was submitted), cancelled, or unknown (the node did
// not say whether it took it; the record says so). A node that gives no answer within a time fails its step with that
// reason (`withNode`). An expired root (the node's verdict by the ledger's codes, or the Dust spend's time passed before
// the submission) is said, and the transfer is built and proved again from a new sync, twice at most.
//
// One transfer at a time: the Send sheet cannot be closed while one runs. The unproved transaction lives only in the
// `DraftedTransfer` or `DraftedUnshieldedTransfer`, which the prover clears when its request ends; nothing of it is kept
// or shown here. In Debug builds `-UmbraUITestNodeSeconds <n>` shortens the time a node has to answer, and
// `-UmbraUITestStepPause <s>` holds each step that long once it shows as running, so the UI tests can read and
// photograph it.

import Foundation
import PsClient
import SwiftUI
import UmbraClient
import UmbraWallet

/// A step of a transfer, as the Send sheet shows it.
struct TransferStep: Identifiable, Equatable {
    enum Key: String { case sync, build, root, chain, prove, check, verdict, submit }
    enum State: String { case waiting, running, done, failed, skipped }

    let key: Key
    var id: String { key.rawValue }
    var state: State = .waiting
    var ms: Double?
    var note = ""

    var name: String {
        switch key {
        case .sync: return "Sync"
        case .build: return "Build"
        case .root: return "Root against the node"
        case .chain: return "Chain against the node"
        case .prove: return "Prove"
        case .check: return "Check"
        case .verdict: return "Node's verdict"
        case .submit: return "Submit"
        }
    }
}

/// How a transfer ended.
enum TransferOutcome: Equatable {
    /// The node took it: finalized, in a block, or submitted with no block yet.
    case accepted(String)
    /// The node refused it, at its verdict or at the submission.
    case refused(String)
    /// A step before the submission failed: nothing was submitted.
    case failed(String)
    case cancelled
    /// The node did not say whether it took it.
    case unknown(String)

    var text: String {
        switch self {
        case let .accepted(t), let .refused(t), let .failed(t), let .unknown(t): return t
        case .cancelled: return "Cancelled: the proof's result was discarded when it ended. Nothing was submitted, and no coin is marked spent."
        }
    }
}

@MainActor
final class TransferModel: ObservableObject {
    @Published private(set) var steps: [TransferStep] = []
    @Published private(set) var running = false
    @Published private(set) var outcome: TransferOutcome?
    /// The transfer's proving request, as the prover holds it.
    @Published private(set) var proving: UUID?
    @Published private(set) var cancelling = false
    /// What happened between the steps: a root that expired and the transfer built again.
    @Published private(set) var notes: [String] = []
    /// The proved transaction's hash and size, and the record kept.
    @Published private(set) var hash: String?
    @Published private(set) var record: SentTransfer?

    private weak var app: AppModel?
    private weak var prover: ProverModel?

    /// How old the last sync may be for a transfer to be built from it without syncing again: the web wallet's 3 minutes.
    static let freshSyncMilliseconds: Int64 = 3 * 60 * 1000
    /// Builds of one transfer when the root expires: the first and two more.
    static let attempts = 3

    /// The time a node has to answer a step (for a submission, until its first status).
    var answerSeconds: Double {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let i = arguments.firstIndex(of: "-UmbraUITestNodeSeconds"), i + 1 < arguments.count, let s = Double(arguments[i + 1]) { return s }
        #endif
        return 20
    }

    /// Debug builds: a pause at the start of each step, for the UI tests.
    private func pause() async {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let i = arguments.firstIndex(of: "-UmbraUITestStepPause"), i + 1 < arguments.count, let s = Double(arguments[i + 1]) {
            try? await Task.sleep(nanoseconds: UInt64(s * 1e9))
        }
        #endif
    }

    func attach(app: AppModel, prover: ProverModel) {
        self.app = app
        self.prover = prover
    }

    /// Clears the last transfer's steps and outcome; not while one runs.
    func reset() {
        guard !running else { return }
        steps = []
        outcome = nil
        proving = nil
        cancelling = false
        notes = []
        hash = nil
        record = nil
    }

    /// Cancel: before the proofs the transfer stops at the next step; during them the result is discarded when they end.
    func cancel() {
        guard running, !cancelling else { return }
        cancelling = true
        if let id = proving { prover?.cancel(id) }
    }

    /// Send now: runs the transfer of `review` to the node at `node`.
    func send(_ review: SendReview, node: String) {
        guard !running, let app, let prover else { return }
        reset()
        running = true
        Task {
            await run(review, node: node, app: app, prover: prover)
            running = false
            cancelling = false
            proving = nil
            if let next = try? await app.model.handle(.view) { app.take(next) }
        }
    }

    // MARK: - the steps

    private func set(_ key: TransferStep.Key, _ state: TransferStep.State, ms: Double? = nil, note: String? = nil) {
        if let i = steps.firstIndex(where: { $0.key == key }) {
            steps[i].state = state
            if let ms { steps[i].ms = ms }
            if let note { steps[i].note = note }
        } else {
            steps.append(TransferStep(key: key, state: state, ms: ms, note: note ?? ""))
        }
    }

    /// Runs one step, timed; its note from its value. Throws its error, the step marked failed with it.
    private func step<T>(_ key: TransferStep.Key, _ body: () async throws -> T, note: (T) -> String) async throws -> T {
        set(key, .running, note: "")
        await pause()
        let started = Date()
        do {
            let value = try await body()
            set(key, .done, ms: Date().timeIntervalSince(started) * 1000, note: note(value))
            return value
        } catch {
            set(key, .failed, ms: Date().timeIntervalSince(started) * 1000, note: words(error))
            throw error
        }
    }

    /// An error in words, with no full stop at its end: it goes inside a sentence.
    private func words(_ error: Error) -> String {
        switch error {
        case let e as WalletError: return clause(e.message)
        case let PsError.Failed(reason): return clause(reason)
        case let e as NodeRefusal: return clause(e.description)
        default: return clause(message(error))
        }
    }

    private func run(_ review: SendReview, node: String, app: AppModel, prover: ProverModel) async {
        let request = TransferRequest(tokenType: Data((try? Bytes.fromHex(review.type, length: 32)) ?? []), amount: review.amount, to: review.to)
        var forceSync = false
        for attempt in 1...Self.attempts {
            if attempt > 1 {
                // A new round of steps after the root expired; the earlier ones stay in the notes.
                steps = []
            }
            switch await once(request, review: review, node: node, app: app, prover: prover, forceSync: forceSync) {
            case let .ended(outcome):
                self.outcome = outcome
                return
            case let .expired(reason):
                if attempt == Self.attempts {
                    outcome = .failed("The root expired again (\(reason)) after \(Self.attempts) builds: nothing was submitted. Try again later.")
                    return
                }
                notes.append("The transfer was built against a state the chain has moved past: \(reason). It is built and proved again from a new sync.")
                forceSync = true
            }
        }
    }

    private enum Round {
        case ended(TransferOutcome)
        case expired(String)
    }

    /// One build of the transfer, from the sync to the submission.
    private func once(_ request: TransferRequest, review: SendReview, node: String, app: AppModel, prover: ProverModel, forceSync: Bool) async -> Round {
        // 1. A sync, when the last one is not recent or read no parameters.
        let held: (syncedAt: Int64?, parameters: Bool, now: Int64)
        do {
            held = try await app.model.inLine { ($0.syncedAt, $0.hasParameters, $0.transferNow()) }
        } catch {
            return .ended(.failed("No wallet is open: \(words(error))."))
        }
        if forceSync || held.syncedAt.map({ currentMilliseconds() - $0 > Self.freshSyncMilliseconds }) ?? true || !held.parameters {
            set(.sync, .running)
            await pause()
            let started = Date()
            await app.sync()
            let ms = Date().timeIntervalSince(started) * 1000
            if !app.error.isEmpty {
                set(.sync, .failed, ms: ms, note: app.error)
                return .ended(.failed("The sync before the transfer failed: \(clause(app.error)). Nothing was submitted."))
            }
            set(.sync, .done, ms: ms, note: forceSync ? "a new sync, for new paths" : "the last sync was older than 3 minutes")
        }
        if cancelling { return .ended(.cancelled) }

        // 2. The unproved transaction.
        let draft: Draft
        do {
            draft = try await step(.build, {
                switch review.kind {
                case .shielded:
                    return Draft.shielded(try await app.model.inLine { w in try w.draft(request, now: UInt64(w.transferNow() / 1000)) })
                case .unshielded:
                    return Draft.unshielded(try await app.model.inLine { w in try w.draftUnshielded(request, now: UInt64(w.transferNow() / 1000)) })
                }
            }, note: { $0.buildNote })
        } catch {
            return .ended(.failed("The transfer could not be built: \(words(error)). Nothing was submitted."))
        }
        // Whatever happens next, the unproved transaction does not outlive this round.
        defer { draft.clear() }
        let proofs = draft.proofs
        let noun = draft.noun
        if cancelling { return .ended(.cancelled) }

        // 3. The root against the node; for an unshielded transfer, which states no root, the node's chain alone.
        let genesis = app.view?.genesis ?? ""
        switch draft {
        case let .shielded(d):
            let r = d.review
            do {
                try await step(.root, {
                    try await withNode(node, answerWithin: answerSeconds) { n, _ in
                        try await checkRoot(n, genesis: genesis, height: Int(r.rootHeight), root: [UInt8](r.root))
                    }
                }, note: { _ in "the node's Zswap root after height \(int(Int(r.rootHeight))) is the wallet's" })
            } catch {
                return .ended(.failed("The root could not be checked against the node: \(words(error)). Nothing was proved or submitted."))
            }
        case let .unshielded(d):
            // The genesis of the Dust state the transfer was drafted from: a server may serve no shielded module.
            let chain = d.inputs.genesis
            do {
                try await step(.chain, {
                    try await withNode(node, answerWithin: answerSeconds) { n, _ in try await checkGenesis(n, genesis: chain) }
                }, note: { _ in "the node's chain is the wallet's (genesis \(chain.prefix(16))…)" })
            } catch {
                return .ended(.failed("The node's chain could not be checked: \(words(error)). Nothing was proved or submitted."))
            }
        }
        if cancelling { return .ended(.cancelled) }

        // 4. The proofs, on this device.
        set(.prove, .running, note: "\(plural(proofs, "proof")) on this device")
        await pause()
        let started = Date()
        let id = prover.proveTransfer(draft.unproved, label: draft.label, proofs: proofs)
        proving = id
        if cancelling { prover.cancel(id) }
        let ended = await prover.ended(id)
        proving = nil
        let ms = ended?.seconds.map { $0 * 1000 } ?? Date().timeIntervalSince(started) * 1000
        guard let ended, ended.state == .done, let proved = ended.proved, let hash = ended.hash else {
            if ended?.state == .cancelled || cancelling {
                set(.prove, .skipped, ms: ms, note: "cancelled: the result was discarded when the proofs ended")
                return .ended(.cancelled)
            }
            let reason = clause(ended?.error ?? "the prover gave no result")
            set(.prove, .failed, ms: ms, note: reason)
            return .ended(.failed("The proof failed: \(reason). Nothing was submitted, and no \(noun) is marked spent."))
        }
        set(.prove, .done, ms: ms, note: "\(plural(proofs, "proof")), \(plural(ended.threads, "thread")), \(bytes(proved.count)) proved and bound")
        self.hash = hash
        if cancelling { return .ended(.cancelled) }

        // 5. An unshielded transfer: the web wallet's check before a submission, on this device. Its refusal is the
        //    ledger's reason, said as it is; a transfer over the ledger's limit on the time to dismiss was refused by the
        //    draft already.
        if case let .unshielded(d) = draft {
            let network = d.inputs.network
            let parameters = Data(d.inputs.ledgerParameters)
            let checkedAt = (try? await app.model.inLine { $0.transferNow() }) ?? currentMilliseconds()
            // Past its limit after the proofs, the transfer is built again from a new sync, as at the submission.
            if (try? checkStillGood(goodUntil: draft.goodUntil, now: checkedAt)) == nil {
                set(.check, .failed, note: "past the time the chain takes it")
                return .expired("it is past the time the chain takes it")
            }
            do {
                try await step(.check, {
                    let now = UInt64(checkedAt / 1000)
                    try await Task.detached {
                        try checkWellFormed(proved: proved, networkId: network, ledgerParameters: parameters, now: now)
                    }.value
                }, note: { _ in "well formed: balanced, signed and within the ledger's limits" })
            } catch {
                return .ended(.failed("The check before the node refused the transaction: \(words(error)). Nothing was submitted, and no output is "
                    + "marked spent."))
            }
            if cancelling { return .ended(.cancelled) }
        }

        // 6. The node's verdict, nothing submitted.
        let bytes = [UInt8](proved)
        let verdict: String?
        do {
            verdict = try await step(.verdict, {
                try await withNode(node, answerWithin: answerSeconds) { n, _ in try await nodeVerdict(n, transaction: bytes) }
            }, note: { v in v.map { "the node would refuse it: \($0)" } ?? "the node would take it now (asked without submitting)" })
        } catch {
            return .ended(.failed("The node's verdict could not be read: \(words(error)). Nothing was submitted."))
        }
        if let verdict {
            if let reason = expiredReason(verdict: verdict) {
                set(.verdict, .failed)
                return .expired("the node's verdict is \(verdict): \(reason)")
            }
            set(.verdict, .failed)
            return .ended(.refused("The node would refuse the transaction (\(verdict)). Nothing was submitted, and no \(noun) is marked spent."))
        }
        if cancelling { return .ended(.cancelled) }

        // 7. The submission, which cannot be undone.
        let walletNow = (try? await app.model.inLine { $0.transferNow() }) ?? currentMilliseconds()
        do {
            try checkStillGood(goodUntil: draft.goodUntil, now: walletNow)
        } catch {
            set(.submit, .failed, note: words(error))
            // An unshielded transfer's limit is its intent's time to live when that comes before its Dust spend's.
            return .expired(review.kind == .unshielded ? "it is past the time the chain takes it" : "its Dust spend is past the time the chain takes it")
        }
        return await submit(bytes, hash: hash, draft: draft, form: review, node: node, app: app)
    }

    private func submit(_ bytes: [UInt8], hash: String, draft: Draft, form: SendReview, node: String, app: AppModel) async -> Round {
        let positions = draft.positions
        let outputs = draft.outputs
        let chain = draft.feeChain
        let noun = draft.noun
        // What sees them spent: a sync, or for unshielded outputs a read of their routes (at a sync, or by the topic).
        let seen = form.kind == .unshielded ? "the wallet sees them spent" : "a sync sees them spent"
        var record = SentTransfer(hash: hash, at: isoString(milliseconds: currentMilliseconds()), kind: form.kind == .unshielded ? "unshielded" : nil,
                                  type: form.type, amount: form.amount, to: form.to, fee: draft.fee, feeChain: chain,
                                  goodUntil: isoString(milliseconds: Int64(draft.goodUntil) * 1000), status: .unknown,
                                  positions: positions, outputs: outputs.isEmpty ? nil : outputs, change: draft.change)
        let taken = Taken()
        set(.submit, .running, note: "sent to the node")
        await pause()
        let started = Date()
        func ms() -> Double { Date().timeIntervalSince(started) * 1000 }
        do {
            let submission = try await withNode(node, answerWithin: answerSeconds) { n, answered in
                try await submitTransaction(n, transaction: bytes, onStatus: { status in
                    answered()
                    let first = taken.take()
                    Task { @MainActor in
                        self.set(.submit, .running, note: status)
                        if first {
                            // The node took it: the coins or outputs and the chain it spends are marked, so they are not offered
                            // again.
                            taken.marking = Task {
                                try? await app.model.inLine { try $0.markSent(hash, positions: positions, outputs: outputs, chain: chain) }
                            }
                        }
                    }
                })
            }
            await taken.marked()
            record.status = submission.finalized != nil ? .finalized : submission.inBlock != nil ? .inBlock : .submitted
            record.inBlock = submission.inBlock.map { SentBlock(hash: $0.hash, height: $0.height) }
            record.finalized = submission.finalized.map { SentBlock(hash: $0.hash, height: $0.height) }
            record.toInBlockMs = submission.toInBlockMs
            record.toFinalizedMs = submission.toFinalizedMs
            await keep(record, app: app)
            let text: String
            if let f = submission.finalized {
                text = "Accepted: finalized in block \(int(f.height)). Its \(noun)s show as sent until \(seen)."
            } else if let b = submission.inBlock {
                text = "Accepted: in block \(int(b.height)), not finalized within 3 minutes. Its \(noun)s show as sent until \(seen)."
            } else {
                text = "Submitted: the node took it; no block yet."
            }
            set(.submit, .done, ms: ms(), note: record.status.rawValue + (record.height.map { " at height \(int($0))" } ?? ""))
            return .ended(.accepted(text))
        } catch {
            await taken.marked()
            let reason = words(error)
            record.error = reason
            if error is NodeRefusal || reason.range(of: #"reports the transaction as (invalid|dropped|usurped)"#, options: .regularExpression) != nil {
                // Refused, or dropped by the node: nothing was spent; the marks come off.
                record.status = .refused
                _ = try? await app.model.inLine { try $0.markSent(nil, positions: positions, outputs: outputs, chain: chain) }
                await keep(record, app: app)
                set(.submit, .failed, ms: ms(), note: reason)
                return .ended(.refused("The node refused the transaction: \(reason). No \(noun) is marked spent."))
            }
            record.status = taken.wasTaken ? .submitted : .unknown
            await keep(record, app: app)
            set(.submit, .failed, ms: ms(), note: reason)
            if taken.wasTaken {
                return .ended(.unknown("The node took the transaction, then stopped answering: \(reason). Its \(noun)s stay marked as sent until "
                    + "\(seen), or until the chain can no longer take it."))
            }
            return .ended(.unknown("The node did not answer the submission: \(reason). It may or may not reach the chain; its \(noun)s are not "
                + "marked, and the record says so."))
        }
    }

    private func keep(_ record: SentTransfer, app: AppModel) async {
        self.record = record
        _ = try? await app.model.inLine { try $0.record(record) }
    }
}

/// Whether the node took a submission (its first status), and the marking that follows.
private final class Taken: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    var marking: Task<Void, Never>? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    private var stored: Task<Void, Never>?

    /// True the first time.
    func take() -> Bool {
        lock.withLock {
            if taken { return false }
            taken = true
            return true
        }
    }

    var wasTaken: Bool { lock.withLock { taken } }

    /// Waits for the marking, if the node took the transaction.
    func marked() async {
        // The marking is started on the main actor just after the first status: give it the moment to start.
        for _ in 0..<50 where wasTaken && marking == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        await marking?.value
    }
}

/// The proofs a transfer takes: one for each coin spent, one for each new coin (the payment and the change), one for
/// the Dust spend that pays the fee.
func transferProofs(_ r: TransferReview) -> Int {
    r.inputs.count + (r.change == nil ? 1 : 2) + 1
}

/// A round's draft: a shielded transfer's or an unshielded one's, and what the steps after it read of it.
private enum Draft {
    case shielded(DraftedTransfer)
    case unshielded(DraftedUnshieldedTransfer)

    /// What the prover takes, and clears when its request ends.
    var unproved: UnprovedTransaction {
        switch self {
        case let .shielded(d): return d
        case let .unshielded(d): return d
        }
    }

    func clear() { unproved.clear() }

    /// What it spends, in a word.
    var noun: String {
        if case .unshielded = self { return "output" }
        return "coin"
    }

    /// Its proofs: a shielded transfer's (`transferProofs`); an unshielded transfer's outputs are signed, not proved, so
    /// it has its Dust spend's alone.
    var proofs: Int {
        switch self {
        case let .shielded(d): return transferProofs(d.review)
        case .unshielded: return 1
        }
    }

    /// The prover's name for it.
    var label: String {
        switch self {
        case let .shielded(d): return "a transfer of \(plural(d.review.inputs.count, "coin"))"
        case let .unshielded(d): return "a transfer of \(plural(d.review.outputs.count, "unshielded output"))"
        }
    }

    /// What the step Build found.
    var buildNote: String {
        switch self {
        case let .shielded(d):
            let r = d.review
            return "\(plural(r.inputs.count, "coin")) spent against the root of height \(int(Int(r.rootHeight))); "
                + "\(r.change == nil ? "no change" : "change back to this wallet"); fee \(dust(r.fee)) DUST from chain \(r.feeChain)"
        case let .unshielded(d):
            let r = d.review
            return "\(plural(r.outputs.count, "output")) spent, each signed with the unshielded key; "
                + "\(r.change == nil ? "no change" : "change back to this wallet"); fee \(dust(r.fee)) DUST from chain \(r.feeChain)"
        }
    }

    var fee: String {
        switch self {
        case let .shielded(d): return d.review.fee
        case let .unshielded(d): return d.review.fee
        }
    }

    var feeChain: Int {
        switch self {
        case let .shielded(d): return Int(d.review.feeChain)
        case let .unshielded(d): return Int(d.review.feeChain)
        }
    }

    /// Until when the chain takes it, seconds since 1970: for an unshielded transfer the earlier of its Dust spend's
    /// limit and its intent's time to live.
    var goodUntil: UInt64 {
        switch self {
        case let .shielded(d): return d.review.goodUntil
        case let .unshielded(d): return d.review.goodUntil
        }
    }

    var change: String? {
        switch self {
        case let .shielded(d): return d.review.change
        case let .unshielded(d): return d.review.change
        }
    }

    /// The coins it spends, by position; none for an unshielded transfer.
    var positions: [Int] {
        if case let .shielded(d) = self { return d.review.inputs.map { Int($0.position) } }
        return []
    }

    /// The unshielded outputs it spends, by their names in the wallet; none for a shielded transfer.
    var outputs: [String] {
        if case let .unshielded(d) = self { return d.outputKeys }
        return []
    }
}

/// Specks as DUST, 6 decimals, as the web wallet's draft note writes them.
func dust(_ specks: String) -> String {
    dustText(specks: specks)
}

/// A reason without the full stops at its end, to sit inside a sentence.
func clause(_ text: String) -> String {
    var t = text
    while t.hasSuffix(".") { t.removeLast() }
    return t
}
