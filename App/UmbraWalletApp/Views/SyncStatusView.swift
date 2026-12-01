// The sync's status at the top of every screen: a dot and the height the wallet's files are at. A tap shows its details
// (what runs, or the height synced to; the last sync's time and bytes; the following of new heights; a problem) with
// Sync now and Details. Ported from `syncStatus` of the web wallet's page, whose details show under the pointer.
//
// The dot, as the web wallet's: the problem's colour; beating during a sync; filled green while new heights arrive;
// hollow and amber while following waits for its socket; hollow while nothing follows new heights. The height is the
// one the files are at: the last height applied while following, else the last sync's.

import SwiftUI
import UIKit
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
                    Text(height(state).map(int) ?? "–")
                        .font(.subheadline.monospacedDigit().weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(model.tab == tab ? "sync-status" : "sync-status-\(tab.rawValue)")
            .accessibilityLabel("Height \(height(state).map(int) ?? "none"), \(about)")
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

    private enum Kind { case danger, busy, live, waiting, off }

    private func height(_ state: WalletState) -> Int? {
        state.view.following?.shieldedHeight ?? state.view.shieldedHeight
    }

    private var dotKind: Kind {
        let follow = model.state?.view.following
        return !model.error.isEmpty ? .danger : model.running ? .busy : follow?.connected == true ? .live : follow != nil ? .waiting : .off
    }

    private var about: String {
        let follow = model.state?.view.following
        return !model.error.isEmpty ? "a problem" : model.running ? "syncing"
            : follow?.connected == true ? "following new heights" : follow != nil ? "not connected" : "not following"
    }

    private struct Dot: View {
        let kind: Kind
        @State private var beat = false
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            // An image in its own colours: iOS 26 draws a bar's items through the glass, which dims a shape's colour on
            // the Wallet screen's blue (a green dot showed near black there); an image of original rendering keeps it.
            Image(uiImage: Self.image(color: UIColor(color), filled: kind != .off && kind != .waiting))
                .renderingMode(.original)
                .frame(width: 10, height: 10)
                .opacity(kind == .busy && beat ? 0.35 : 1)
                .animation(kind == .busy ? .easeInOut(duration: 0.6).repeatForever() : .default, value: beat)
                .onAppear { beat = kind == .busy }
                .onChange(of: kind) { beat = $0 == .busy }
        }

        /// A dot of 10 points: a ring of 2 points, filled or not.
        static func image(color: UIColor, filled: Bool) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { _ in
                color.setStroke()
                color.setFill()
                let ring = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 8, height: 8))
                ring.lineWidth = 2
                if filled { ring.fill() }
                ring.stroke()
            }
        }

        private var color: Color {
            switch kind {
            case .danger: return Brand.danger
            case .busy: return scheme == .dark ? .white : .black
            case .live: return Brand.success
            case .waiting: return Brand.warning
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
            if let follow = v.following {
                Badge(text: follow.connected ? "Following new heights, files at \(follow.shieldedHeight.map(int) ?? "–")" : "Following: not connected",
                      tone: follow.connected ? .success : .plain)
                    .accessibilityIdentifier("status-following")
            } else if v.socket?.state == .stopped {
                Badge(text: "WebSocket stopped").accessibilityIdentifier("status-following")
            }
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
