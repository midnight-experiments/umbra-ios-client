// The Details screen, light: what the syncs did and cost, as the web wallet's Details tab (`detailsTab` in
// `src/ui/main.ts`), in its order: the last sync phase by phase (or the phases of the sync running), its log and every
// request the server received; the sizes of the tables and of what is held on the device; the scan (which ran last,
// how the Metal scan was prepared or why it is not used) and its measurement;
// the ledger parameters of the last sync; the earlier syncs (the wallet keeps 60). The WebSocket's card
// (`SocketCard.swift`) comes between the last sync and the sizes, as the web wallet's; the transfers sent come with
// sending (phase 8 of the plan).

import SwiftUI
import UmbraClient
import UmbraWallet

struct DetailsScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            if let s = model.state {
                lastSync(s)
                SocketCard(socket: s.view.socket)
                sizes(s)
                scan(s)
                if let p = s.view.parameters { parameters(p) }
                if s.reports.count >= 2 { earlier(s) }
            } else {
                Section {
                    Text("Open a wallet first: the details of each sync show here.").foregroundStyle(.secondary)
                }
            }
            ProverSection()
        }
        .listStyle(.insetGrouped)
    }

    /// What a report is of: a sync, or the read of where coins were spent.
    private func kind(_ r: SyncReport) -> String {
        r.phases.contains { $0.phase.hasPrefix("history") } ? "read of where coins were spent" : "\(r.kind) sync"
    }

    private func summary(_ r: SyncReport) -> String {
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

    @ViewBuilder
    private func lastSync(_ s: WalletState) -> some View {
        let last = s.reports.last
        let live = model.running && !model.phases.isEmpty
        Section {
            if live {
                PhaseRows(phases: model.phases, totals: nil, key: "phase:live")
            } else if let last {
                Text("\(last.startedAt). \(summary(last))").font(.footnote).foregroundStyle(.secondary)
                PhaseRows(phases: last.phases, totals: last.totals, key: "phase:\(s.reports.count - 1)")
                if !last.log.isEmpty {
                    Text(last.log.joined(separator: "\n")).font(.footnote).fixedSize(horizontal: false, vertical: true)
                }
                Fold(key: "requests") {
                    Text("The \(plural(last.requests.count, "request")) the server received").font(.callout)
                } content: {
                    ForEach(Array(last.requests.enumerated()), id: \.offset) { _, q in requestRow(q) }
                }
                .accessibilityIdentifier("requests")
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(live ? "Syncing…" : last.map { "Last \(kind($0)), \(ms($0.totals.ms))" } ?? "No sync yet")
                if let error = last?.error, !live { Text("failed: \(error)").foregroundStyle(Brand.danger) }
            }
            .font(.headline)
            .textCase(nil)
            .foregroundStyle(.primary)
        } footer: {
            if let last, !live {
                Text("\(plural(last.totals.requests, "request")): \(bytes(last.totals.bytesUp)) up, \(bytes(last.totals.bytesDown)) down, of which "
                    + "\(plural(last.totals.calls, "PIR call")). The files and masks are the same for every wallet, read by ranges that follow from "
                    + "the manifests alone. Each call carries encrypted requests the server cannot read, the wallet's own padded with dummies "
                    + "(\(s.view.padding)): the server sees how many requests each table got, never which rows.")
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
        return Section {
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
        } header: {
            Text("Sizes").font(.headline).textCase(nil).foregroundStyle(.primary)
        }
    }

    private func scan(_ s: WalletState) -> some View {
        Section {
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
        } header: {
            Text("The scan on this device").font(.headline).textCase(nil).foregroundStyle(.primary)
        }
    }

    private func parameters(_ p: JSONValue) -> some View {
        Section {
            Pair(name: "Height", value: p["height"]?.string ?? p["height"]?.compactText ?? "–")
            Pair(name: "A shielded path's root stays accepted", value: "\(p["shieldedRootTtl"]?.string ?? "–") s")
            Pair(name: "globalTtl", value: "\(p["globalTtl"]?.string ?? "–") s")
            Pair(name: "Dust", value: p["dust"]?.compactText ?? "–", mono: true, long: true)
            Pair(name: "Fee prices", value: p["feePrices"]?.compactText ?? "–", mono: true, long: true)
        } header: {
            Text("Ledger parameters of the last sync").font(.headline).textCase(nil).foregroundStyle(.primary)
        }
    }

    private func earlier(_ s: WalletState) -> some View {
        Section {
            ForEach(Array(s.reports.enumerated().dropLast().reversed()), id: \.offset) { i, r in
                Fold(key: "earlier:\(i)") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(kind(r)), \(clockOf(r.startedAt)) UTC").font(.callout)
                        HStack {
                            Text("\(ms(r.totals.ms)), \(plural(r.totals.calls, "call")), \(bytes(r.totals.bytesUp)) up, \(bytes(r.totals.bytesDown)) down")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if r.error != nil { Text("failed").font(.caption).foregroundStyle(Brand.danger) }
                        }
                    }
                } content: {
                    Text(summary(r) + (r.error.map { " \($0)" } ?? "")).font(.footnote).foregroundStyle(.secondary)
                    PhaseRows(phases: r.phases, totals: r.totals, key: "phase:\(i)")
                }
            }
        } header: {
            Text("Earlier syncs").font(.headline).textCase(nil).foregroundStyle(.primary)
        }
    }
}
