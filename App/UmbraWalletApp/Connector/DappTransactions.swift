// The connector's transactions (spec 00099, Part 4), as the web wallet's `makeTransfer`, `balanceUnsealedTransaction`
// and `submitTransaction` answer them (`src/connector/service.ts`, `src/send/balance.ts`):
//
// - `makeTransfer`: one shielded output, drafted from the wallet's last sync, approved, proved and bound on this device,
//   handed back unsubmitted.
// - `balanceUnsealedTransaction`: the page's proven, unbound transaction with its Dust fee paid by an intent of its own
//   (the Rust library's `draftDappFee`), approved with what it does and costs, the fee intent proved, merged, bound and
//   checked as well formed (contract proofs not verified, as the web wallet checks), handed back unsubmitted. The Dust
//   the transaction carries pays its part of the fee (spec 00105, Decision 6); when it pays all of it, there is no intent:
//   nothing is proved or held, and the transaction is bound alone.
//
// Before either draft, every coin it spends and every Dust chain that can pay its fee is synced, however recent the last
// sync, in the draft's own request of the wallet's line (`WalletModel.draftSynced`, Decision 8 of spec 00105); what is
// still not synced after 3 syncs refuses the call, `InternalError`, counted, as the page is not told the positions of
// the wallet's coins or the indexes of its Dust chains (`NotSynced.forPage`). A fee the Dust the transaction carries
// pays whole takes no chain, so it is drafted first, with no sync, though a chain is not synced
// (`draftDappBalanceBeforeSync`, as the web wallet's `draftBalance`); only a fee that takes a chain waits for the
// syncs, and when they leave a chain not synced it is priced once more against the carried Dust (`draftDappFeeSyncing`).
// A Dust registration whose allowance lets its NIGHT pay part of the fee is counted from this wallet's unshielded rows,
// at the draft and at the check; the rows the draft counts are read first where the wallet lacks their block time or
// flag (`draftConnectorDappFee`, spec 00105, Decisions 10 and 11), and a read that fails refuses `InternalError`.
// - `submitTransaction`: to Config's node; a transaction this connection was not handed asks for an approval first.
//
// What a transaction handed back spends stays held across Send and the connector: the coins and the Dust chain carry its
// hash and it is kept with the transfers (verdict `returned`, the page's origin), so neither Send nor another call
// offers them again until a sync sees them spent or the chain can no longer take it; a node's refusal of its submission
// does not free them, since the page keeps the bytes. A draft refused or failed holds nothing: the calls that build a
// transaction run one at a time, so no other draft takes the same coins meanwhile.

import Foundation
import PsClient
import UmbraClient
import UmbraWallet

