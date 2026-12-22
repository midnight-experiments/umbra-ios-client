// The Send sheet: the web wallet's form (`sendSheet` in `src/ui/main.ts`): the token with what can be sent now, the
// address to send to, the amount with Max, and Review, which checks them. The token chosen gives the transfer's kind:
// a shielded token's coins go to a shielded address; an unshielded token's outputs (NIGHT and others, marked
// "unshielded") go to an unshielded address, and are offered only while the Wallet screen's switch has the wallet read
// them: with it off the form says so, and Send never turns it on. Beside a shielded address, a button opens the app's
// fixed address book (`AddressBook` in the package), which holds shielded addresses only: the entries of the wallet's
// network but its own address, each its name and its address shortened; a choice puts the whole address in the field,
// in place of what it held. With no entry left, no button. Nothing is added to the book, changed or removed in the app.
// Opening the sheet starts a sync (specification 00072, FR-013): the form says so while it runs, Review waits for it,
// and a sync that failed is said with its reason (Send now then syncs first when the last sync that passed is over 3
// minutes old). The review shows the figures that need no proof (the amount, where it goes, the coins or outputs the
// transfer would spend and the change back to the wallet) and what sending will take on this device: the number of
// proofs and a time for them from the last proof made here, or that none was made yet. The prover's material must be
// held first: the review says so and downloads it (from Config's source) before Send now can be pressed; a node must be
// set in Config, where the transfer is submitted.
//
// Send now runs the transfer (`TransferModel`): each step (sync when needed, build, the root or, for an unshielded
// transfer, the chain against the node, prove, for an unshielded transfer the check before the node, the node's
// verdict, submit) with its state, its time and what it found; the transaction's hash once proved; then the outcome and
// the record kept. A proof cannot be stopped: Cancel during the proofs says the proof is still ending, and
// its result is discarded. While a transfer runs the sheet cannot be closed, so a second one cannot start.

import SwiftUI
import UmbraWallet

