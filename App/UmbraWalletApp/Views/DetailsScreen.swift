// The Details screen, light: what the syncs did and cost, as the web wallet's Details tab (`detailsTab` in
// `src/ui/main.ts`), as sections that start folded (`FoldingSection`): a tap on a section's header opens or closes it,
// and each stays as the person left it while the app runs; at every launch and after a wallet is opened they are folded
// again. At the top, always, the last full sync (a sync of kind `first`: the wallet's first, or the first after its data
// was dropped) and the last incremental sync, each phase by phase with its log and every request the server received, or
// "None yet"; the wallet keeps both apart from its 60 reports and saves them with its data, so they show at a launch
// before any sync ends. A sync that runs shows its phases in the section of its kind, under the header of the last
// one. Under them the last incremental update, its requests beside a sync's, held in memory only: the files' new bytes and
// the scan, and the private read of what it found once the delay passed. Then the WebSocket's card (`SocketCard.swift`); the
// unshielded outputs (what the wallet holds of `mod-unshielded`, its last read and its topic's state, or that they are
// not read); the sizes of the tables and of what is held on the device; the
// scan (which ran last, how the Metal scan was prepared or why it is not used) and its measurement; the ledger
// parameters of the last sync; and the earlier syncs, the read of where coins were spent among them: the last 4, and a
// sheet of all of them (`SyncsSheet`). Then the transfers sent (`TransfersSection.swift`), and the prover
// (`ProverSection.swift`).

import SwiftUI
import UmbraClient
import UmbraWallet

/// How many earlier syncs the section lists; the rest are in the sheet its button opens.
let earlierShown = 4

