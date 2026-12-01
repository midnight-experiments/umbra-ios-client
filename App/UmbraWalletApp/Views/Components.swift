// The pieces the screens share, in native controls: the brand's colours and the Midnight mark, a badge, a pair of a
// name and a value, a folded row (the web wallet's accordion rows, here a disclosure group whose open state the model
// keeps), a sync's phases, and the Receive and Send bar. Each screen has the web wallet's context: the Wallet on the
// brand's blue, the Details light, the Config dark.

import SwiftUI
import UmbraWallet

enum Brand {
    /// Midnight's blue, `#0000FE`.
    static let blue = Color(red: 0, green: 0, blue: 254 / 255)
    static let deepBlue = Color(red: 0, green: 0, blue: 60 / 255)
    static let black = Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255)
    static let success = Color(red: 47 / 255, green: 191 / 255, blue: 113 / 255)
    static let warning = Color(red: 232 / 255, green: 163 / 255, blue: 61 / 255)
    static let danger = Color(red: 229 / 255, green: 72 / 255, blue: 77 / 255)
}

/// The Midnight mark: a ring and three squares, from the web wallet's header (a 343.02 × 343.02 drawing).
struct MidnightMark: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 343.02
        let o = CGPoint(x: rect.midX - 171.51 * s, y: rect.midY - 171.51 * s)
        var p = Path()
        p.addEllipse(in: CGRect(x: o.x, y: o.y, width: 343.02 * s, height: 343.02 * s))
        p.addEllipse(in: CGRect(x: o.x + 31.63 * s, y: o.y + 31.63 * s, width: 279.76 * s, height: 279.76 * s))
        for y in [155.41, 104.58, 53.75] {
            p.addRect(CGRect(x: o.x + 155.41 * s, y: o.y + y * s, width: 32.2 * s, height: 32.2 * s))
        }
        return p
    }
}

enum Tone {
    case plain, success, warning, danger
}

/// A small capsule of text: a coin's state, a chain's check, the network.
struct Badge: View {
    let text: String
    var tone: Tone = .plain

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(line, lineWidth: 1))
    }

    private var fill: Color {
        switch tone {
        case .plain: return Color.primary.opacity(0.08)
        case .success: return Brand.success.opacity(0.18)
        case .warning: return Brand.warning.opacity(0.18)
        case .danger: return Brand.danger.opacity(0.18)
        }
    }

    private var line: Color {
        switch tone {
        case .plain: return Color.primary.opacity(0.2)
        case .success: return Brand.success.opacity(0.5)
        case .warning: return Brand.warning.opacity(0.5)
        case .danger: return Brand.danger.opacity(0.5)
        }
    }
}

/// Text that wraps at any character, as the web wallet's `break` class: a hash, an address, a JSON value. Its characters
/// are joined by zero-width spaces for the line breaker alone, so a line never ends in a hyphen the text does not hold;
/// accessibility (and the UI tests) read the text as it is. It is not selectable, because a copy would hold the
/// zero-width spaces: an address has a Copy button.
struct BreakingText: View {
    let text: String
    var font: Font = .callout.monospaced()

    var body: some View {
        Text(text.map(String.init).joined(separator: "\u{200B}"))
            .font(font)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
    }
}

/// A name and its value on one line; a long value (a hex string, an address) under its name instead.
struct Pair: View {
    let name: String
    let value: String
    var mono = false
    var long = false
    /// What the UI tests find the value by.
    var valueID = ""

    var body: some View {
        if long {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.caption).foregroundStyle(.secondary)
                BreakingText(text: value, font: mono ? .caption.monospaced() : .callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(name).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Text(value)
                    .font(mono ? .callout.monospaced() : .callout)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier(valueID)
            }
            .font(.callout)
        }
    }
}

/// A row that opens on a tap: `key` names it among the rows the model keeps open.
struct Fold<Label: View, Content: View>: View {
    @EnvironmentObject var model: AppModel
    let key: String
    @ViewBuilder let label: () -> Label
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { model.open.contains(key) }, set: { open in
            if open { model.open.insert(key) } else { model.open.remove(key) }
        })) {
            content()
        } label: {
            label()
        }
    }
}