struct SendSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var prover: ProverModel
    @EnvironmentObject var transfer: TransferModel
    @Environment(\.dismiss) private var dismiss
    /// Whether the address book's list is open.
    @State private var bookOpen = false

    var body: some View {
        NavigationStack {
            Group {
                if let view = model.view {
                    if let review = model.send.review, transfer.running || transfer.outcome != nil {
                        sending(review)
                    } else if model.send.reviewing, let review = model.send.review {
                        reviewForm(review, view: view)
                    } else {
                        form(view)
                    }
                }
            }
            .navigationTitle(transfer.running || transfer.outcome != nil ? "Sending" : model.send.reviewing ? "Review" : "Send")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(transfer.running)
                        .accessibilityIdentifier("send-close")
                }
            }
        }
        .interactiveDismissDisabled(transfer.running)
        .onAppear { transfer.reset() }
    }

    /// The wallet reads no unshielded token while the Wallet screen's switch is off: the form says so, once.
    @ViewBuilder
    private func unshieldedOff(_ view: WalletView) -> some View {
        if view.unshielded == nil && view.addresses.unshielded != nil {
            Text("Unshielded tokens (NIGHT and others) are not read, so they are not offered here: the switch of the Wallet screen's "
                 + "Unshielded tokens section turns their reading on.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("send-unshielded-off")
        }
    }

    @ViewBuilder
    private func form(_ view: WalletView) -> some View {
        let types = sendChoices(view)
        let chosen = types.contains(model.send.type) ? model.send.type : types.first ?? ""
        let unshielded = choiceOf(chosen).kind == .unshielded
        // The address book's entries this wallet is offered: of its network (the one the address is checked against),
        // not its own address. The book holds shielded addresses: it is offered for a shielded token only.
        let book = unshielded ? [] : addressBookEntries(ownAddress: view.addresses.shielded, network: view.network)
        if types.isEmpty {
            List {
                syncState
                // With the switch off the wallet does not know its unshielded tokens: the note under this says so.
                Text(view.unshielded == nil ? "This wallet holds no shielded token to send." : "This wallet holds no shielded or unshielded token to send.")
                    .foregroundStyle(.secondary)
                unshieldedOff(view)
            }
        } else {
            Form {
                syncState
                Section {
                    Picker("Token", selection: Binding(get: { chosen }, set: { model.send.type = $0 })) {
                        ForEach(types, id: \.self) { choice in
                            let t = choiceToken(choice)
                            let kind = choiceOf(choice).kind == .unshielded ? " (unshielded)" : ""
                            Text("\(t.symbol)\(kind): \(units(availableOf(view, choice: choice), t.decimals)) available").tag(choice)
                        }
                    }
                    .accessibilityIdentifier("send-token")
                }
                Section {
                    HStack {
                        // One line that scrolls: a field that wraps an address hyphenates it where it breaks.
                        TextField(unshielded ? "\(unshieldedAddressPrefix(view.network))1…" : "mn_shield-addr_\(view.network)1…",
                                  text: $model.send.address)
                            .font(.callout.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("send-address")
                        if !book.isEmpty {
                            // Bordered, as Max is: a tap on the row's field does not reach it.
                            Button { bookOpen = true } label: {
                                Image(systemName: "book.closed")
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Address book")
                            .accessibilityHint("Puts one of the app's named addresses in the field.")
                            .accessibilityIdentifier("send-address-book")
                        }
                    }
                } header: {
                    Text(unshielded ? "To (an unshielded address)" : "To (a shielded address)")
                        .accessibilityIdentifier("send-address-label")
                }
                Section {
                    HStack {
                        // The decimal pad shows the region's separator, a comma in many: it is written as a dot.
                        TextField("0", text: Binding(get: { model.send.amount }, set: { model.send.amount = amountTyped($0) }))
                            .keyboardType(.decimalPad)
                            .font(.title3.monospacedDigit())
                            .accessibilityIdentifier("send-amount")
                        Button("Max") { model.sendMax() }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("send-max")
                    }
                } header: {
                    Text("Amount")
                }
                Section {
                    Button {
                        model.reviewSend()
                    } label: {
                        Text(model.reviewWaiting ? "Review, after the sync…" : "Review").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.reviewWaiting)
                    .accessibilityIdentifier("send-review")
                    Text("Review checks the transfer and shows the \(unshielded ? "outputs" : "coins") it would spend. Nothing is sent.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !model.send.problem.isEmpty {
                        Text(model.send.problem)
                            .font(.callout)
                            .foregroundStyle(Color(red: 0.75, green: 0.2, blue: 0.23))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("send-problem")
                    }
                } footer: {
                    // Under Review, so that the form above it keeps its place with the switch off.
                    unshieldedOff(view)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                if !types.contains(model.send.type) { model.send.type = types[0] }
            }
            .sheet(isPresented: $bookOpen) {
                AddressBookList(entries: book) { model.send.address = $0.address }
            }
        }
    }

    /// The sync opening the sheet started: running, or failed with its reason; nothing once it passed.
    @ViewBuilder
    private var syncState: some View {
        if model.sendSyncing {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Syncing: a transfer is built from what this sync reads, and Review waits for it.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("send-sync")
                }
            }
        } else if let failure = model.sendSyncFailure {
            Section {
                Text("The sync on opening Send failed: \(clause(failure)). Review uses what the last sync read; Send now syncs again first "
                     + "when that is more than 3 minutes old.")
                    .font(.callout).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("send-sync-failed")
            }
        }
    }

    // MARK: - the review

    /// The amount and its token, large.
    private func amount(_ review: SendReview) -> some View {
        let t = review.token
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            // Every digit, on as many lines as it takes.
            Text(reviewUnits(review.amount, t.decimals)).font(.system(size: 34, weight: .semibold).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
            Text(t.symbol).font(.title3)
        }
        .accessibilityIdentifier("review-amount")
    }

    @ViewBuilder
    private func figures(_ review: SendReview, withAmount: Bool = true) -> some View {
        let t = review.token
        if review.kind == .unshielded {
            Section {
                if withAmount { amount(review) }
                Pair(name: "To", value: shortAddress(review.to), mono: true)
                Pair(name: "Outputs spent", value: "\(plural(review.outputs.count, "output")) of \(reviewUnits(review.outputs.reduce("0") { addDecimal($0, $1.value) }, t.decimals))",
                     valueID: "review-outputs")
                Pair(name: "Change back to this wallet", value: review.change.map { reviewUnits($0, t.decimals) } ?? "none", valueID: "review-change")
                Pair(name: "Outputs synced to", value: "height \(int(review.rootHeight))")
                Pair(name: "Signed with", value: "this wallet's unshielded key")
            }
        } else {
            Section {
                if withAmount { amount(review) }
                Pair(name: "To", value: shortAddress(review.to), mono: true)
                Pair(name: "Coins spent", value: "\(plural(review.inputs.count, "coin")) of \(reviewUnits(review.inputs.reduce("0") { addDecimal($0, $1.value) }, t.decimals))",
                     valueID: "review-coins")
                Pair(name: "Change back to this wallet", value: review.change.map { reviewUnits($0, t.decimals) } ?? "none", valueID: "review-change")
                Pair(name: "Root stated", value: "of height \(int(review.rootHeight))")
            }
        }
    }

    private func reviewForm(_ review: SendReview, view: WalletView) -> some View {
        let t = review.token
        let node = model.config.node.trimmingCharacters(in: .whitespaces)
        let ready = prover.complete && !node.isEmpty && !prover.downloading
        return Form {
            figures(review)
            Section {
                if review.kind == .unshielded {
                    ForEach(Array(review.outputs.enumerated()), id: \.offset) { _, output in
                        Pair(name: "Output \(int(output.outputNo)) of \(output.intentHash.prefix(12))…", value: reviewUnits(output.value, t.decimals))
                    }
                } else {
                    ForEach(review.inputs, id: \.position) { input in
                        Pair(name: "Coin at position \(int(input.position))", value: reviewUnits(input.value, t.decimals))
                    }
                }
            } header: {
                Text(review.kind == .unshielded ? "The outputs it would spend" : "The coins it would spend")
            }
            Section {
                Text(estimateText(review))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("send-estimate")
                if !prover.complete { material }
                if node.isEmpty {
                    Text("No node is set: a transfer is submitted to the node set in Config.")
                        .font(.callout).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("send-no-node")
                }
            } header: {
                Text("On this device")
            }
            Section {
                Button {
                    transfer.send(review, node: node)
                } label: {
                    Text("Send now").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!ready)
                .accessibilityIdentifier("send-now")
                Text("Send now builds the transfer, proves it on this device and submits it to \(node.isEmpty ? "the node" : node). Once the node "
                     + "takes it, it cannot be undone.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Back to the form") { model.cancelReview() }
                    .accessibilityIdentifier("send-back")
            }
        }
    }

    /// The proofs the transfer takes and their time on this device, from the last proof made here.
    private func estimateText(_ review: SendReview) -> String {
        // One proof a coin spent, one a new coin (the payment, the change), one for the Dust spend that pays the fee; an
        // unshielded transfer's outputs need none (they are signed), so it has the Dust spend's alone.
        let proofs = review.kind == .unshielded ? 1 : review.inputs.count + (review.change == nil ? 1 : 2) + 1
        let head = "Sending proves \(plural(proofs, "proof")) on this device"
        guard let e = prover.estimate(proofs: proofs) else {
            return "\(head): not measured on this device yet. Details, Prover, proves the test transactions and times them."
        }
        return "\(head): about \(ms(e.seconds * 1000)), from the last proof made here (\(e.from.label): \(ms(e.from.seconds * 1000)) for "
            + "\(plural(e.from.proofs, "proof")) with \(plural(e.from.threads, "thread"))). A proof cannot be stopped once started."
    }

    /// The material missing: what it is, and its download from Config's source.
    @ViewBuilder
    private var material: some View {
        Text("The prover needs its proving material before a transfer can be proved: 12 public files (29.9 MB), downloaded once from "
             + "\(model.config.materialSource) and checked. \(prover.heldCount) of 12 are held.")
            .font(.callout).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("send-material")
        if prover.downloading {
            ProgressView(value: Double(prover.received), total: Double(max(prover.total, 1)))
        }
        Button(prover.downloading ? "Downloading…" : "Download the proving material") {
            Task { await prover.download(from: model.config.materialSource) }
        }
        .buttonStyle(.bordered)
        .disabled(prover.downloading)
        .accessibilityIdentifier("send-material-download")
        if prover.downloadFailed {
            Text(prover.downloadNote).font(.footnote).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - the transfer under way, and its outcome

    /// The transfer under way: the amount, then what it stands at (Cancel while it runs, its outcome once ended), its
    /// steps, what happened between them, and the rest of its figures. When it ends the sheet scrolls back to its
    /// outcome.
    private func sending(_ review: SendReview) -> some View {
        ScrollViewReader { proxy in
            sendingForm(review)
                .onChange(of: transfer.outcome) { outcome in
                    if outcome != nil { withAnimation { proxy.scrollTo("transfer-status", anchor: .top) } }
                }
        }
    }

    private func sendingForm(_ review: SendReview) -> some View {
        Form {
            Section {
                amount(review)
                status
            }
            .id("transfer-status")
            Section {
                ForEach(transfer.steps) { step in stepRow(step) }
            } header: {
                Text("Steps")
            }
            if !transfer.notes.isEmpty {
                Section {
                    ForEach(Array(transfer.notes.enumerated()), id: \.offset) { i, note in
                        Text(note).font(.callout).foregroundStyle(Brand.warning).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("transfer-note-\(i)")
                    }
                }
            }
            figures(review, withAmount: false)
        }
    }

    /// The proved transaction's hash, once the proofs are made: what the node and Transfers sent name it by.
    @ViewBuilder
    private var hashRow: some View {
        if let hash = transfer.hash {
            Pair(name: "Transaction hash", value: hash, mono: true, long: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(hash)
                .accessibilityIdentifier("transfer-hash")
        }
    }

    /// Cancel while the transfer runs (not once it is submitted), or the outcome, the hash and the record once it ended.
    @ViewBuilder
    private var status: some View {
        if transfer.running {
            if transfer.cancelling {
                Text(transfer.proving != nil
                     ? "Cancelling: a proof cannot be stopped, so it is still ending. Its result is discarded when it ends, and nothing is submitted."
                     : "Cancelling: the transfer stops before its next step.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("transfer-cancelling")
            } else if transfer.steps.last?.key != .submit {
                Button("Cancel", role: .destructive) { transfer.cancel() }
                    .accessibilityIdentifier("transfer-cancel")
            }
            Text("The sheet stays open while the transfer runs.").font(.footnote).foregroundStyle(.secondary)
            hashRow
        } else if let outcome = transfer.outcome {
            outcomeText(outcome)
            hashRow
            if let record = transfer.record {
                Text("Kept in Details, Transfers sent: \(record.status.rawValue)\(record.height.map { ", height \(int($0))" } ?? "").")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("transfer-record")
            }
            Button("Back to the form") {
                transfer.reset()
                model.cancelReview()
            }
            .accessibilityIdentifier("transfer-back")
        }
    }

    private func outcomeText(_ outcome: TransferOutcome) -> some View {
        let tone: Color
        switch outcome {
        case .accepted: tone = Brand.success
        case .cancelled, .unknown: tone = Brand.warning
        case .refused, .failed: tone = Brand.danger
        }
        return Text(outcome.text)
            .font(.callout.weight(.medium)).foregroundStyle(tone).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("transfer-outcome")
    }

    private func stepRow(_ step: TransferStep) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(step.name).font(.callout)
                Spacer()
                if let time = step.ms { Text(ms(time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                Badge(text: stateText(step), tone: tone(step))
            }
            if step.key == .prove, step.state == .running, let id = transfer.proving, let r = prover.requests.first(where: { $0.id == id }) {
                Text("\(r.state == .waiting ? "waiting for the prover" : r.cancelling ? "still ending, its result to be discarded" : "proving") · "
                     + plural(r.threads, "thread"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !step.note.isEmpty {
                Text(step.note).font(.caption).foregroundStyle(step.state == .failed ? Brand.danger : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // VoiceOver and the UI tests read a step as one line: its name, state, time and note.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.name): \(stateText(step))\(step.ms.map { "; \(ms($0))" } ?? ""); \(step.note)")
        .accessibilityIdentifier("transfer-step-\(step.key.rawValue)")
    }

    private func stateText(_ step: TransferStep) -> String {
        switch step.state {
        case .waiting: return "waiting"
        case .running: return step.key == .prove && transfer.cancelling ? "cancelling" : "running"
        case .done: return "done"
        case .failed: return "failed"
        case .skipped: return "cancelled"
        }
    }

    private func tone(_ step: TransferStep) -> Tone {
        switch step.state {
        case .done: return .success
        case .failed: return .danger
        case .skipped: return .warning
        case .waiting, .running: return .plain
        }
    }
}

/// The address book's list, over the Send sheet: each entry offered, its name and its address shortened; a tap gives the
/// entry to `choose` and closes the list. It only reads the book.
private struct AddressBookList: View {
    let entries: [AddressBookEntry]
    let choose: (AddressBookEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(entries, id: \.name) { entry in
                        Button {
                            choose(entry)
                            dismiss()
                        } label: {
                            // The text's own colours: in a list a button's `.primary` and `.secondary` are shades of the tint.
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.name).foregroundStyle(Color.primary)
                                Text(shortAddress(entry.address)).font(.footnote.monospaced()).foregroundStyle(Color.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        // VoiceOver reads the name, then the address shortened.
                        .accessibilityLabel(entry.name)
                        .accessibilityValue(shortAddress(entry.address))
                        .accessibilityHint("Puts this address in the field To.")
                        .accessibilityIdentifier("address-book-" + entry.name.lowercased().split(separator: " ").joined(separator: "-"))
                    }
                } footer: {
                    Text("Named addresses that come with the app. A choice puts its whole address in the field To; none can be added or "
                         + "changed here.")
                }
            }
            .navigationTitle("Address book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("address-book-close")
                }
            }
        }
        // Half the screen, which three entries fill; the whole screen at an accessibility text size, where each wraps.
        .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .opaqueSheet()
    }
}

private extension View {
    /// The list's own background under the sheet, where iOS 16.4 and later allow it: a sheet at half the screen is
    /// otherwise see-through on iOS 26, and the form's Review button shows through it as a blurred shape.
    @ViewBuilder
    func opaqueSheet() -> some View {
        if #available(iOS 16.4, *) {
            presentationBackground(Color(uiColor: .systemGroupedBackground))
        } else {
            self
        }
    }
}