extension DappSession {
    /// One shielded output, built, proved and its fee paid, returned unsubmitted after an approval.
    func makeTransfer(_ call: ConnectorCall, _ document: ConnectorDocument, _ connection: DappConnection) async throws -> PageValue {
        guard case let .array(outputs) = call.arg(0) else { throw ConnectorError(.invalidRequest, "makeTransfer takes a list of outputs") }
        if call.arg(1)["payFees"] == .bool(false) {
            throw ConnectorError(.invalidRequest, ConnectorAPI.notImplementedReason("makeTransfer with payFees: false"))
        }
        if outputs.isEmpty { throw ConnectorError(.invalidRequest, "makeTransfer needs one output") }
        if outputs.count > 1 { throw ConnectorError(.invalidRequest, ConnectorAPI.notImplementedReason("makeTransfer with \(outputs.count) outputs")) }
        guard case .object = outputs[0] else { throw ConnectorError(.invalidRequest, "an output of makeTransfer is an object") }
        let output = outputs[0]
        let kind = output["kind"] ?? .undefined
        if kind == .string("unshielded") {
            throw ConnectorError(.invalidRequest, ConnectorAPI.notImplementedReason("makeTransfer with an unshielded output"))
        }
        guard kind == .string("shielded") else {
            throw ConnectorError(.invalidRequest, "an output's kind is shielded or unshielded, not \(kind.text)")
        }
        guard let type = output["type"]?.string, type.count == 64, let typeBytes = try? Bytes.fromHex(type, length: 32) else {
            throw ConnectorError(.invalidRequest, "an output's type is a token type of 64 hex digits")
        }
        guard case let .bigint(value)? = output["value"], !value.hasPrefix("-"), value.contains(where: { $0 != "0" }) else {
            throw ConnectorError(.invalidRequest, "an output's value is a positive bigint")
        }
        guard let recipient = output["recipient"]?.string else {
            throw ConnectorError(.invalidRequest, "an output's recipient is a shielded address")
        }
        if let problem = shieldedAddressProblem(recipient, network: connection.network) {
            throw ConnectorError(.invalidRequest, "the recipient is not a shielded address of \(connection.network): \(clause(problem))")
        }
        let amount = String(value.drop(while: { $0 == "0" }))
        let to = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let app, let prover else { throw ConnectorError(.disconnected, "the wallet closed") }

        let turn = try await building.take()
        defer { building.give(turn) }
        let mine = epoch
        try refuseWhileSending()
        _ = try await syncedView()
        let request = TransferRequest(tokenType: Data(typeBytes), amount: amount, to: to)
        let draft: DraftedTransfer
        do {
            draft = try await app.model.draftSynced(request) { w in try w.draft(request, now: UInt64(w.transferNow() / 1000)) }
        } catch let e as NotSynced {
            throw ConnectorError(.internalError, "the coins this transfer uses could not be synced: \(e.forPage)")
        } catch {
            let reason = clause(connectorReason(error))
            // The coin choice's words, as the web wallet's `checkTransfer` reads them.
            if reason.range(of: #"^the coins that can be spent now hold \d+, less than \d+$"#, options: .regularExpression) != nil {
                throw ConnectorError(.insufficientFunds, "the wallet's coins that can be spent now do not hold \(amount) of the token \(type.lowercased())")
            }
            throw ConnectorError(reason.contains("no Dust coin of this wallet can pay a fee") ? .insufficientFunds : .internalError, reason)
        }
        defer { draft.clear() }
        try stillCurrent(mine)
        let r = draft.review
        try await approve(document, "Transfer", [
            "\(document.origin) asks this wallet to build a transfer and hand it back unsubmitted.",
            "Pays \(amount) base units of the token \(type.lowercased()) to \(to).",
            "The fee is \(dappDustText(r.fee)) DUST, paid from this wallet.",
        ])
        try stillCurrent(mine)
        let (proved, hash) = try await proveForDapp(draft, label: "a dApp's transfer of \(plural(r.inputs.count, "coin"))",
                                                    proofs: transferProofs(r), mine: mine, prover: prover)
        // The chain takes it until the earlier of the Dust spend's limit and the intent's time to live: past it after the
        // approval and the proof, nothing is handed back or held.
        let limit = min(r.goodUntil, r.ttl)
        let now = (try? await app.model.inLine { $0.transferNow() }) ?? currentMilliseconds()
        try stillCurrent(mine)
        if now > Int64(limit) * 1000 {
            throw ConnectorError(.internalError, "the transfer passed the time the chain takes it while it waited for its approval and proof: ask again")
        }
        var record = SentTransfer(hash: hash, at: isoString(milliseconds: currentMilliseconds()), type: type.lowercased(), amount: amount, to: to,
                                  fee: r.fee, feeChains: r.feeChains.map { Int($0.chain) }, goodUntil: isoString(milliseconds: Int64(limit) * 1000),
                                  status: .returned, positions: r.inputs.map { Int($0.position) }, change: r.change)
        record.dapp = document.origin
        try await hold(record, mine: mine)
        if self.connection?.id == connection.id { self.connection?.returned.insert(proved) }
        return .object(["tx": .string(Bytes.hex(proved))])
    }