struct DetailsScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            if let s = model.state {
                syncSection(s, full: true)
                syncSection(s, full: false)
                updateSection(s)
                SocketCard(socket: s.view.socket, readDelay: s.view.readDelay)
                unshieldedSection(s.view)
                sizes(s)
                scan(s)
                if let p = s.view.parameters { parameters(p) }
                let earlier = earlierReports(s)
                if !earlier.isEmpty { earlierSection(earlier) }
                TransfersSection(sent: s.view.sent)
            } else {
                Section {
                    Text("Open a wallet first: the details of each sync show here.").foregroundStyle(.secondary)
                }
            }
            ProverSection()
        }
        .listStyle(.insetGrouped)
    }

    /// The last full sync, or the last incremental one: its time and duration in the header (or that it runs, or "None
    /// yet" inside), then its summary, phases, log and requests, and the totals under it.
    @ViewBuilder
    private func syncSection(_ s: WalletState, full: Bool) -> some View {
        let tag = full ? "full" : "incremental"
        let name = full ? "Last full sync" : "Last incremental sync"
        let report = full ? s.lastFull : s.lastIncremental
        // The sync running is a full one while the wallet holds nothing synced.
        let live = model.running && !model.phases.isEmpty && s.synced != full
        FoldingSection(key: "last-\(tag)") {
            // The last sync of its kind, and while one runs, "Syncing…" under it: the header keeps naming the last one.
            VStack(alignment: .leading, spacing: 2) {
                Text(report.map { "\(name), \(ms($0.totals.ms))" } ?? name)
                if let report {
                    Text("\(clockOf(report.startedAt)) UTC").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    if let error = report.error, !live { Text("failed: \(error)").font(.subheadline).foregroundStyle(Brand.danger) }
                }
                if live { Text("Syncing…").font(.subheadline).foregroundStyle(.secondary) }
            }
        } content: {
            if live {
                PhaseRows(phases: model.phases, totals: nil, key: "phase:live")
            } else if let report {
                Text("\(report.startedAt). \(reportSummary(report))").font(.footnote).foregroundStyle(.secondary)
                PhaseRows(phases: report.phases, totals: report.totals, key: "phase:\(tag)")
                if !report.log.isEmpty {
                    Text(report.log.joined(separator: "\n")).font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
                Fold(key: "requests:\(tag)") {
                    Text("The \(plural(report.requests.count, "request")) the server received").font(.callout)
                } content: {
                    ForEach(Array(report.requests.enumerated()), id: \.offset) { _, q in requestRow(q) }
                }
                .accessibilityIdentifier("requests-\(tag)")
            } else {
                Text("None yet").foregroundStyle(.secondary).accessibilityIdentifier("none-\(tag)")
            }
        } footer: {
            if let report, !live {
                Text("\(plural(report.totals.requests, "request")): \(bytes(report.totals.bytesUp)) up, \(bytes(report.totals.bytesDown)) down, of "
                    + "which \(plural(report.totals.calls, "PIR call")). The files and masks are the same for every wallet, read by ranges that "
                    + "follow from the manifests alone. Each call carries encrypted requests the server cannot read, the wallet's own padded with "
                    + "dummies (\(s.view.padding)): the server sees how many requests each table got, never which rows.")
            }
        }
    }

    /// "Unshielded outputs" (the web wallet's `unshieldedSection`): what the wallet holds of `mod-unshielded`, how it was
    /// read last, and the topic's state; or that the wallet does not read them, or has no unshielded key.
    @ViewBuilder
    private func unshieldedSection(_ v: WalletView) -> some View {
        let u = v.unshielded
        let under: String = {
            if v.addresses.unshielded == nil { return "No unshielded key" }
            guard let u else { return "Not read: off on the Wallet screen" }
            if u.served == false { return "Not served by this server" }
            guard let height = u.height else { return "Not read yet" }
            return "\(plural(u.outputs.count, "output")) at height \(int(height))"
        }()
        FoldingSection(key: "unshielded") {
            VStack(alignment: .leading, spacing: 2) {
                Text("Unshielded outputs")
                Text(under).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("unshielded-under")
            }
        } content: {
            if v.addresses.unshielded == nil {
                Text("This wallet was opened from a Zswap seed: it has no unshielded address.").font(.footnote).foregroundStyle(.secondary)
            } else if let u {
                Pair(name: "Address asked by", value: u.address, mono: true, long: true)
                Pair(name: "Served by this server", value: u.served.map { $0 ? "yes" : "no: its routes answer not found" } ?? "not known yet",
                     valueID: "unshielded-served")
                Pair(name: "Synced to height", value: u.height.map(int) ?? "–", valueID: "unshielded-height")
                Pair(name: "Outputs held", value: "\(int(u.outputs.count)), \(int(u.outputs.filter { !$0.spent }.count)) unspent", valueID: "unshielded-held")
                Pair(name: "Last read", value: u.lastRead.map {
                    "\(clockOf($0.at)) UTC: \($0.read.kind == "outputs" ? "every output, then the changes since" : "the changes since the synced height"), "
                        + "\(plural($0.read.rows, "row")) in \(plural($0.read.pages, "page"))"
                } ?? "none in this session", valueID: "unshielded-last-read")
                Pair(name: "Topic", value: u.topic == .subscribed ? (u.inStep ? "subscribed, in step" : "subscribed, being put in step")
                    : u.topic == .refused ? "refused by the server" : "not subscribed", valueID: "unshielded-topic")
                if let problem = u.problem { Text(problem).font(.footnote).foregroundStyle(Brand.danger).fixedSize(horizontal: false, vertical: true) }
            } else {
                Text("The wallet does not read its unshielded outputs: the switch of the Wallet screen's Unshielded tokens section is off, and no "
                    + "request names the wallet's unshielded address.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("unshielded-details-off")
            }
        } footer: {
            if u != nil {
                Text("The server is asked for the outputs of this address in the clear: an unshielded address and its outputs are public on chain, "
                    + "and the server learns that this device asks about it. Nothing of the shielded tokens or the Dust is in these requests.")
            }
        }
    }

    /// The last incremental update: its time and duration in the header, whether it read privately ("None yet" inside),
    /// then its phases, log and requests, and its totals under it.
    @ViewBuilder
    private func updateSection(_ s: WalletState) -> some View {
        let report = s.lastUpdate
        FoldingSection(key: "last-update") {
            VStack(alignment: .leading, spacing: 2) {
                Text(report.map { "Last update, \(ms($0.wallMs ?? $0.totals.ms))" } ?? "Last update")
                if let report {
                    Text("\(reportKind(report)), \(clockOf(report.startedAt)) UTC").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    if let error = report.error { Text("failed: \(error)").font(.subheadline).foregroundStyle(Brand.danger) }
                }
            }
        } content: {
            if let report {
                Text(report.totals.calls > 0
                     ? "Every file's new bytes as of one height, the scan, then the private read of what it found once the delay passed, at that "
                        + "height: what a sync sends."
                     : "Every file's new bytes as of one height (a topic message's, else the server's), and the scan: nothing found to read "
                        + "privately, no manifest, no mask, no call.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                PhaseRows(phases: report.phases, totals: report.totals, key: "phase:update")
                if !report.log.isEmpty {
                    Text(report.log.joined(separator: "\n")).font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
                Fold(key: "requests:update") {
                    Text("The \(plural(report.requests.count, "request")) the server received").font(.callout)
                } content: {
                    ForEach(Array(report.requests.enumerated()), id: \.offset) { _, q in requestRow(q) }
                }
                .accessibilityIdentifier("requests-update")
            } else {
                Text("None yet").foregroundStyle(.secondary).accessibilityIdentifier("none-update")
            }
        } footer: {
            if let report {
                Text("\(plural(report.totals.requests, "request")): \(bytes(report.totals.bytesUp)) up, \(bytes(report.totals.bytesDown)) down, of which "
                    + "\(plural(report.totals.calls, "PIR call")). An update runs on a return after a minute away, after a height the WebSocket "
                    + "missed, about every 10 seconds while it is down, and after a topic message that held something of this wallet's.")
            }
        }
    }

    private func requestRow(_ q: RequestLog) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            BreakingText(text: "\(q.method) /\(q.path)", font: .caption.monospaced())
            HStack {
                Text(q.phase).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("\(q.status) · \(bytes(q.bytesUp)) up · \(bytes(q.bytesDown)) down · \(ms(q.ms))").font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sizes(_ s: WalletState) -> some View {
        let v = s.view
        return FoldingSection(key: "sizes") {
            Text("Sizes")
        } content: {
            if v.tables.isEmpty {
                Text("Known after the first sync.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(v.tables.enumerated()), id: \.offset) { _, t in
                Fold(key: "size:\(t.module)/\(t.name)") {
                    HStack(spacing: 8) {
                        Text(t.module.replacingOccurrences(of: "mod-", with: "")).font(.caption).foregroundStyle(.secondary)
                        Text(t.name).font(.callout)
                        Spacer()
                        Text(t.records.map { "\(int($0)) records" } ?? "–").font(.callout.monospacedDigit())
                    }
                } content: {
                    Pair(name: "Rows × columns", value: "\(t.tables > 1 ? "\(t.tables) × " : "")\(int(t.rows)) × \(int(t.cols))")
                    Pair(name: "One request", value: bytes(t.requestBytes))
                    Pair(name: "One answer", value: bytes(t.answerBytes))
                    Pair(name: "A full call of 32, up", value: bytes(t.requestBytes * Int((32.0 / Double(t.tables)).rounded(.up)) * t.tables))
                }
            }
            Text("Held on this device").font(.subheadline.weight(.semibold))
            ForEach(Array(v.held.enumerated()), id: \.offset) { _, h in Pair(name: h.what, value: bytes(h.bytes)) }
            Pair(name: "Total", value: bytes(v.held.reduce(0) { $0 + $1.bytes })).fontWeight(.semibold)
        }
    }

    private func scan(_ s: WalletState) -> some View {
        FoldingSection(key: "scan") {
            Text("The scan on this device")
        } content: {
            Text("Last scan: \(s.scanner).").font(.callout).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("last-scan")
            if let setup = s.scanSetup {
                Text(setup).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("scan-setup")
            }
            Text("Chosen in Config: \(scannerTexts.first { $0.key == model.config.scanner }?.label ?? model.config.scanner). Times the test of the "
                 + "commitments file held, repeated to 75,000, 250,000 and 1,000,000 entries, with this wallet's key, on each scan this device "
                 + "has. Nothing is sent. The CPU's threads are timed up to 100,000 entries.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Measure the scan") { Task { await model.measureScan() } }
                .disabled(model.running)
                .accessibilityIdentifier("measure-scan")
            ForEach(Array(s.scanMeasurements.enumerated()), id: \.offset) { i, m in
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.scanner).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text("\(int(m.entries)) entries")
                        Spacer()
                        Text("\(ms(m.ms)) · \(String(format: "%.2f", m.microsecondsPerEntry)) µs an entry · \(m.matches) matches")
                    }
                    .font(.callout.monospacedDigit())
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("scan-measure-\(i)")
            }
        }
    }

    private func parameters(_ p: JSONValue) -> some View {
        FoldingSection(key: "parameters") {
            Text("Ledger parameters of the last sync")
        } content: {
            Pair(name: "Height", value: p["height"]?.string ?? p["height"]?.compactText ?? "–")
            Pair(name: "A shielded path's root stays accepted", value: "\(p["shieldedRootTtl"]?.string ?? "–") s")
            Pair(name: "globalTtl", value: "\(p["globalTtl"]?.string ?? "–") s")
            Pair(name: "Dust", value: p["dust"]?.compactText ?? "–", mono: true, long: true)
            Pair(name: "Fee prices", value: p["feePrices"]?.compactText ?? "–", mono: true, long: true)
        }
    }

    /// The last 4 earlier syncs, newest first, and a button to the sheet of all of them when there are more.
    private func earlierSection(_ earlier: [(index: Int, report: SyncReport)]) -> some View {
        FoldingSection(key: "earlier") {
            Text("Earlier syncs")
        } content: {
            ForEach(earlier.prefix(earlierShown), id: \.index) { e in EarlierSyncRow(index: e.index, report: e.report) }
            if earlier.count > earlierShown {
                Button("See all \(int(earlier.count)) syncs") { model.sheet = .syncs }
                    .accessibilityIdentifier("earlier-all")
            }
        }
    }
}

/// Whether a report is the read of where coins were spent, which is not a sync.
func isSpendRead(_ r: SyncReport) -> Bool {
    r.phases.contains { $0.phase.hasPrefix("history") }
}

/// Whether a report is a sync proper, full or incremental: not the read of where coins were spent, not an incremental
/// update (`update`).
func isSyncProper(_ r: SyncReport) -> Bool {
    (r.kind == "first" || r.kind == "incremental") && !isSpendRead(r)
}

/// Whether a report is an incremental sync proper: not a full one, not the read of where coins were spent.
func isIncrementalSync(_ r: SyncReport) -> Bool {
    r.kind == "incremental" && !isSpendRead(r)
}

/// What a report is of: a sync of its kind, the read of where coins were spent, or an incremental update (one that read
/// privately named so).
func reportKind(_ r: SyncReport) -> String {
    if isSpendRead(r) { return "read of where coins were spent" }
    if r.kind == "update" { return r.totals.calls > 0 ? "update, read privately" : "update" }
    return "\(r.kind) sync"
}

/// A report's summary: the scan, and what each half found.
func reportSummary(_ r: SyncReport) -> String {
    var text = "Scan on \(r.scanner)."
    if let s = r.shielded {
        text += " Shielded height \(int(s.height)): \(int(s.entries)) outputs, \(int(s.newEntries)) new; \(plural(s.settled, "coin")) settled."
    }
    if let d = r.dust {
        text += " Dust height \(int(d.height)): \(int(d.firstCoins)) first coins, \(int(d.spends)) spends, \(int(d.leaves)) leaves;"
            + " \(plural(d.newChains, "new chain")), \(int(d.moved)) moved."
    }
    return text
}

/// The reports of the 60 that Details does not show at its top (the last full sync, the last incremental one, the last
/// update), newest first, each with its place among the 60.
func earlierReports(_ s: WalletState) -> [(index: Int, report: SyncReport)] {
    let full = s.reports.lastIndex { $0.kind == "first" }
    let incremental = s.reports.lastIndex(where: isIncrementalSync)
    let check = s.reports.lastIndex { $0.kind == "update" }
    return s.reports.enumerated().filter { $0.offset != full && $0.offset != incremental && $0.offset != check }.reversed().map { ($0.offset, $0.element) }
}

/// An earlier sync, folded: its kind and time, its duration, calls and bytes, whether it failed; on a tap, its summary
/// and its phases.
struct EarlierSyncRow: View {
    let index: Int
    let report: SyncReport

    var body: some View {
        let r = report
        Fold(key: "earlier:\(index)") {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(reportKind(r)), \(clockOf(r.startedAt)) UTC").font(.callout)
                HStack {
                    Text("\(ms(r.totals.ms)), \(plural(r.totals.calls, "call")), \(bytes(r.totals.bytesUp)) up, \(bytes(r.totals.bytesDown)) down")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if r.error != nil { Text("failed").font(.caption).foregroundStyle(Brand.danger) }
                }
            }
        } content: {
            Text(reportSummary(r) + (r.error.map { " \($0)" } ?? "")).font(.footnote).foregroundStyle(.secondary)
            PhaseRows(phases: r.phases, totals: r.totals, key: "phase:\(index)")
        }
    }
}

/// Every earlier sync, newest first, as the section lists its last 4: drawn again as syncs end.
struct SyncsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let earlier = model.state.map(earlierReports) ?? []
        NavigationStack {
            List {
                Section {
                    Text("\(plural(earlier.count, "earlier sync")), newest first. The wallet keeps its last 60 reports, and its last full sync "
                         + "apart from them.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("syncs-count")
                }
                Section {
                    ForEach(earlier, id: \.index) { e in EarlierSyncRow(index: e.index, report: e.report) }
                }
            }
            .navigationTitle("Earlier syncs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
