// The sync's status at the top of every screen: a dot and the height the wallet's files are at. A tap shows its details
// in a popover, a list of rows a finger can read: Last sync (when it ended and how long it took, or the steps under way),
// KB up, KB down, WebSocket enabled, Files (in step with the WebSocket, put in step, read by their tails, or as the last
// sync left them), Files' last height, Incoming (the coins the scan found that a sync has not confirmed yet) and Last
// update (the last incremental update, apart from the syncs: when, its requests and calls, what it brought down); a
// problem's message; then
// Incremental Sync, Full Sync (which drops what was synced, keeps the key and reads everything again) and Details, each a
// row wide. It scrolls when a large text size makes it taller than the screen. Ported from `syncStatus` of the web
// wallet's page, whose details show under the pointer.
//
// The dot, as the web wallet's: the problem's colour; beating during a sync; filled green while new heights arrive and
// apply (in step); hollow and amber while following waits for its socket or puts its files in step; hollow while nothing
// follows new heights. The height is the one the files are at: the last height applied while following, else the last
// sync's.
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
    /// The height the popover's list takes, measured; it starts at a guess.
    @State private var detailsHeight: CGFloat = 520

    static let popoverWidth: CGFloat = 340
    /// Most of the screen's height under the bar, where a popover from the bar has room.
    static var popoverMaxHeight: CGFloat {
        let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.height ?? 700
        return max(320, screen - 220)
    }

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
                ScrollView {
                    details(state)
                        .background(GeometryReader { g in Color.clear.preference(key: DetailsHeight.self, value: g.size.height) })
                }
                // As wide as an iPhone 13's screen (390 points) less a margin each side; as tall as the list, up to most of
                // the screen's height, scrolling beyond.
                .frame(width: Self.popoverWidth, height: min(detailsHeight, Self.popoverMaxHeight))
                .onPreferenceChange(DetailsHeight.self) { detailsHeight = $0 }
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
        // The shielded files' height; on a server that does not serve them, the Dust's, else the unshielded outputs'. A
        // module the server does not serve gives none, whatever an earlier sync left of it.
        let v = state.view
        let shielded = v.served.shielded == false ? nil : v.following?.shieldedHeight ?? v.shieldedHeight
        let dust = v.served.dust == false ? nil : v.following?.dustHeight ?? v.dust?.height
        return shielded ?? dust ?? v.unshielded?.height
    }

    private var dotKind: Kind {
        #if DEBUG
        if let kind = DebugStatus.kind { return kind }
        #endif
        let follow = model.state?.view.following
        return !model.error.isEmpty ? .danger : model.running ? .busy : follow.map { $0.connected && $0.inStep } == true ? .live
            : follow != nil ? .waiting : .off
    }

    private var about: String {
        let follow = model.state?.view.following
        guard model.error.isEmpty else { return "a problem" }
        if model.running { return "syncing" }
        guard let follow else { return "not following" }
        return follow.connected ? (follow.inStep ? "following new heights" : "putting the files in step") : "not connected, reading the files' tails"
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
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 0) {
                StatusRow(name: "Last sync", value: lastSyncText(last), id: "status-last-sync")
                Divider()
                StatusRow(name: "KB up", value: last.map { kilobytes($0.totals.bytesUp) } ?? "–", id: "status-up")
                Divider()
                StatusRow(name: "KB down", value: last.map { kilobytes($0.totals.bytesDown) } ?? "–", id: "status-down")
                Divider()
                StatusRow(name: "WebSocket enabled", value: v.following.map { $0.connected ? "Yes, connected" : "Yes, connecting" } ?? "No",
                          id: "status-socket")
                Divider()
                StatusRow(name: "Files", value: filesText(v), id: "status-files")
                Divider()
                StatusRow(name: "Files' last height", value: height(state).map(int) ?? "–", id: "status-height")
                Divider()
                StatusRow(name: "Incoming", value: incomingText(v), id: "status-incoming")
                Divider()
                StatusRow(name: "Last update", value: updateText(state.lastUpdate), id: "status-update")
            }
            if !model.error.isEmpty { Message(text: model.error, place: "status") }
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    showing = false
                    Task { await model.sync() }
                } label: {
                    Text("Incremental Sync").frame(maxWidth: .infinity)
                }
                .buttonStyle(StatusButtonStyle(prominent: true))
                .disabled(model.running)
                .accessibilityIdentifier("sync-incremental")
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        showing = false
                        Task { await model.fullSync() }
                    } label: {
                        Text("Full Sync").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(StatusButtonStyle(prominent: false))
                    .disabled(model.running)
                    .accessibilityIdentifier("sync-full")
                    Text("Deletes what is synced on this device, keeps the key, and reads everything again")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    showing = false
                    model.tab = .details
                } label: {
                    Text("Details").frame(maxWidth: .infinity)
                }
                .buttonStyle(StatusButtonStyle(prominent: false))
                .accessibilityIdentifier("status-details")
            }
        }
        .padding(20)
    }

    /// When the last sync ended and how long it took; the step under way while one runs. A figure and its unit are
    /// joined by a space no line breaks at, so a large text size never leaves "s" or "UTC" alone on a line.
    private func lastSyncText(_ last: SyncReport?) -> String {
        if model.running {
            // Every phase under way, the shielded half's first: the two halves run at once.
            return SyncProgress(phases: model.phases, dust: model.hasDust).step
        }
        guard let last else { return "Not synced yet" }
        let ended = (try? millisecondsOf(iso: last.startedAt)).map { isoString(milliseconds: $0 + Int64(last.totals.ms.rounded())) }
        let joined = "\u{00A0}"
        return "\(ended.map(clockOf) ?? clockOf(last.startedAt))\(joined)UTC, \(ms(last.totals.ms).replacingOccurrences(of: " ", with: joined))"
    }
}