    /// The page's proven, unbound transaction with its Dust fee paid by an intent of its own, bound, returned unsubmitted
    /// as hex without `0x` after an approval that shows what it does and costs.
    func balanceUnsealedTransaction(_ call: ConnectorCall, _ document: ConnectorDocument, _ connection: DappConnection) async throws -> PageValue {
        guard case let .string(text) = call.arg(0), let bytes = transactionHex(text) else {
            throw ConnectorError(.invalidRequest, "balanceUnsealedTransaction takes a serialized transaction as hex")
        }
        if call.arg(1)["payFees"] == .bool(false) {
            throw ConnectorError(.invalidRequest, ConnectorAPI.notImplementedReason("balanceUnsealedTransaction with payFees: false"))
        }
        guard let app, let prover else { throw ConnectorError(.disconnected, "the wallet closed") }

        let turn = try await building.take()
        defer { building.give(turn) }
        let mine = epoch
        try refuseWhileSending()
        _ = try await syncedView()
        // First with the wallet as it is: when its Dust is not synced, only a fee the Dust the transaction carries pays
        // whole, which takes no chain; any other fee is drafted again after the syncs for the Dust's paths, and, if they
        // leave a chain not synced, priced once more against the carried Dust under the parameters they read. The NIGHT
        // rows the draft counts toward an allowance are read first where they lack a field, and once more after a
        // refusal above what they generated; the syncs of every draft count against the one bound.
        let model = app.model
        let draft = try await draftConnectorDappFee(
            beforeSync: { try await model.inLine { w in try w.draftDappBalanceBeforeSync(bytes, now: UInt64(w.transferNow() / 1000)) } },
            synced: { after in
                try await model.draftSyncedCounting(nil, after: after) { w in Result { try w.draftDappBalance(bytes, now: UInt64(w.transferNow() / 1000)) } }
            },
            read: { since, catchUp in try await model.readNightRows(bytes, since: since, catchUp: catchUp) })
        defer { draft.clear() }
        try stillCurrent(mine)
        let r = draft.review
        try await approve(document, "Balance a transaction", [
            dappBalanceRequestText(origin: document.origin, review: r),
        ] + r.deploys.map { "Deploys the contract \($0)." } + r.calls.map { "Calls \(entryPointText($0.entryPoint)) on the contract \($0.address)." } + [
            "\(dappFeeText(r)) No other token leaves this wallet or comes back to it.",
        ])
        try stillCurrent(mine)
        // Nothing to prove when the Dust the transaction carries pays the whole fee: the transaction is sealed alone.
        var provedFee: Data?
        if draft.proves {
            provedFee = try await proveForDapp(draft, label: "the fee of a dApp's transaction", proofs: r.feeChains.count, mine: mine, prover: prover).0
        }
        let sealed: SealedBalance
        do {
            sealed = try await Task.detached { [provedFee] in try draft.seal(provedFee: provedFee) }.value
            let now = UInt64(try await app.model.inLine { $0.transferNow() } / 1000)
            try await Task.detached { try draft.check(sealed, now: now) }.value
        } catch {
            throw connectorError(error)
        }
        try stillCurrent(mine)
        // Held until the earlier of the Dust spends' limit and the transaction's first time to live; a fee the Dust the
        // transaction carries pays holds no chain, and the record keeps none.
        let goodUntil = min(r.goodUntil, sealed.earliestTtl)
        var record = SentTransfer(hash: sealed.hash, at: isoString(milliseconds: currentMilliseconds()), kind: "fee", type: "", amount: "0",
                                  to: document.origin, fee: r.fee, feeChains: r.feeChains.map { Int($0.chain) },
                                  goodUntil: isoString(milliseconds: Int64(goodUntil) * 1000),
                                  status: .returned, positions: [], change: nil)
        record.dapp = document.origin
        try await hold(record, mine: mine)
        if self.connection?.id == connection.id { self.connection?.returned.insert(sealed.transaction) }
        return .object(["tx": .string(Bytes.hex(sealed.transaction))])
    }

    /// Submits to Config's node. A transaction this connection's calls returned goes at once; any other asks for an
    /// approval first. The node's refusal is `InvalidRequest` in the node's words.
    func submitTransaction(_ call: ConnectorCall, _ document: ConnectorDocument, _ connection: DappConnection) async throws -> PageValue {
        guard case let .string(text) = call.arg(0), let bytes = transactionHex(text) else {
            throw ConnectorError(.invalidRequest, "submitTransaction takes a serialized transaction as hex")
        }
        guard let app else { throw ConnectorError(.disconnected, "the wallet closed") }
        let mine = epoch
        if !connection.returned.contains(bytes) {
            try await approve(document, "Submit a transaction", [
                "\(document.origin) asks to submit a transaction of \(int(bytes.count)) bytes that this wallet did not build for it.",
                "The wallet cannot show what it does; submit it only if you trust this page.",
            ])
        }
        try stillCurrent(mine)
        let node = app.config.node.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !node.isEmpty else { throw ConnectorError(.internalError, "no node is set to submit to") }
        let hash = try? transactionHash(proved: bytes)
        let held = try? await app.model.inLine { w in try w.currentState(version: 0, scanSetup: nil).view.sent.first { $0.hash == hash } }
        do {
            let submission = try await withNode(node, answerWithin: 20) { n, answered in
                // Checked again right before the bytes go: the document, the session and the wallet may have ended
                // while the wallet's queue or the node's connection made this wait.
                try await self.stillAllowed(mine, connection)
                return try await PsClientNode.submit(n, Array(bytes), answered)
            }
            if var record = held ?? nil {
                record.status = submission.finalized != nil ? .finalized : submission.inBlock != nil ? .inBlock : .submitted
                record.inBlock = submission.inBlock.map { SentBlock(hash: $0.hash, height: $0.height) }
                record.finalized = submission.finalized.map { SentBlock(hash: $0.hash, height: $0.height) }
                record.toInBlockMs = submission.toInBlockMs
                record.toFinalizedMs = submission.toFinalizedMs
                await keepOnConnectionWallet(record, connection)
            }
            return .undefined
        } catch let error as ConnectorError {
            throw error
        } catch {
            // A refusal leaves what the transaction holds held, as the web wallet does: the page still has the bytes
            // and may submit them again, so its coins are free only once a sync sees them spent or the chain can no
            // longer take it.
            // A failed lookup of its block, or no block in time, is taken by its type before its words: not a refusal.
            let reason = clause(connectorReason(error))
            if submissionRefused(error) { throw ConnectorError(.invalidRequest, reason) }
            throw ConnectorError(.internalError, reason)
        }
    }

