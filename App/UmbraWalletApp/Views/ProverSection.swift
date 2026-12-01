// The prover on this device, in Details (`ProverSection`), and the proving material's source, in Config
// (`MaterialSourceField`).
//
// The Prover section, folded at the start and opened by a tap on its header: the proving material (how many of its 12
// files are held, 29.9 MB, where they came from; Download, with its progress, and Delete), the number of threads a
// proof takes, and "Prove the test transactions", which proves the two synthetic transactions bundled with the app
// (made-up keys; a Zswap transfer of 3 proofs, then a Dust spend of 1) and shows, for each, its state, the time the
// proofs took, the threads, the app's peak memory during them (the whole process's: what an earlier proof left
// allocated counts too), the room iOS reported for the app, and the proved transaction's hash. A proof under way can be cancelled: it cannot be stopped, so its result is discarded when it ends.
// Nothing is sent: a proved test transaction holds only made-up keys' coins and fits no network's ledger.

import SwiftUI
import UmbraWallet

struct ProverSection: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var prover: ProverModel
    @State private var open = false

    var body: some View {
        Section {
            if open {
                Text("The ledger's own prover runs on this device: a transfer's proofs are made here and its secrets never leave it. It needs the "
                     + "proving material, 12 public files (\(bytes(Int(prover.totalSize)))), downloaded once and checked against the hashes the "
                     + "ledger expects.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                material
                threads
                tests
            }
        } header: {
            Button { open.toggle() } label: {
                HStack {
                    Text("Prover").font(.headline).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .textCase(nil)
            .accessibilityIdentifier("prover-header")
            .accessibilityValue(open ? "open" : "folded")
        }
    }

    // MARK: - the material

    @ViewBuilder
    private var material: some View {
        Pair(name: "Proving material",
             value: prover.complete ? "\(prover.heldCount) of 12 files, \(bytes(Int(prover.totalSize)))"
                 : "\(prover.heldCount) of \(prover.files.count) files held",
             valueID: "prover-material")
        if let origin = prover.origin { Pair(name: "Downloaded from", value: origin, mono: true, long: true) }
        if prover.downloading {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(prover.received), total: Double(max(prover.total, 1)))
                    .accessibilityIdentifier("prover-download-bar")
                Text("Downloading from \(model.config.materialSource): \(bytes(Int(prover.received))) of \(bytes(Int(prover.total)))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        HStack {
            Button(prover.complete ? "Downloaded" : "Download") { Task { await prover.download(from: model.config.materialSource) } }
                .buttonStyle(.borderedProminent)
                .disabled(prover.downloading || prover.complete || prover.busy)
                .accessibilityIdentifier("prover-download")
            Button("Delete", role: .destructive) { prover.deleteMaterial() }
                .buttonStyle(.bordered)
                .disabled(prover.downloading || prover.heldCount == 0 || prover.busy)
                .accessibilityIdentifier("prover-delete")
        }
        if !prover.downloadNote.isEmpty {
            Text(prover.downloadNote).font(.footnote).foregroundStyle(prover.downloadFailed ? Brand.danger : .secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("prover-download-note")
        }
        Text("From \(model.config.materialSource), set in Config.").font(.caption).foregroundStyle(.secondary)
    }

    // MARK: - the threads

    private var threads: some View {
        VStack(alignment: .leading, spacing: 4) {
            Stepper(value: Binding(get: { prover.threads }, set: { prover.setThreads($0) }), in: 1...Prover.maxThreads) {
                Text("Threads: \(prover.threads)").font(.callout.monospacedDigit())
            }
            .disabled(prover.busy)
            .accessibilityIdentifier("prover-threads")
            Text("The default is this device's processor count, at most 8 (\(Prover.defaultThreads) here). More threads prove faster; the memory "
                 + "a proof takes stays about the same.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - the test transactions

    @ViewBuilder
    private var tests: some View {
        Button("Prove the test transactions") { prover.proveTestTransactions() }
            .buttonStyle(.bordered)
            .disabled(!prover.complete || prover.busy || prover.downloading)
            .accessibilityIdentifier("prover-prove-tests")
        Text("Two synthetic transactions made from made-up keys, proved one after the other: a Zswap transfer (3 proofs) and a Dust spend "
             + "(1 proof). Nothing is sent.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        ForEach(Array(prover.requests.enumerated().reversed()), id: \.element.id) { i, r in
            row(r, i)
            if r.state == .proving && !r.cancelling {
                Button("Cancel this proof") { prover.cancel(r.id) }
                    .font(.caption)
                    .accessibilityIdentifier("prover-cancel-\(i)")
            }
        }
    }

    private func row(_ r: ProvingRequest, _ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(r.label).font(.callout)
                Spacer()
                Badge(text: stateText(r), tone: tone(r))
            }
            if let seconds = r.seconds, r.state != .failed || r.proved != nil {
                Text("\(ms(seconds * 1000)) · \(plural(r.threads, "thread")) · the app's peak \(mebibytes(r.peakFootprint))")
                    .font(.caption.monospacedDigit())
            } else if r.state == .waiting || r.state == .proving {
                Text("\(plural(r.threads, "thread"))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if r.state != .waiting {
                Text("Room iOS reported for the app: \(r.availableMemory.map { mebibytes($0) } ?? "none (a simulator reports none)")")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let hash = r.hash {
                BreakingText(text: "Hash \(hash)", font: .caption2.monospaced())
            }
            if let error = r.error {
                Text(error).font(.caption).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true)
            }
            if r.cancelling && r.state == .proving {
                Text("A proof under way cannot be stopped: its result is discarded when it ends.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        // VoiceOver and the UI tests read a request as one line: its state and figures.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary(r))
        .accessibilityIdentifier("prover-request-\(i)")
    }

    private func stateText(_ r: ProvingRequest) -> String {
        switch r.state {
        case .waiting: return "waiting"
        case .proving: return r.cancelling ? "cancelling" : "proving"
        case .done: return "done"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        }
    }

    private func tone(_ r: ProvingRequest) -> Tone {
        switch r.state {
        case .done: return .success
        case .failed: return .danger
        case .cancelled: return .warning
        case .waiting, .proving: return .plain
        }
    }

    /// The request in one line: its state and figures.
    private func summary(_ r: ProvingRequest) -> String {
        var parts = ["\(r.label): \(stateText(r))", plural(r.threads, "thread")]
        if let s = r.seconds { parts.append(String(format: "%.2f s", s)) }
        if let p = r.peakFootprint { parts.append("peak \(p >> 20) MiB") }
        if r.state != .waiting { parts.append("room \(r.availableMemory.map { "\($0 >> 20) MiB" } ?? "none")") }
        if let h = r.hash { parts.append("hash \(h)") }
        if let e = r.error { parts.append("error \(e)") }
        return parts.joined(separator: "; ")
    }

    private func mebibytes(_ n: UInt64?) -> String {
        n.map { "\(int(Int($0 >> 20))) MiB" } ?? "not read"
    }
}

/// The proving material's source in Config: where the 12 files are downloaded from, applied by Save.
struct MaterialSourceField: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Proving material (base URL)").font(.subheadline.weight(.medium))
            TextField("https://…", text: $model.draft.materialSource)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.callout.monospaced())
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("address-material")
            Text("Where the prover's 12 public files (29.9 MB) are downloaded from, once, each checked against the hash the ledger expects "
                 + "(Details, Prover). Default: Midnight's data provider, \(MaterialStore.defaultSource). Nothing of the wallet is sent.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }
}