/// What keeps the files current now: the WebSocket in step (the next height applies, nothing is sent), an update reading
/// every file as of one height to put them in step, the tails read every 10 seconds while the socket is down, or nothing
/// (not following).
private func filesText(_ v: WalletView) -> String {
    guard let follow = v.following else { return v.socket?.state == .stopped ? "As the last sync left them" : "Read by syncs only" }
    if follow.connected { return follow.inStep ? "In step with the WebSocket" : "Being put in step" }
    return "Tails read every 10\u{00A0}s"
}

/// The coins the scan found that a sync has not confirmed yet.
private func incomingText(_ v: WalletView) -> String {
    let coins = v.pending, dust = v.dust?.pending ?? 0
    if coins + dust == 0 { return "None" }
    return [coins > 0 ? plural(coins, "coin") : "", dust > 0 ? plural(dust, "Dust coin") : ""].filter { !$0.isEmpty }.joined(separator: ", ")
}

/// The last incremental update: when it ended, its requests (its PIR calls when it read privately) and what it brought
/// down; "failed" when it failed.
private func updateText(_ r: SyncReport?) -> String {
    guard let r else { return "None yet" }
    let joined = "\u{00A0}"
    let ended = (try? millisecondsOf(iso: r.startedAt)).map { isoString(milliseconds: $0 + Int64((r.wallMs ?? r.totals.ms).rounded())) } ?? r.startedAt
    let calls = r.totals.calls > 0 ? " (\(plural(r.totals.calls, "call")))" : ""
    let what = r.error == nil ? "\(plural(r.totals.requests, "request"))\(calls), \(kilobytes(r.totals.bytesDown))\(joined)KB down" : "failed"
    return "\(clockOf(ended))\(joined)UTC, \(what)"
}

/// A name and its value in the status's popover, side by side with the value at the right; one under the other at the
/// accessibility text sizes, where a line holds a few words. VoiceOver reads the name, then the value; the UI tests find
/// the value by `id`.
private struct StatusRow: View {
    @Environment(\.dynamicTypeSize) private var size
    let name: String
    let value: String
    let id: String

    var body: some View {
        Group {
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).foregroundStyle(.secondary)
                    Text(value).fontWeight(.medium)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(name).foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }
}

/// The popover's buttons: a capsule a row wide and at least 50 points tall, the brand's blue filled (`prominent`) or
/// tinted; disabled, a dark grey label on a light grey capsule, drawn here because the system's disabled look of a
/// bordered button all but vanishes on the popover's white.
private struct StatusButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, prominent: prominent)
    }

    private struct Look: View {
        @Environment(\.isEnabled) private var enabled
        let configuration: ButtonStyleConfiguration
        let prominent: Bool

        var body: some View {
            configuration.label
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(!enabled ? Color.black.opacity(0.55) : prominent ? Color.white : Brand.blue)
                .background(Capsule().fill(!enabled ? Color.black.opacity(0.1) : prominent ? Brand.blue : Brand.blue.opacity(0.16)))
                .opacity(configuration.isPressed ? 0.65 : 1)
                .contentShape(Capsule())
        }
    }
}

/// The height of the popover's list, for its frame.
private struct DetailsHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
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
