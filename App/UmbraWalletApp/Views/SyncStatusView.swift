// The sync's status at the top of every screen: a dot and the height the wallet's files are at. A tap shows its details
// (what runs, or the height synced to; the last sync's time and bytes; the following of new heights; a problem) with
// Sync now and Details. Ported from `syncStatus` of the web wallet's page, whose details show under the pointer.
//
// The dot is the problem's colour, beats during a sync, and is hollow while nothing follows new heights (until phase 6,
// always). The web wallet fills it while new heights arrive.

import SwiftUI
import UmbraWallet

struct SyncStatusView: View {
    @EnvironmentObject var model: AppModel
    /// The tab whose bar holds it: each tab has its own, and the UI tests find the one in view.
    let tab: Tab
    @State private var showing = false

    var body: some View {
        if let state = model.state {
            Button {
                showing = true
            } label: {
                HStack(spacing: 6) {
                    Dot(kind: dotKind)
                    Text(state.view.shieldedHeight.map(int) ?? "–")
                        .font(.subheadline.monospacedDigit().weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(model.tab == tab ? "sync-status" : "sync-status-\(tab.rawValue)")
            .accessibilityLabel("Height \(state.view.shieldedHeight.map(int) ?? "none"), \(about)")
            .popover(isPresented: $showing) {
                details(state)
                    .padding()
                    .frame(minWidth: 280, idealWidth: 320)
                    // Its own context, whatever the screen under it: light, the brand's blue as the tint, opaque.
                    .environment(\.colorScheme, .light)
                    .tint(Brand.blue)
                    // The bar's own text colour (white over the blue and the black) would reach the popover.
                    .foregroundStyle(Color.black)
                    .compactPopover()
            }
        }
    }

    private enum Kind { case danger, busy, off }

    private var dotKind: Kind {
        !model.error.isEmpty ? .danger : model.running ? .busy : .off
    }

    private var about: String {
        !model.error.isEmpty ? "a problem" : model.running ? "syncing" : "not following new heights"
    }

    private struct Dot: View {
        let kind: Kind
        @State private var beat = false
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            Circle()
                .strokeBorder(color, lineWidth: 2)
                .background(Circle().fill(kind == .off ? Color.clear : color))
                .frame(width: 10, height: 10)
                .opacity(kind == .busy && beat ? 0.35 : 1)
                .animation(kind == .busy ? .easeInOut(duration: 0.6).repeatForever() : .default, value: beat)
                .onAppear { beat = kind == .busy }
                .onChange(of: kind) { beat = $0 == .busy }
        }

        private var color: Color {
            switch kind {
            case .danger: return Brand.danger
            case .busy: return Brand.warning
            case .off: return scheme == .dark ? .white : .black
            }
        }
    }

    @ViewBuilder
    private func details(_ state: WalletState) -> some View {
        let v = state.view
        let last = model.lastSyncReport
        VStack(alignment: .leading, spacing: 10) {
            if model.running {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.busy)
                    if let phase = model.phases.last {
                        Text("\(phase.phase)\(phase.note.map { " · \($0.prefix(60))" } ?? "")").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(v.shieldedHeight.map { "Synced to height \(int($0))" } ?? "Not synced yet").font(.headline)
            }
            if let last, !model.running {
                Text("Last sync \(ms(last.totals.ms)), \(bytes(last.totals.bytesUp)) up, \(bytes(last.totals.bytesDown)) down")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(followLine(state.followAsked)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.error.isEmpty { Message(text: model.error, place: "status") }
            HStack {
                Button("Sync now") {
                    showing = false
                    Task { await model.sync() }
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(Color.white)
                .disabled(model.running)
                .accessibilityIdentifier("sync-now")
                Button("Details →") {
                    showing = false
                    model.tab = .details
                }
                .buttonStyle(.bordered)
                .foregroundStyle(Brand.blue)
            }
            .controlSize(.small)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the following of new heights does in this version: the setting is kept, and no socket is opened.
func followLine(_ asked: Int?) -> String {
    guard let asked else { return "Not following new heights: the wallet syncs when it opens and at Sync now." }
    let schedule = asked <= 1 ? "a sync at every height" : "a sync every \(int(asked)) heights"
    return "Following new heights (\(schedule)) is set, and not built in this version: the wallet syncs when it opens and at Sync now."
}

private extension View {
    /// A popover on a phone too, where iOS 16.4 and later allow it; a sheet on iOS 16.0 to 16.3.
    @ViewBuilder
    func compactPopover() -> some View {
        if #available(iOS 16.4, *) {
            presentationCompactAdaptation(.popover)
                .presentationBackground(Color.white)
        } else {
            presentationDetents([.medium])
        }
    }
}
