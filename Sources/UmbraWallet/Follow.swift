// Following new heights: the wallet's WebSocket to the server's topics `mod-shielded.generations` and
// `mod-dust.generations` (UmbraDB's `docs/private-sync/common/generations-topic.md`), the files kept current between
// syncs, and the socket's record. Ported from the class `Follow` of the web wallet's `src/wallet.ts` and its socket's
// record (`SocketView`, the last 50 frames).
//
// Every incremental update runs the wallet's one path (`Wallet.update`, specification FR-012, FR-013 and FR-018): every
// file's missing bytes as of one target height T, the scan for the wallet's own entries, and the private read of what it
// found (the manifest of T, the masks that changed, the calls at T: what a sync sends) once the wallet's delay
// (`Wallet.readDelay`, in blocks, 0 by default) has passed since it was found. The bytes come three ways:
//
// - A topic message whose height follows the height the files are at (`Wallet.filesAt`): its bytes are appended to the
//   files held (shielded: the commitments and nullifier files; Dust: the first-coins map, the change log's entries of
//   the wallet's own records, the spend entries) and compared with the wallet's keys on the device: a new output of the
//   wallet's is a candidate, shown as incoming; a spend of one of its coins shows at once. The files are then at the
//   message's height. Nothing is sent, unless something found is due for its private read, at that height.
// - A missed height with the socket up (a message past the next one, or one while out of step): an update at the
//   height of the latest such message, a height the modules published. The WebSocket connected again, or an
//   unreadable frame: an update at the server's height. Every file is then at that height, in step with the topic.
// - The socket down: an update at the server's height about every 10 seconds.
//
// In step with the socket up and nothing due, the wallet sends nothing at all. A message at or below the files' height
// is already held. The files a message grew are saved within 30 seconds, with the state. The delay is counted from the
// height a thing was found at, against the latest height the wallet knows (`Wallet.heightSeen`: the topic's frames, and
// the `X-Umbra-Height` of the answers to its range reads).
//
// Where the web wallet runs everything on one thread, here the wallet is not an actor: a `Follow` and its wallet are
// driven from one context, their owner's actor (the app's `WalletModel`, or a test's), one call at a time. `run` reads
// the socket's events and its clock's ticks on the caller's actor, and tells the owner when the follower's work is due
// (`work`: an update). The owner runs it in its line of requests and tells the follower of every sync its user asked
// for: `syncStarted` before it, `synced` after it, passed or not. While the
// wallet works (a sync, the follower's work, the other operations that suspend: `holdFrames`, `releaseFrames`), the
// messages that arrive wait and are taken after it by the same rule, as the web wallet's. Applying a message never
// copies the files held: they are appended to in place.
//
// Where the Swift port is stricter than the web wallet: a frame whose messages do not follow the topic's schema (an
// entry that is not lower-case hex, whole entries of its file, a spend chunk that does not decode) is unreadable as a
// whole and counted as a gap, nothing of it applied; the web wallet would throw part way through such a frame. A spend
// matched from a message also clears the coin's "not spent after all" mark and its clean reads, as the sync's own
// spends phase does (the web wallet's message adds the entry alone).

import Foundation
import PsClient
import UmbraClient

/// What became of a topic's message.
public enum SocketOutcome: String, Sendable {
    case applied = "applied"
    case alreadyHeld = "already held"
    case gap = "gap"
    /// The files are at no known height: the message cannot apply until a manifest puts them in step.
    case outOfStep = "out of step"
    case waitingForTheWallet = "waiting for the wallet"
    case notATopicOfThisWallet = "not a topic of this wallet"
}

/// One message of a frame: its topic, its height, the bytes of each of its entries, and what became of it.
public struct SocketMessageView: Sendable {
    public let topic: String
    public let height: Int
    /// Per name, in the order the message gives them, the bytes it brought.
    public let entries: [(name: String, bytes: Int)]
    public var outcome: SocketOutcome

    public init(topic: String, height: Int, entries: [(name: String, bytes: Int)], outcome: SocketOutcome) {
        self.topic = topic
        self.height = height
        self.entries = entries
        self.outcome = outcome
    }
}