/// A sync's phases, folded: each a phase with its ordinal, its time and the bytes it sent and received; its requests,
/// calls and note on a tap; the total under them.
struct PhaseRows: View {
    let phases: [PhaseCost]
    let totals: CostTotals?
    let key: String

    var body: some View {
        ForEach(Array(phases.enumerated()), id: \.offset) { i, p in
            Fold(key: "\(key):\(i)") {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(String(format: "%02d", i + 1)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(p.phase).font(.callout)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(ms(p.ms)).font(.callout.monospacedDigit())
                        if p.bytesUp + p.bytesDown > 0 {
                            Text(upDown(p.bytesUp, p.bytesDown)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            } content: {
                ForEach(cells(p), id: \.0) { name, value in Pair(name: name, value: value) }
                if let note = p.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
        }
        if let totals {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Total").font(.callout.weight(.semibold))
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(ms(totals.ms)).font(.callout.weight(.semibold).monospacedDigit())
                        Text(upDown(totals.bytesUp, totals.bytesDown)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Text("\(plural(totals.requests, "request")), \(plural(totals.calls, "PIR call")); \(ms(totals.networkMs)) of the time on the network")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// A phase's other figures; one that says nothing (0, 0 B, 0 ms) is left out.
    private func cells(_ p: PhaseCost) -> [(String, String)] {
        [("Requests", String(p.requests)), ("PIR calls", String(p.calls)), ("Up", bytes(p.bytesUp)), ("Down", bytes(p.bytesDown)),
         ("Of the time, network", ms(p.networkMs))]
            .filter { !["0", "0 B", "0 ms"].contains($0.1) }
    }
}

/// Receive and Send, at the foot of every screen while a wallet is open, in the screen's context: on the brand's blue,
/// Send is white with blue text; on light, blue with white text; on dark, white with black text.
struct ActionBar: View {
    @EnvironmentObject var model: AppModel
    let tab: Tab

    var body: some View {
        HStack(spacing: 12) {
            Button("Receive") { model.sheet = .receive }
                .buttonStyle(Pill(fill: quiet, text: quietText))
                .accessibilityIdentifier(model.tab == tab ? "receive" : "receive-\(tab.rawValue)")
            Button("Send") { model.openSend() }
                .buttonStyle(Pill(fill: strong, text: strongText))
                .accessibilityIdentifier(model.tab == tab ? "send" : "send-\(tab.rawValue)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(background.ignoresSafeArea(edges: .horizontal))
    }

    private var background: Color {
        switch tab {
        case .wallet: return Brand.blue
        case .details: return Color(.systemGroupedBackground)
        case .config: return Brand.black
        }
    }

    private var strong: Color { tab == .details ? Brand.blue : .white }
    private var strongText: Color { tab == .wallet ? Brand.blue : tab == .details ? .white : Brand.black }
    private var quiet: Color { tab == .details ? Color.black.opacity(0.06) : Color.white.opacity(0.16) }
    private var quietText: Color { tab == .details ? Brand.blue : .white }
}

/// A full-width capsule button of one fill and one text colour.
struct Pill: ButtonStyle {
    let fill: Color
    let text: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(text)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Capsule().fill(fill))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The text of a problem, or of a notice, in the tones of the screen's context: on the brand's blue, on dark, on light.
struct Message: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    var bad = true
    var onBlue = false
    /// What the UI tests find it by, beside `problem` or `notice`: each screen's own, as several screens show one.
    var place = ""

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier((place.isEmpty ? "" : "\(place)-") + (bad ? "problem" : "notice"))
    }

    private var color: Color {
        if onBlue { return bad ? Color(red: 1, green: 0.83, blue: 0.84) : Color(red: 0.79, green: 0.97, blue: 0.86) }
        if scheme == .dark { return bad ? Color(red: 0.95, green: 0.49, blue: 0.51) : Color(red: 0.37, green: 0.84, blue: 0.6) }
        return bad ? Color(red: 0.75, green: 0.2, blue: 0.23) : Color(red: 0.11, green: 0.5, blue: 0.29)
    }
}
