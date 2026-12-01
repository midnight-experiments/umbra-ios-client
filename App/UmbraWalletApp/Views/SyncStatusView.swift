// The sync's status at the top of every screen: a dot and the height the wallet's files are at. A tap shows its details
// (what runs, or the height synced to; the last sync's time and bytes; the following of new heights; a problem) with
// Sync now and Details. Ported from `syncStatus` of the web wallet's page, whose details show under the pointer.
//
// The dot, as the web wallet's: the problem's colour; beating during a sync; filled green while new heights arrive;
// hollow and amber while following waits for its socket; hollow while nothing follows new heights. The height is the
// one the files are at: the last height applied while following, else the last sync's.
//
// On iOS 26 the system draws a bubble (a glass capsule) around a bar's item, and the label's own bounds are all the room
// it has there: the label has padding of its own at both ends, so the dot at the start and the height's last digit at the
// end are as far from the bubble's edge. The beat is the dot's opacity computed from the clock on each frame, not an
// animation: a repeating animation started with the dot can carry any change of the bar's layout made in the same moment
// (the height's width, the item appearing) and repeat it forever, the likely cause of a dot seen moving out of the bubble
// on a phone; now nothing but its opacity changes, inside its 10 points. In Debug builds, launch arguments set the dot's kind (`-UmbraUITestDot busy`),
// hold the beat at one opacity (`-UmbraUITestBeat 1`) and show another height (`-UmbraUITestHeight 12345678`), for the
// screenshots of each kind and size.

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
                .padding(.leading, Self.leadingRoom)
                .padding(.trailing, Self.trailingRoom)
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

    /// The room inside the bubble before the dot and after the height, beyond the bubble's own (about 4 points each
    /// side on iOS 26): the dot fills its frame to the edge, and a digit's glyph stops about 1.3 points short of its own,
    /// so 6 and 5 leave the dot and the last digit about 10 points from the bubble's edge each (measured on the
    /// "iPhone 17" simulator).
    static let leadingRoom: CGFloat = 6
    static let trailingRoom: CGFloat = 5

    fileprivate enum Kind: String { case danger, busy, live, waiting, off }

    private func height(_ state: WalletState) -> Int? {
        #if DEBUG
        if let height = DebugStatus.height { return height }
        #endif
        return state.view.following?.shieldedHeight ?? state.view.shieldedHeight
    }

    private var dotKind: Kind {
        #if DEBUG
        if let kind = DebugStatus.kind { return kind }
        #endif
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
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            // An image in its own colours: iOS 26 draws a bar's items through the glass, which dims a shape's colour on
            // the Wallet screen's blue (a green dot showed near black there); an image of original rendering keeps it.
            let dot = Image(uiImage: Self.image(color: UIColor(color), filled: kind != .off && kind != .waiting))
                .renderingMode(.original)
                .frame(width: 10, height: 10)
            if kind == .busy {
                #if DEBUG
                if let held = DebugStatus.beat {
                    dot.opacity(held)
                } else {
                    TimelineView(.animation) { context in dot.opacity(Self.beat(at: context.date)) }
                }
                #else
                TimelineView(.animation) { context in dot.opacity(Self.beat(at: context.date)) }
                #endif
            } else {
                dot
            }
        }

        /// The beat's opacity at a moment: from 1 down to 0.35 and back every 1.2 seconds, eased at both ends.
        static func beat(at date: Date) -> Double {
            let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
            return 0.675 + 0.325 * cos(2 * Double.pi * phase)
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

#if DEBUG
/// The Debug build's launch arguments for the status: the dot's kind, the beat held at one opacity, another height.
private enum DebugStatus {
    static let kind: SyncStatusView.Kind? = value("-UmbraUITestDot").flatMap(SyncStatusView.Kind.init(rawValue:))
    static let beat: Double? = value("-UmbraUITestBeat").flatMap(Double.init)
    static let height: Int? = value("-UmbraUITestHeight").flatMap { Int($0) }

    private static func value(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }
}
#endif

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