/// One frame received: when, its type (`subscribed`, `height`, `unreadable`, or what the server named), its size and
/// its messages.
public struct SocketFrameView: Sendable {
    public let at: String
    public let type: String
    /// Characters, as received.
    public let bytes: Int
    /// The height of its first message; nil for a frame with none.
    public let height: Int?
    public var messages: [SocketMessageView]

    public init(at: String, type: String, bytes: Int, height: Int?, messages: [SocketMessageView]) {
        self.at = at
        self.type = type
        self.bytes = bytes
        self.height = height
        self.messages = messages
    }
}

/// Where the socket stands.
public enum SocketState: String, Sendable {
    case connecting, connected, stopped
}

/// The WebSocket to the topics: its state, its counts, and the last frames. Everything here is public data, the same
/// for every wallet.
public struct SocketView: Sendable {
    public let url: String
    public let state: SocketState
    /// When the state last changed.
    public let since: String
    public let topics: [String]
    /// Frames of type `height` received.
    public let frames: Int
    /// Characters received in all, every frame counted.
    public let bytes: Int
    public let gaps: Int
    public let shieldedHeight: Int?
    public let dustHeight: Int?
    /// Whether the files are at a known height that the topic's next message follows: then the wallet sends nothing.
    public let inStep: Bool
    /// Updates made while the socket was down (the files' tails), and to put the files in step while it was up.
    public let tailReads: Int
    public let steps: Int
    /// The last frames, oldest first.
    public let log: [SocketFrameView]
    /// The last frame as received, cut after 2,000 characters.
    public let lastFrame: String

    public init(url: String, state: SocketState, since: String, topics: [String], frames: Int, bytes: Int, gaps: Int, shieldedHeight: Int?,
                dustHeight: Int?, inStep: Bool, tailReads: Int, steps: Int, log: [SocketFrameView], lastFrame: String) {
        self.url = url
        self.state = state
        self.since = since
        self.topics = topics
        self.frames = frames
        self.bytes = bytes
        self.gaps = gaps
        self.shieldedHeight = shieldedHeight
        self.dustHeight = dustHeight
        self.inStep = inStep
        self.tailReads = tailReads
        self.steps = steps
        self.log = log
        self.lastFrame = lastFrame
    }
}

/// The following as the status shows it (the web wallet's `WalletView.following`).
public struct FollowingStatus: Sendable {
    public let connected: Bool
    /// Whether the files are at a known height that the topic's next message follows.
    public let inStep: Bool
    public let shieldedHeight: Int?
    public let dustHeight: Int?
    public let frames: Int
    public let gaps: Int

    public init(connected: Bool, inStep: Bool, shieldedHeight: Int?, dustHeight: Int?, frames: Int, gaps: Int) {
        self.connected = connected
        self.inStep = inStep
        self.shieldedHeight = shieldedHeight
        self.dustHeight = dustHeight
        self.frames = frames
        self.gaps = gaps
    }
}

/// What a topics socket tells its follower, in order; `closed` is the last.
public enum TopicSocketEvent: Sendable, Equatable {
    case opened
    case message(String)
    case closed
}

/// A WebSocket as the follower uses one: the system's (`URLSessionTopicSocket`), or a test's stand-in.
public protocol TopicSocket: AnyObject {
    /// The socket's events, in the order they happened, ending after `closed`.
    var events: AsyncStream<TopicSocketEvent> { get }
    func send(_ text: String)
    /// Closes the socket; its events end with `closed`.
    func close()
}

/// A topic's message as a frame carries it.
struct TopicMessage {
    let topic: String
    let value: GenerationsMessage
    /// The spend chunks of a `mod-dust` message, decoded when the frame was read.
    let spendChunks: [SpendChunk]
}

/// A frame as read: unreadable, or its type and messages.
enum ReadFrame {
    case unreadable
    case frame(type: String, messages: [TopicMessage])
}

/// How many frames the socket's log keeps.
public let socketLogFrames = 50

/// What the follower's loop reads: a socket's event (of the socket it opened as the number given), its clock's tick,
/// the time to open another socket.
private enum LoopEvent: Sendable {
    case socket(Int, TopicSocketEvent)
    case tick
    case reconnect
}