    // MARK: - shared steps

    /// Not while the Send sheet sends a transfer: both would draw on the same coins and Dust.
    private func refuseWhileSending() throws {
        if transfer?.running == true {
            throw ConnectorError(.internalError, "the wallet is sending a transfer from its Send sheet: ask again when it ends")
        }
    }

    /// Proves `unproved` with the app's prover after the requests before it; the result is dropped if the document ended
    /// meanwhile.
    private func proveForDapp(_ unproved: UnprovedTransaction, label: String, proofs: Int, mine: Int,
                              prover: ProverModel) async throws -> (Data, String) {
        let id: UUID
        if let fee = unproved as? DraftedDappBalance {
            id = prover.proveForDapp(fee, label: label, proofs: proofs)
        } else {
            id = prover.proveTransfer(unproved, label: label, proofs: proofs)
        }
        proving.insert(id)
        let ended = await prover.ended(id)
        proving.remove(id)
        try stillCurrent(mine)
        guard let ended, ended.state == .done, let proved = ended.proved, let hash = ended.hash else {
            throw ConnectorError(.internalError, "the proof failed: \(clause(ended?.error ?? "the prover gave no result")); nothing was handed back")
        }
        return (proved, hash)
    }

    /// Holds what a transaction handed back spends: its record kept, then its coins and Dust chains marked with its hash
    /// (in that order: marks that no record names would stay until a Full Sync). Nothing is held for a document that
    /// ended while this waited on the wallet's queue. One that ends between the hold and the reply keeps it held until
    /// the transaction's limit, as one never submitted.
    private func hold(_ record: SentTransfer, mine: Int) async throws {
        guard let app else { throw ConnectorError(.disconnected, "the wallet closed") }
        try stillCurrent(mine)
        let (life, moved) = (self.life, Self.moved)
        do {
            try await app.model.inLine { w in
                guard !life.ended else { throw ConnectorError(.disconnected, moved) }
                try w.record(record)
                try w.markSent(record.hash, positions: record.positions, outputs: [], chains: record.feeChains ?? [])
            }
        } catch let error as ConnectorError {
            throw error
        } catch {
            throw ConnectorError(.internalError, "what the transaction spends could not be held: \(clause(connectorReason(error)))")
        }
        Task { await self.showChanges() }
        try stillCurrent(mine)
    }

    /// Keeps a record's news (the node's answer) on the connection's wallet only: not on a wallet opened since.
    private func keepOnConnectionWallet(_ record: SentTransfer, _ connection: DappConnection) async {
        guard let app else { return }
        let (walletId, network) = (connection.walletId, connection.network)
        _ = try? await app.model.inLine { w in
            let view = try w.currentState(version: 0, scanSetup: nil).view
            guard view.walletId == walletId, view.network == network else { return }
            try w.record(record)
        }
        await showChanges()
    }

    /// The wallet's screens show what a call changed (a hold, a record), as after a transfer of the Send sheet; not once
    /// the wallet closed.
    private func showChanges() async {
        guard let app, app.state != nil, let next = try? await app.model.handle(.view), app.state != nil else { return }
        app.take(next)
    }
}

/// An entry point as an approval shows it: its name, or the hex of its bytes (`0x…`) when the name holds a character
/// that is not shown as itself (a control, format or line-breaking character), which could change how the approval
/// reads.
func entryPointText(_ name: String) -> String {
    let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned]
    guard !name.isEmpty, name.unicodeScalars.contains(where: { hidden.contains($0.properties.generalCategory) }) else { return name }
    return "0x" + Bytes.hex(Data(name.utf8))
}

/// A transaction's hex as the web wallet takes it, `0x` or not; nil for text that is not whole bytes of hex.
func transactionHex(_ text: String) -> Data? {
    let digits = text.hasPrefix("0x") ? String(text.dropFirst(2)) : text
    guard !digits.isEmpty, digits.count % 2 == 0, digits.allSatisfy(\.isHexDigit), let bytes = try? Bytes.fromHex(digits.lowercased()) else {
        return nil
    }
    return Data(bytes)
}

/// The node's submission, reached under a name of its own (the session's method has the same name).
enum PsClientNode {
    static func submit(_ node: NodeConnection, _ bytes: [UInt8], _ answered: @escaping @Sendable () -> Void) async throws -> Submission {
        try await submitTransaction(node, transaction: bytes, onStatus: { _ in answered() })
    }
}
