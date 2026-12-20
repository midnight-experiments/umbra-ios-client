// The WebSocket's card of the Details screen and the sheet of every frame its log keeps, as the web wallet's
// (`socketCard`, `frameRows` and `framesSheet` in `src/ui/main.ts`). The card is a section that starts folded, its
// header the socket's state (`FoldingSection`); inside, the socket's state and since when, its address and
// topics, the heights received, the characters received in all, the heights the files are at, whether they are in step,
// the gaps, the updates made while it was down and to put the files in step, the delay before a private read; the last 4 frames, newest first, each folded with its messages' outcomes and their entries' sizes; a
// button that opens all of them; the last frame as received. Stop WebSocket closes it; Resync syncs what is missing by
// byte ranges, then opens it again. Everything here is public data, the same for every wallet.

import SwiftUI
import UmbraWallet

/// How many frames the card lists; the rest are in the sheet its button opens.
let framesShown = 4

struct SocketCard: View {
    @EnvironmentObject var model: AppModel
    let socket: SocketView?
    /// The delay, in blocks, before what is found is read privately.
    let readDelay: Int

    private var state: SocketState { socket?.state ?? .stopped }

    private var label: String {
        guard socket != nil else { return "Not open" }
        switch state {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .stopped: return "Stopped"
        }
    }

    private var tone: Tone {
        switch state {
        case .connected: return .success
        case .connecting: return .warning
        case .stopped: return .plain
        }
    }

    private var note: String {
        if socket == nil {
            return "Not open: no new height reaches the wallet on its own. Resync reads what is missing from the files by byte ranges, then opens the "
                + "WebSocket."
        }
        if state == .stopped {
            return "Stopped: no new height reaches the wallet. Resync reads what is missing from the files by byte ranges, then opens the WebSocket again."
        }
        return "In step, each new height's public entries arrive here, are appended to the files held and scanned, and the wallet sends nothing "
            + "unless they hold something of its own. Out of step (a gap, a reconnect), an update reads every file's missing bytes as of one "
            + "height, the missed message's or else the server's, and the files are in step at it; while the socket is down, an update does so "
            + "about every 10 seconds, as of the server's height. What is found is read privately after the delay set in Config, at the height "
            + "the files are at."
    }

    var body: some View {
        FoldingSection(key: "socket") {
            HStack(spacing: 8) {
                Text("WebSocket")
                Badge(text: label, tone: tone).accessibilityIdentifier("socket-state")
            }
        } content: {
            if let k = socket {
                Pair(name: "Address", value: k.url, mono: true, long: true)
                Pair(name: "Topics", value: k.topics.isEmpty ? "–" : k.topics.joined(separator: "\n"), long: true)
                Pair(name: "\(label) since", value: "\(clockOf(k.since)) UTC")
                Pair(name: "Heights received", value: int(k.frames), valueID: "socket-frames")
                Pair(name: "Received in all", value: bytes(k.bytes))
                Pair(name: "Files at height", value: "shielded \(k.shieldedHeight.map(int) ?? "–"), Dust \(k.dustHeight.map(int) ?? "–")",
                     valueID: "socket-heights")
                Pair(name: "Files", value: k.inStep ? "in step: the next height applies" : "out of step: an update reads them as of one height",
                     valueID: "socket-files")
                if model.view?.unshielded != nil {
                    Pair(name: "Unshielded outputs", value: "\(k.unshieldedTopic == .subscribed ? "topic subscribed" : k.unshieldedTopic == .refused ? "topic refused" : "topic not subscribed"), at height \(k.unshieldedHeight.map(int) ?? "–")",
                         valueID: "socket-unshielded")
                }
                Pair(name: "Gaps", value: int(k.gaps), valueID: "socket-gaps")
                Pair(name: "Updates while down, to get in step", value: "\(int(k.tailReads)), \(int(k.steps))", valueID: "socket-checks")
                Pair(name: "Reading what is found", value: readDelay == 0 ? "at once" : "after \(plural(readDelay, "block"))", valueID: "socket-schedule")
            }
            Text(note).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if state == .stopped {
                Button("Resync") { Task { await model.resync() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running)
                    .accessibilityIdentifier("socket-resync")
            } else {
                Button("Stop WebSocket") { Task { await model.stopSocket() } }
                    .buttonStyle(.bordered)
                    .disabled(model.running)
                    .accessibilityIdentifier("socket-stop")
            }
            if let k = socket {
                let frames = Array(k.log.reversed())
                if frames.isEmpty {
                    Text("No frame received yet.").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("The last \(plural(Swift.min(frames.count, framesShown), "frame")), newest first")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                    ForEach(Array(frames.prefix(framesShown).enumerated()), id: \.offset) { _, f in FrameRow(frame: f) }
                }
                if frames.count > framesShown {
                    Button("See all \(int(frames.count)) frames") { model.sheet = .frames }
                        .accessibilityIdentifier("socket-all-frames")
                }
                if !k.lastFrame.isEmpty {
                    Fold(key: "socket:last-frame") {
                        Text("The last frame as received").font(.callout)
                    } content: {
                        BreakingText(text: k.lastFrame, font: .caption2.monospaced())
                    }
                    .accessibilityIdentifier("socket-last-frame")
                }
            }
        }
    }
}

/// One frame of the log, folded: its time and height (or its type), its size, what became of its messages; on a tap,
/// each message's outcome and its entries' sizes.
struct FrameRow: View {
    let frame: SocketFrameView

    private var outcomes: [String] {
        var seen: [String] = []
        for m in frame.messages where !seen.contains(m.outcome.rawValue) { seen.append(m.outcome.rawValue) }
        return seen
    }

    private var cells: [(String, String)] {
        frame.messages.flatMap { m -> [(String, String)] in
            var topic = m.topic
            // The unshielded topic's entries are rows, not bytes of a file.
            let rows = topic == unshieldedTopic
            if topic.hasSuffix(".generations") { topic.removeLast(".generations".count) }
            if rows { topic = "unshielded" }
            return [("\(topic): result", m.outcome.rawValue)]
                + m.entries.map { ("\(topic): \($0.name)", rows ? plural($0.bytes, "row") : $0.bytes == 0 ? "empty" : bytes($0.bytes)) }
        }
    }

    var body: some View {
        Fold(key: "frame:\(frame.at)") {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(clockOf(frame.at)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(frame.height.map { "height \(int($0))" } ?? frame.type).font(.callout)
                    Spacer(minLength: 8)
                    Text(bytes(frame.bytes)).font(.callout.monospacedDigit())
                }
                if !outcomes.isEmpty {
                    Text(outcomes.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("frame-row")
        } content: {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in Pair(name: cell.0, value: cell.1) }
            if frame.messages.isEmpty {
                Text(frame.type == "subscribed"
                     ? "The server took the subscription. A height that follows the files' applies; after a reconnect an update reads every file as "
                        + "of the server's height, which puts them in step."
                     : "A frame with no topic message.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Every frame the log holds, newest first, drawn again as frames arrive.
struct FramesSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let frames = Array((model.view?.socket?.log ?? []).reversed())
        NavigationStack {
            List {
                Section {
                    Text(frames.isEmpty ? "No frame received yet." : "The last \(plural(frames.count, "frame")), newest first. The log keeps 50.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("frames-count")
                }
                Section {
                    ForEach(Array(frames.enumerated()), id: \.offset) { _, f in FrameRow(frame: f) }
                }
            }
            .navigationTitle("WebSocket frames")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