/// The wallet's connection to the topics, and the files kept current between syncs.
public final class Follow {
    /// How long after the socket closed the follower opens another.
    public static let reconnectSeconds: Double = 3
    /// How often the files' tails are read while the socket is down, and a manifest tried while they are out of step.
    public static let tailReadSeconds: Double = 10
    /// How long after a message applied the files it grew are saved, at most.
    public static let saveAfterSeconds: Double = 30

    let wallet: Wallet
    public private(set) var stopped = false
    private var connected = false
    /// Subscriptions taken: a later one is the WebSocket connected again, a missed height.
    private var subscriptions = 0
    private var frames = 0
    private var gaps = 0
    private var tailReads = 0
    private var steps = 0
    /// The height of the latest message that showed a missed height, or came while the files were out of step, with the
    /// socket up: the next update reads every file as of it (a height the modules published) and asks the server for
    /// none. Nil after a reconnect or an unreadable frame: the update asks the server.
    private var missedHeight: Int?
    private var url = ""
    private var state: SocketState = .connecting
    private var since = isoNow()
    private var topics: [String] = []
    private var bytes = 0
    /// The last frames, each with a number of its own, so a message that waits can set its outcome once taken.
    private var log: [(serial: Int, frame: SocketFrameView)] = []
    private var serial = 0
    private var lastFrame = ""
    /// Messages that arrived while the wallet worked, each with its line in the log.
    private var waiting: [(message: TopicMessage, serial: Int, index: Int)] = []
    /// Whether the wallet works (a sync, the follower's work, another operation that suspends): messages wait for its
    /// end.
    public private(set) var holding = false
    private var socket: TopicSocket?
    /// When the next step or tail read is due, in seconds of `clock`; nil while none is (in step with the socket up).
    public private(set) var dueAt: Double?
    /// Whether the owner was asked for the follower's work and has not run it yet.
    private var workAsked = false
    /// When the files the messages grew are to be saved, in seconds of `clock`; nil while none waits.
    private var saveAt: Double?
    /// The interval of the tail reads; `run` sets it.
    var tailReadSeconds = Follow.tailReadSeconds
    /// Seconds on a monotonic clock.
    var clock: () -> Double = { monotonicMilliseconds() / 1000 }

    init(wallet: Wallet) {
        self.wallet = wallet
        url = address
    }

    /// The WebSocket's address: the server's, `ws` for `http` and `wss` for `https`.
    public var address: String {
        let server = wallet.server
        return server.hasPrefix("http") ? "ws" + server.dropFirst(4) : server
    }

    /// Whether the files are at a known height that the topic's next message follows.
    public var inStep: Bool {
        wallet.filesAt.shielded != nil && (wallet.dust == nil || wallet.filesAt.dust != nil)
    }

    // MARK: - the owner's syncs and the wallet's other work

    /// Before a sync: the messages that arrive wait for its end.
    public func syncStarted() {
        holding = true
    }

    /// After a sync, passed or not: the files are at the heights it left (`Wallet.filesAt`: a manifest's, unless a
    /// manifest was behind the files, which are read before it); the messages that arrived while it ran are applied now,
    /// those of heights the sync already read left out; and the follower's work is due at once when the files are out
    /// of step with the socket up.
    public func synced() {
        holding = false
        workAsked = false
        drain()
        schedule(soon: true)
    }

    /// Before another operation of the wallet that suspends (the read of where coins were spent, the scan's
    /// measurement, the tail reads on a return): the messages that arrive wait for its end.
    public func holdFrames() {
        holding = true
    }

    /// After such an operation: the messages that waited are taken by the rule, at the heights held.
    public func releaseFrames() {
        holding = false
        drain()
        schedule(soon: !inStep)
    }

    /// The follower's work, which the owner runs in its line of requests when told: an update (`Wallet.update`). In step
    /// with the socket up, only the private read of what a message brought, when it is due, at the height the messages
    /// left the files at; with the socket up and the files out of step, every file as of the missed message's height
    /// (the server's, after a reconnect), which puts them in step; with the socket down, every file as of the server's
    /// height. Each with the private read when it is due. Nothing when a sync ran since it was asked for (it schedules
    /// the work again).
    public func work() async {
        guard workAsked, !stopped else { return }
        workAsked = false
        holding = true
        if connected && inStep {
            if wallet.privateReadDue() {
                let at = [wallet.filesAt.shielded, wallet.filesAt.dust].compactMap { $0 }.max()
                await wallet.update(readFiles: false, height: at)
            }
        } else if connected {
            steps += 1
            let at = missedHeight
            missedHeight = nil
            await wallet.update(readFiles: true, height: at)
        } else {
            tailReads += 1
            missedHeight = nil
            await wallet.update(readFiles: true, height: nil)
        }
        holding = false
        drain()
        schedule()
    }

    /// The messages that waited, taken by the rule now.
    private func drain() {
        let taken = waiting
        waiting = []
        var applied = false
        for w in taken {
            let outcome = apply(w.message)
            applied = applied || outcome == .applied
            setOutcome(outcome, serial: w.serial, index: w.index)
        }
        if applied {
            saveSoon()
            wallet.noteChainsToCheck()
        }
    }

    private func setOutcome(_ outcome: SocketOutcome, serial: Int, index: Int) {
        guard let i = log.firstIndex(where: { $0.serial == serial }) else { return }
        log[i].frame.messages[index].outcome = outcome
    }

    /// The next update: none while the socket is up, the files in step and nothing due for its private read; at once
    /// (`soon`) for files out of step with the socket up, and when a private read is due with the socket up; else in about
    /// `tailReadSeconds`. A time already set is kept: a socket that fails to open again every few seconds does not put the
    /// tail reads off.
    func schedule(soon: Bool = false) {
        let readDue = wallet.privateReadDue()
        if stopped || (connected && inStep && !readDue) {
            dueAt = nil
            return
        }
        let now = connected && (soon || readDue)
        if dueAt != nil && !now { return }
        dueAt = clock() + (now ? 0 : tailReadSeconds)
    }

    /// The files the messages grew are saved within `saveAfterSeconds`.
    private func saveSoon() {
        if saveAt == nil && !stopped { saveAt = clock() + Follow.saveAfterSeconds }
    }

    /// At each tick of the loop: asks the owner for the follower's work when it is due, and saves the files the messages
    /// grew when that is due and the wallet does not work. Returns whether anything changed.
    func tick(_ due: () -> Void) -> Bool {
        let now = clock()
        var changed = false
        if !workAsked, let at = dueAt, now >= at {
            dueAt = nil
            workAsked = true
            due()
            changed = true
        }
        if let at = saveAt, now >= at, !holding {
            saveAt = nil
            try? wallet.saveFiles()
        }
        return changed
    }

    // MARK: - what it shows

    public var socketView: SocketView {
        SocketView(url: url, state: state, since: since, topics: topics, frames: frames, bytes: bytes, gaps: gaps, shieldedHeight: wallet.filesAt.shielded,
                   dustHeight: wallet.filesAt.dust, inStep: inStep, tailReads: tailReads, steps: steps, log: log.map(\.frame), lastFrame: lastFrame)
    }

    public var status: FollowingStatus {
        FollowingStatus(connected: connected, inStep: inStep, shieldedHeight: wallet.filesAt.shielded, dustHeight: wallet.filesAt.dust,
                        frames: frames, gaps: gaps)
    }

    private func setState(_ next: SocketState) {
        if state == next { return }
        state = next
        since = isoNow()
    }

    private func record(_ frame: SocketFrameView, _ raw: String) -> Int {
        let length = raw.utf16.count
        bytes += length
        lastFrame = length > 2000 ? "\(String(decoding: Array(raw.utf16.prefix(2000)), as: UTF16.self))… (\(length) characters in all)" : raw
        serial += 1
        log.append((serial, frame))
        if log.count > socketLogFrames { log.removeFirst(log.count - socketLogFrames) }
        return serial
    }

    // MARK: - the socket's events

    /// A socket is being opened: its address is recorded.
    public func connecting() {
        url = address
    }

    /// The socket opened: the topics of this wallet, and the subscription to send.
    public func opened() -> String {
        topics = [GenerationsMessage.topic(.shielded)] + (wallet.dust == nil ? [] : [GenerationsMessage.topic(.dust)])
        return "{\"type\":\"subscribe\",\"topics\":[\(topics.map { "\"\($0)\"" }.joined(separator: ","))]}"
    }

    /// A frame received. Returns whether the private read of what was found is due after it (the follower's work is then
    /// asked for at once, with the socket up).
    @discardableResult
    public func received(_ raw: String) -> Bool {
        let now = isoNow()
        switch Follow.read(raw, wallet: wallet) {
        case .unreadable:
            // A frame the wallet cannot read is a gap of no known height: the files are out of step until an update at
            // the server's height puts them back.
            gaps += 1
            wallet.filesAt = (nil, nil)
            missedHeight = nil
            _ = record(SocketFrameView(at: now, type: "unreadable", bytes: raw.utf16.count, height: nil, messages: []), raw)
            schedule(soon: true)
            return false
        case let .frame(type, messages):
            if type == "subscribed" {
                connected = true
                setState(.connected)
                _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: nil, messages: []), raw)
                // The WebSocket connected again: a missed height, whatever the files held (nothing is replayed); the update
                // asks the server its height. The first subscription of files in step: the next message applies, and
                // nothing is sent.
                if subscriptions > 0 {
                    wallet.filesAt = (nil, nil)
                    missedHeight = nil
                }
                subscriptions += 1
                schedule(soon: true)
                return wallet.privateReadDue()
            }
            if type != "height" {
                _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: nil, messages: []), raw)
                return false
            }
            frames += 1
            let wasInStep = inStep
            let number = serial + 1
            var records: [SocketMessageView] = []
            var applied = false
            for (index, message) in messages.enumerated() {
                var view = SocketMessageView(topic: message.topic, height: message.value.height,
                                             entries: message.value.entries.map { ($0.name, $0.bytes.count) }, outcome: .waitingForTheWallet)
                // The wallet's work changes the files: a message that arrives meanwhile waits for its end.
                if holding {
                    waiting.append((message, number, index))
                } else {
                    view.outcome = apply(message)
                    applied = applied || view.outcome == .applied
                }
                records.append(view)
            }
            _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: records.first?.height, messages: records), raw)
            if applied {
                saveSoon()
                wallet.noteChainsToCheck()
            }
            // Out of step, or something found due for its private read: the follower's work at once.
            let due = wallet.privateReadDue()
            if (wasInStep && !inStep) || due { schedule(soon: true) }
            return due
        }
    }

    /// The socket closed. Returns whether to open another, `reconnectSeconds` later: unless stopped. Nothing is replayed
    /// after a reconnect: until then the files' tails are read about every `tailReadSeconds`.
    public func closed() -> Bool {
        connected = false
        socket = nil
        if stopped { return false }
        setState(.connecting)
        schedule()
        return true
    }

    /// Stops following: the socket closes and no other opens; files the messages grew and not saved yet are saved now,
    /// unless the wallet works (what it does saves them).
    public func stop() {
        stopped = true
        setState(.stopped)
        dueAt = nil
        if saveAt != nil, !holding {
            saveAt = nil
            try? wallet.saveFiles()
        }
        socket?.close()
        socket = nil
    }

    /// Opens the socket and follows until `stop`: reads its events and its clock's ticks on the caller's actor, sends the
    /// subscription when the socket opens, opens another `reconnectSeconds` after it closes, and tells the owner when the
    /// follower's work is due (`due`); `changed` after each event that changed what it shows. `tailReadSeconds` is the
    /// interval of the tail reads (tests shorten it).
    public func run(open: (URL) -> TopicSocket = { URLSessionTopicSocket(url: $0) }, reconnectSeconds: Double = Follow.reconnectSeconds,
                    tailReadSeconds: Double = Follow.tailReadSeconds, due: () -> Void, changed: () -> Void,
                    isolation: isolated (any Actor)? = #isolation) async {
        self.tailReadSeconds = tailReadSeconds
        var made: AsyncStream<LoopEvent>.Continuation?
        let events = AsyncStream<LoopEvent>(bufferingPolicy: .unbounded) { made = $0 }
        let feed = made!
        // The clock's ticks: a few between two tail reads, at most every quarter of a second.
        let every = UInt64(Swift.min(0.25, tailReadSeconds / 4) * 1_000_000_000)
        let ticker = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: every)
                feed.yield(.tick)
            }
        }
        var relays: [Task<Void, Never>] = []
        var current = 0
        defer {
            ticker.cancel()
            for relay in relays { relay.cancel() }
            feed.finish()
        }
        func connect() {
            connecting()
            current += 1
            let number = current
            guard let target = URL(string: url), ["ws", "wss"].contains(target.scheme ?? "") else {
                // Not an address a socket opens: as a socket that closed at once.
                feed.yield(.socket(number, .closed))
                return
            }
            let socket = open(target)
            self.socket = socket
            let stream = socket.events
            relays.append(Task.detached {
                for await event in stream { feed.yield(.socket(number, event)) }
            })
        }
        connect()
        if stopped { socket?.close() }
        schedule()
        changed()
        loop: for await event in events {
            if stopped || Task.isCancelled { break }
            switch event {
            case let .socket(number, event):
                // A socket the follower no longer uses: its last events are left.
                guard number == current else { continue }
                switch event {
                case .opened:
                    socket?.send(opened())
                case let .message(raw):
                    received(raw)
                case .closed:
                    if !closed() { break loop }
                    let wait = UInt64(reconnectSeconds * 1_000_000_000)
                    relays.append(Task.detached {
                        try? await Task.sleep(nanoseconds: wait)
                        feed.yield(.reconnect)
                    })
                }
                changed()
            case .tick:
                if tick(due) { changed() }
            case .reconnect:
                connect()
                changed()
            }
        }
    }

    // MARK: - reading a frame

    /// Reads a frame: its JSON, its type, and for a `height` frame each message by the topic's schema, the entries of the
    /// wallet's own topics checked to be whole entries of their files (and the spend chunks decoded).
    static func read(_ raw: String, wallet: Wallet) -> ReadFrame {
        guard let json = try? JSON.value(raw) else { return .unreadable }
        let type = json["type"]?.string ?? "untyped"
        if type != "height" { return .frame(type: type, messages: []) }
        guard let given = json["messages"], !given.isNull else { return .frame(type: type, messages: []) }
        guard let list = given.array else { return .unreadable }
        var messages: [TopicMessage] = []
        for item in list {
            guard let topic = item["topic"]?.string, let value = item["value"], let message = try? GenerationsMessage.decode(value) else {
                return .unreadable
            }
            var chunks: [SpendChunk] = []
            func whole(_ name: String, _ size: Int) -> Bool { (message.added(name)?.count ?? 0) % size == 0 }
            if topic == GenerationsMessage.topic(.shielded) {
                guard whole("commitments", commitmentEntryBytes), whole("nullifiers", nullifierEntryBytes) else { return .unreadable }
            } else if topic == GenerationsMessage.topic(.dust) {
                guard whole("first-coins", firstCoinMapEntryBytes), whole("first-coins-changes", firstCoinChangeBytes) else { return .unreadable }
                guard (try? firstCoinChanges(message.added("first-coins-changes") ?? [])) != nil else { return .unreadable }
                let spends = message.added("spends") ?? []
                if !spends.isEmpty {
                    guard let decoded = try? decodeSpendChunks(spends) else { return .unreadable }
                    chunks = decoded
                }
            }
            messages.append(TopicMessage(topic: topic, value: message, spendChunks: chunks))
        }
        return .frame(type: type, messages: messages)
    }

    // MARK: - applying a message to the files held

    private func apply(_ message: TopicMessage) -> SocketOutcome {
        if message.topic == GenerationsMessage.topic(.shielded) { return applyShielded(message.value) }
        if message.topic == GenerationsMessage.topic(.dust) { return applyDust(message) }
        return .notATopicOfThisWallet
    }

    /// Where a message's height stands against the files': nil when it is the next one (it applies); already held; out
    /// of step (no height known); or a gap, after which the files are out of step. A message not applied for either is
    /// of a height the modules published: the update that puts the files back in step reads them as of the latest.
    private func place(_ shielded: Bool, _ height: Int) -> SocketOutcome? {
        guard let held = shielded ? wallet.filesAt.shielded : wallet.filesAt.dust else {
            missed(height)
            return .outOfStep
        }
        if height <= held { return .alreadyHeld }
        if height > held + 1 { return outOfStep(shielded, height: height) }
        return nil
    }

    /// A message of `height` not applied while the socket is up: the next update's target, when it is the latest.
    private func missed(_ height: Int?) {
        guard connected, let height else { return }
        missedHeight = Swift.max(missedHeight ?? height, height)
    }

    /// A gap: the module's files are out of step until an update puts them back, as of the latest missed height.
    private func outOfStep(_ shielded: Bool, height: Int? = nil) -> SocketOutcome {
        gaps += 1
        if shielded { wallet.filesAt.shielded = nil } else { wallet.filesAt.dust = nil }
        missed(height)
        return .gap
    }

    private func applyShielded(_ value: GenerationsMessage) -> SocketOutcome {
        let w = wallet.shielded
        wallet.see(value.height)
        if let placed = place(true, value.height) { return placed }
        let commitments = value.added("commitments") ?? []
        let nullifiers = value.added("nullifiers") ?? []
        let first = w.commitmentsHeld
        let firstNullifier = w.nullifiersHeld
        // What the message brings, worked out before anything is changed: a failure leaves the files as they were.
        var candidates: [ShieldedCandidate] = []
        var spentAt: [(coin: Int, entries: [Int])] = []
        do {
            // The new entries are scanned on the device at once; a match shows as incoming until a sync settles it.
            if !commitments.isEmpty && w.state.scanned == first {
                for hit in try RustLibrary.scan(Data(commitments), wallet.keys) {
                    let start = Int(hit) * commitmentEntryBytes
                    let entry = Array(commitments[start..<(start + commitmentEntryBytes)])
                    if try RustLibrary.pads(Array(entry[0..<commitmentPointBytes]), wallet.keys) != nil {
                        candidates.append(ShieldedCandidate(position: first + Int(hit), entry: Data(entry), tries: 0, foundHeight: value.height))
                    }
                }
            }
            // A spend shows at once, with no request.
            if !nullifiers.isEmpty {
                for (i, coin) in w.state.coins.enumerated() {
                    let matches = try nullifierMatches(nullifiers, nullifier: try Bytes.fromHex(coin.nullifier, length: 32), first: firstNullifier)
                        .filter { !coin.spentEntries.contains($0) }
                    if !matches.isEmpty { spentAt.append((i, matches)) }
                }
            }
        } catch {
            return outOfStep(true, height: value.height)
        }
        w.commitments += commitments
        w.nullifiers += nullifiers
        w.state.filesHeight = value.height
        if !commitments.isEmpty && w.state.scanned == first {
            w.state.candidates += candidates
            w.state.scanned += commitments.count / commitmentEntryBytes
        }
        for (i, entries) in spentAt {
            w.state.coins[i].spentEntries += entries
            // A new matching entry puts the question of where it was spent again, as at a sync.
            if w.state.coins[i].spend == SpendPlace.notSpent { w.state.coins[i].spend = nil }
            w.state.coins[i].cleanReads = []
        }
        wallet.filesAt.shielded = value.height
        return .applied
    }

    private func applyDust(_ message: TopicMessage) -> SocketOutcome {
        guard let w = wallet.dust, let ownerKey = wallet.keys.dustPublicKey() else { return .notATopicOfThisWallet }
        let value = message.value
        wallet.see(value.height)
        if let placed = place(false, value.height) { return placed }
        // The height's spends, as chunks of the file's format holding them alone; each names its first entry, so entries
        // held already (a read of the file past the files' height) are skipped, and an entry past the next one is a gap.
        // Checked before anything is changed.
        var next = w.spendsHeld
        var parts: [(chunk: SpendChunk, skip: Int)] = []
        for chunk in message.spendChunks {
            let skip = Swift.max(0, next - chunk.first)
            if skip >= chunk.count { continue }
            if chunk.first + skip != next { return outOfStep(false, height: value.height) }
            parts.append((chunk, skip))
            next += chunk.count - skip
        }
        let owner = [UInt8](ownerKey)
        let map = value.added("first-coins") ?? []
        let changes = value.added("first-coins-changes") ?? []
        var candidates: [DustCandidate] = []
        var records: [(chain: Int, record: Data)] = []
        do {
            if !map.isEmpty && w.state.scanned == w.mapHeld {
                candidates = try firstCoinMatches(map, keys: [owner], first: w.mapHeld).map { DustCandidate(index: $0.index, tries: 0, foundHeight: value.height) }
            }
            if !changes.isEmpty && w.state.changesHeld != nil {
                for change in try firstCoinChangesOf(changes, indexes: Set(w.state.chains.map(\.index))) {
                    let i = w.state.chains.firstIndex { $0.index == change.index }!
                    let before = records.last { $0.chain == i }?.record ?? w.state.chains[i].record
                    records.append((i, Data(try withSpentTime([UInt8](before), spentTime: change.spentTime))))
                }
            }
        } catch {
            return outOfStep(false, height: value.height)
        }
        if !map.isEmpty && w.state.scanned == w.mapHeld {
            w.state.candidates += candidates
            w.map += map
            w.state.scanned = w.mapHeld
        } else {
            w.map += map
        }
        if !changes.isEmpty, let changesHeld = w.state.changesHeld {
            for (i, record) in records { w.state.chains[i].record = record }
            w.state.changesHeld = changesHeld + changes.count / firstCoinChangeBytes
        }
        // Kept as entries in memory only (the stored spend file changes only by a read of it), walked at the next sync.
        for (chunk, skip) in parts {
            var words: [UInt32] = []
            words.reserveCapacity(chunk.count - skip)
            for i in skip..<chunk.count {
                let p = i * spendPrefixBytes
                words.append(UInt32(chunk.prefixes[p]) | UInt32(chunk.prefixes[p + 1]) << 8 | UInt32(chunk.prefixes[p + 2]) << 16
                    | UInt32(chunk.prefixes[p + 3]) << 24)
            }
            if skip == 0 {
                w.spends.append(prefixes: words, declaredTimes: chunk.declaredTimes, positions: chunk.positions, fees: chunk.fees)
            } else {
                w.spends.append(prefixes: words, declaredTimes: Array(chunk.declaredTimes[skip...]), positions: Array(chunk.positions[skip...]),
                                fees: Array(chunk.fees[skip...]))
            }
        }
        w.state.filesHeight = value.height
        wallet.filesAt.dust = value.height
        return .applied
    }
}

/// The system's WebSocket (`URLSessionWebSocketTask`) as a topics socket. A message of up to 16 MiB is taken (the
/// system's default is 1 MiB; the server disconnects a subscriber more than 1 MiB behind, and several heights can come
/// in one frame).
public final class URLSessionTopicSocket: NSObject, TopicSocket, URLSessionWebSocketDelegate, @unchecked Sendable {
    public let events: AsyncStream<TopicSocketEvent>
    private let continuation: AsyncStream<TopicSocketEvent>.Continuation
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private let lock = NSLock()
    private var ended = false

    public init(url: URL) {
        var made: AsyncStream<TopicSocketEvent>.Continuation?
        events = AsyncStream(bufferingPolicy: .unbounded) { made = $0 }
        continuation = made!
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 16 << 20
        self.session = session
        self.task = task
        task.resume()
        receive(task)
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(.string(text)):
                self.continuation.yield(.message(text))
                self.receive(task)
            case let .success(.data(data)):
                self.continuation.yield(.message(String(decoding: data, as: UTF8.self)))
                self.receive(task)
            case .success:
                self.receive(task)
            case .failure:
                self.end()
            }
        }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        let open = lock.withLock { !ended }
        if open { continuation.yield(.opened) }
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
                           reason: Data?) {
        end()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        end()
    }

    private func end() {
        let first = lock.withLock { () -> Bool in
            if ended { return false }
            ended = true
            return true
        }
        guard first else { return }
        continuation.yield(.closed)
        continuation.finish()
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
    }

    public func send(_ text: String) {
        task?.send(.string(text)) { _ in }
    }

    public func close() {
        end()
    }
}
