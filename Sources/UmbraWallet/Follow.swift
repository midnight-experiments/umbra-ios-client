// Following new heights: the wallet's WebSocket to the server's topics `shielded.generations` and
// `dust.generations` (UmbraDB's `docs/private-sync/common/generations-topic.md`), the files kept current between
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
// height a thing was found at, against the latest height the wallet knows (`Wallet.heightSeen`: the topic's frames
// applied, and the `X-Umbra-Height` of the answers to its range reads).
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
//
// A wallet that reads unshielded tokens (`Wallet.unshielded`) also subscribes to `unshielded.changes`, in a message of
// its own, with its address as the topic's filter: a server without the module or without topic filters refuses that
// message and leaves the first subscription as it is. An acknowledgement names every topic the connection holds, so the
// two are told apart by the topics named. Once the unshielded topic is acknowledged the wallet reads `changes` since
// the height its rows are synced to (every output, for a wallet that holds none), then applies each frame of the next
// height with no request, placed by the frame's own height and hash: every subscriber gets a frame a committed height,
// so one with no message of the wallet's address is a height with no change. A missed height, an incomplete message, a
// spend of an output not held, or a refused topic is read through `changes`: at once for a missed height, about every
// `tailReadSeconds` while the topic is refused and the routes are served, or a read failed. While the socket is down the
// updates made then read `changes` too. A server that serves neither sync module is followed for the unshielded topic
// alone; a module the server does not serve (`Wallet.served`) is not subscribed to and does not hold the files out of
// step.
//
// Where the web wallet reads the unshielded routes on a line of its own, here that read is the follower's work as an
// update is: asked of the owner (`due`), run in its line of requests (`work`). Frames that arrive from the moment a
// read is asked for at once until a read ends wait for it, as do those that arrive during the wallet's other work.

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
    /// A message of `unshielded.changes` that says its rows are not in it: the routes are read.
    case incomplete = "incomplete, read by the route"
}

/// One message of a frame: its topic, its height, the bytes of each of its entries, and what became of it.
public struct SocketMessageView: Sendable {
    public let topic: String
    public let height: Int
    /// Per name, in the order the message gives them, the bytes it brought; for a message of `unshielded.changes`,
    /// `created` and `spent`, each with its number of rows.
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
    /// The subscription to `unshielded.changes` on this socket, and the height the unshielded rows are synced to.
    public let unshieldedTopic: UnshieldedTopicState
    public let unshieldedHeight: Int?
    /// The last frames, oldest first.
    public let log: [SocketFrameView]
    /// The last frame as received, cut after 2,000 characters.
    public let lastFrame: String

    public init(url: String, state: SocketState, since: String, topics: [String], frames: Int, bytes: Int, gaps: Int, shieldedHeight: Int?,
                dustHeight: Int?, inStep: Bool, tailReads: Int, steps: Int, log: [SocketFrameView], lastFrame: String,
                unshieldedTopic: UnshieldedTopicState = .none, unshieldedHeight: Int? = nil) {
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
        self.unshieldedTopic = unshieldedTopic
        self.unshieldedHeight = unshieldedHeight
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

/// A frame as read whole, before anything of it is applied.
struct FrameRead {
    let type: String
    /// The messages of the `generations` topics.
    var messages: [TopicMessage] = []
    /// The frame's own height: a `height` frame's, and the height a `subscribed` frame acknowledges at.
    var height: Int?
    /// A `height` frame's block hash, hex.
    var hash: String?
    /// Whether a `height` frame gave its messages as a list (empty for a height with none of the topics held).
    var listed = false
    /// The topics a `subscribed` frame says the connection holds.
    var topics: [String]?
    /// What an `error` frame refused.
    var error: (code: String, message: String)?
    /// The messages of `unshielded.changes`: one an address the block touched.
    var unshielded: [UnshieldedChanges] = []
}

/// A frame as read: unreadable, or what it holds.
enum ReadFrame {
    case unreadable
    case frame(FrameRead)
}

/// A frame's height for the unshielded rows: its message of this wallet's address when it has one, and its line in the
/// log.
private struct UnshieldedHeight {
    let height: Int
    let hash: String?
    let message: UnshieldedChanges?
    let serial: Int
    let index: Int?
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
    /// A catch-up asked for while the wallet works (a reconnect, an unreadable frame): made again once its frames are
    /// taken, as the work's own write of the files' heights undoes it (spec 00105, C2).
    private var catchUpHeld = false
    private var socket: TopicSocket?
    /// When the next step or tail read is due, in seconds of `clock`; nil while none is (in step with the socket up).
    public private(set) var dueAt: Double?
    /// Whether the owner was asked for the follower's work and has not run it yet.
    private var workAsked = false
    /// When the files the messages grew are to be saved, in seconds of `clock`; nil while none waits.
    private var saveAt: Double?
    /// Whether the time of the next step or tail read came and the owner has not run it yet.
    private var filesDue = false
    /// Whether this socket's subscription to the `generations` topics was acknowledged.
    private var filesAcked = false
    /// Whether this socket sent the subscription to `unshielded.changes`, and what the server answered.
    private var unshieldedSent = false
    public private(set) var unshieldedSubscription: UnshieldedTopicState = .none
    /// A read of `changes` is due: the subscription was just taken, or a height was missed.
    private var unshieldedGap = true
    /// Frames that arrived while the wallet worked, or while a read of the unshielded routes was asked for at once.
    private var unshieldedWaiting: [UnshieldedHeight] = []
    /// When the next read of the unshielded routes is due, in seconds of `clock`; nil while none is.
    public private(set) var unshieldedDueAt: Double?
    /// Whether a read of the unshielded routes was asked for at once and none ended since: the topic's frames wait.
    private var unshieldedAsked = false
    /// Rises at each event a read under way may not cover: a socket opened or closed, a read asked for at once, a frame
    /// that could not be placed. A read that began before the last rise leaves what that event asked for standing.
    private var unshieldedEpoch = 0
    /// When the wallet's current work began (a sync, the follower's work, another operation that suspends): the reads
    /// of the unshielded routes ended until then, and the epoch.
    private var heldReads = 0
    private var heldEpoch = 0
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

    /// Whether the files are at a known height that the topic's next message follows. A module not served has none.
    public var inStep: Bool {
        (wallet.served.shielded == false || wallet.filesAt.shielded != nil)
            && (wallet.dust == nil || wallet.served.dust == false || wallet.filesAt.dust != nil)
    }

    /// Whether the unshielded rows are at a height the topic's next frame follows.
    public var unshieldedInStep: Bool {
        connected && unshieldedSubscription == .subscribed && !unshieldedGap && wallet.unshielded?.state.height != nil
    }

    // MARK: - the owner's syncs and the wallet's other work

    /// Before a sync: the messages that arrive wait for its end.
    public func syncStarted() {
        hold()
    }

    /// After a sync, passed or not: the files are at the heights it left (`Wallet.filesAt`: a manifest's, unless a
    /// manifest was behind the files, which are read before it); the messages that arrived while it ran are applied now,
    /// those of heights the sync already read left out; and the follower's work is due at once when the files are out
    /// of step with the socket up.
    public func synced() {
        holding = false
        workAsked = false
        filesDue = false
        tookReads()
        drain()
        schedule(soon: true)
    }

    /// Before another operation of the wallet that suspends (the read of where coins were spent, the scan's
    /// measurement, the tail reads on a return): the messages that arrive wait for its end.
    public func holdFrames() {
        hold()
    }

    /// After such an operation: the messages that waited are taken by the rule, at the heights held. Returns whether a read
    /// of the unshielded routes made during it, with the frames that waited, covers what the socket brought meanwhile:
    /// false after an event that leaves another read due or lost frames that waited (`unshieldedEpoch`: a subscription
    /// acknowledged, a frame that cannot be read or placed, the socket closed, Stop).
    @discardableResult
    public func releaseFrames() -> Bool {
        holding = false
        tookReads()
        drain()
        schedule(soon: !inStep)
        return unshieldedEpoch == heldEpoch
    }

    /// The wallet's work begins: the messages that arrive wait for its end. What the wallet reads of the follower during
    /// it is set now, on the owner's actor: whether the topic keeps the unshielded rows current.
    private func hold() {
        holding = true
        heldReads = wallet.unshieldedReads
        heldEpoch = unshieldedEpoch
        wallet.unshieldedFollowed = unshieldedInStep
    }

    /// The wallet's work ended: the reads of the unshielded routes it made, if any, are taken (`afterUnshielded`).
    private func tookReads() {
        if wallet.unshieldedReads != heldReads { afterUnshielded(epoch: heldEpoch) }
    }

    /// The follower's work, which the owner runs in its line of requests when told: an update (`Wallet.update`). In step
    /// with the socket up, only the private read of what a message brought, when it is due, at the height the messages
    /// left the files at; with the socket up and the files out of step, every file as of the missed message's height
    /// (the server's, after a reconnect), which puts them in step; with the socket down, every file as of the server's
    /// height. Each with the private read when it is due. Nothing when a sync ran since it was asked for (it schedules
    /// the work again).
    ///
    /// And the read of the unshielded routes when it is due: an update makes it while the topic does not keep the rows
    /// current; with no update, the read alone.
    ///
    /// It runs on the caller's actor, as `run` does: what it changes of the follower is changed there, between the
    /// socket's events, and only the wallet's own work (`Wallet.update`, `Wallet.readUnshielded`) runs off it.
    public func work(isolation: isolated (any Actor)? = #isolation) async {
        guard workAsked, !stopped else { return }
        workAsked = false
        let files = filesDue
        filesDue = false
        let unshielded = unshieldedDueAt.map { clock() >= $0 } ?? false
        hold()
        if !files {
            // Asked for the unshielded rows alone.
        } else if connected && inStep {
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
        if unshielded && wallet.unshieldedReads == heldReads && !stopped && !Task.isCancelled { await wallet.readUnshielded() }
        holding = false
        tookReads()
        drain()
        schedule()
    }

    /// The messages that waited, taken by the rule now; none once stopped.
    private func drain() {
        guard !stopped else { return }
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
        if catchUpHeld {
            catchUpHeld = false
            catchUp()
            schedule(soon: true)
        }
        // The unshielded frames that waited: after the read asked for, when one was.
        if !unshieldedAsked {
            let heights = unshieldedWaiting
            unshieldedWaiting = []
            for item in heights { applyUnshielded(item) }
        }
        scheduleUnshielded()
    }

    private func setOutcome(_ outcome: SocketOutcome, serial: Int, index: Int) {
        guard let i = log.firstIndex(where: { $0.serial == serial }), index < log[i].frame.messages.count else { return }
        log[i].frame.messages[index].outcome = outcome
    }

    // MARK: - the unshielded rows

    /// After the reads of the unshielded routes that the wallet's work made (a sync's, an update's, the read of `work`),
    /// passed or not, on the owner's actor and before the frames that waited are taken (`drain`): one that passed put
    /// the rows at the server's height; one that failed is tried again in about `tailReadSeconds`. Work that began before
    /// an event its reads may not cover (`unshieldedEpoch`) leaves that event's read due.
    private func afterUnshielded(epoch: Int) {
        guard let half = wallet.unshielded, !stopped, epoch == unshieldedEpoch else { return }
        unshieldedAsked = false
        unshieldedDueAt = nil
        if half.served == true && half.problem == nil {
            unshieldedGap = false
        } else if half.served != false && half.problem != nil {
            // A read that failed, a sync's included, is tried again whatever the frames keep current meanwhile: its
            // reason shows until a read passes.
            unshieldedGap = true
        }
        // A server found to serve the module after this socket opened without its subscription: it is sent now.
        if half.served == true && connected && !unshieldedSent { subscribeUnshielded() }
    }

    /// A frame of the unshielded topic that the rows cannot follow (a missed height, a frame that cannot be read or
    /// placed): the routes are read, at once unless the last read failed (then at its interval, so a server that keeps
    /// failing is asked about every `tailReadSeconds`, not at every height); a read under way does not cover it. `counted`:
    /// the frame's gap is counted already (the files').
    private func missedUnshielded(counted: Bool = false) {
        guard let half = wallet.unshielded else { return }
        if !counted { gaps += 1 }
        unshieldedGap = true
        unshieldedEpoch += 1
        scheduleUnshielded(soon: half.problem == nil)
    }

    /// The subscription to `unshielded.changes`, with the wallet's address as its filter.
    private func unshieldedSubscriptionText(_ address: String) -> String {
        "{\"type\":\"subscribe\",\"topics\":{\"\(unshieldedTopic)\":{\"address\":[\"\(address)\"]}}}"
    }

    private func subscribeUnshielded() {
        guard let half = wallet.unshielded, let socket else { return }
        socket.send(unshieldedSubscriptionText(half.address))
        unshieldedSent = true
    }

    /// The next read of the unshielded routes while the socket is up and the topic does not keep the rows current (a
    /// missed height, a read that failed, a refused topic): at once (`soon`) for a missed height, else in about
    /// `tailReadSeconds`. None while the server does not serve the module, and none while the socket is down: the updates
    /// made then read the routes too.
    private func scheduleUnshielded(soon: Bool = false) {
        let half = wallet.unshielded
        let needed = !stopped && half != nil && connected && unshieldedSubscription != .none && half?.served != false && !unshieldedInStep
        guard needed else {
            if !unshieldedAsked { unshieldedDueAt = nil }
            return
        }
        if soon {
            askUnshielded()
        } else if unshieldedDueAt == nil {
            unshieldedDueAt = clock() + tailReadSeconds
        }
    }

    /// A read of the unshielded routes at once: the frames that arrive wait for its end.
    private func askUnshielded() {
        guard !stopped, wallet.unshielded != nil else { return }
        unshieldedAsked = true
        unshieldedDueAt = clock()
        unshieldedEpoch += 1
    }

    /// A frame's height for the unshielded rows: applied now, or after the wallet's work or the read asked for.
    private func unshieldedHeight(_ item: UnshieldedHeight) {
        if holding || unshieldedAsked { unshieldedWaiting.append(item) } else { applyUnshielded(item) }
    }

    private func applyUnshielded(_ item: UnshieldedHeight) {
        guard let half = wallet.unshielded else { return }
        let (outcome, changed) = half.applyFrame(height: item.height, hash: item.hash, message: item.message)
        if let index = item.index {
            let shown: SocketOutcome
            switch outcome {
            case .applied: shown = .applied
            case .alreadyHeld: shown = .alreadyHeld
            case .gap: shown = .gap
            case .incomplete: shown = .incomplete
            case .outOfStep: shown = .outOfStep
            }
            setOutcome(shown, serial: item.serial, index: index)
        }
        switch outcome {
        case .applied:
            // Rows that changed are saved now; a height with no change of this address is saved with the files.
            if changed > 0 {
                do {
                    try wallet.unshieldedChanged()
                    // A transfer sent whose outputs now show spent frees its marks (the web wallet's `unshieldedChanged`).
                    try wallet.settleSent(scope: .unshielded)
                } catch {
                    saveSoon()
                }
            } else {
                saveSoon()
            }
        case .alreadyHeld:
            break
        case .gap, .incomplete, .outOfStep:
            // A missed height, an incomplete message, or nothing read yet.
            missedUnshielded()
        }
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
            filesDue = true
        }
        if !workAsked, filesDue || (unshieldedDueAt.map { now >= $0 } ?? false) {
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
                   dustHeight: wallet.filesAt.dust, inStep: inStep, tailReads: tailReads, steps: steps, log: log.map(\.frame), lastFrame: lastFrame,
                   unshieldedTopic: unshieldedSubscription, unshieldedHeight: wallet.unshielded?.state.height)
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

    /// A socket is being opened: its address is recorded. A new connection holds no subscription: what the last one
    /// acknowledged is not this one's.
    public func connecting() {
        url = address
        filesAcked = false
        unshieldedSent = false
        unshieldedSubscription = .none
        unshieldedGap = true
        unshieldedWaiting = []
        unshieldedAsked = false
        unshieldedDueAt = nil
        unshieldedEpoch += 1
    }

    /// The socket opened: the topics of this wallet, and the subscriptions to send, in order. The `generations` topics
    /// of the modules the server serves (or may serve: not asked yet), in one message; with none, the open socket is
    /// the connection. Then, for a wallet that reads unshielded tokens, `unshielded.changes` in a message of its own,
    /// with the wallet's address as its filter: a server that refuses it keeps the first subscription. Not to a server
    /// whose routes answered that it does not serve the module: the address is not sent to it, and a later read that
    /// finds the module served sends the subscription then (`afterUnshielded`).
    public func opened() -> [String] {
        topics = (wallet.served.shielded == false ? [] : [GenerationsMessage.topic(.shielded)])
            + (wallet.dust == nil || wallet.served.dust == false ? [] : [GenerationsMessage.topic(.dust)])
        var out: [String] = []
        if topics.isEmpty {
            filesAcked = true
            connected = true
            setState(.connected)
            schedule()
        } else {
            out.append("{\"type\":\"subscribe\",\"topics\":[\(topics.map { "\"\($0)\"" }.joined(separator: ","))]}")
        }
        if let half = wallet.unshielded, half.served != false {
            out.append(unshieldedSubscriptionText(half.address))
            unshieldedSent = true
        }
        return out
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
            catchUp()
            _ = record(SocketFrameView(at: now, type: "unreadable", bytes: raw.utf16.count, height: nil, messages: []), raw)
            schedule(soon: true)
            if unshieldedSubscription == .subscribed { missedUnshielded(counted: true) }
            return false
        case let .frame(frame):
            let type = frame.type
            if type == "subscribed" {
                _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: nil, messages: []), raw)
                // The acknowledgement names every topic the connection holds: the first one is the `generations` topics',
                // and one that names the unshielded topic is that subscription's. One that names no topic is taken as the
                // first.
                let named = frame.topics
                let files = named == nil || named!.contains(GenerationsMessage.topic(.shielded)) || named!.contains(GenerationsMessage.topic(.dust))
                if files && !filesAcked {
                    filesAcked = true
                    connected = true
                    setState(.connected)
                    // The WebSocket connected again: a missed height, whatever the files held (nothing is replayed); the
                    // update asks the server its height. The first subscription of files in step: the next message
                    // applies, and nothing is sent.
                    if subscriptions > 0 { catchUp() }
                    subscriptions += 1
                    schedule(soon: true)
                }
                if named?.contains(unshieldedTopic) == true && unshieldedSubscription != .subscribed {
                    unshieldedSubscription = .subscribed
                    topics = topics.filter { $0 != unshieldedTopic } + [unshieldedTopic]
                    // The routes up to the acknowledgement's height, then the frames: `changes` since the height the rows
                    // are synced to, or every output for a wallet that holds none. Frames that arrive meanwhile wait.
                    unshieldedGap = true
                    askUnshielded()
                }
                return wallet.privateReadDue()
            }
            if type == "error" {
                _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: nil, messages: []), raw)
                // The refusal of the unshielded topic: the one that follows the first acknowledgement, or one that names
                // it. The routes say whether the module is served at all: where they are, the rows are read about every
                // `tailReadSeconds`.
                if unshieldedSent && unshieldedSubscription == .none && (filesAcked || frame.error?.message.contains(unshieldedTopic) == true) {
                    unshieldedSubscription = .refused
                    // Not where a read already found the module not served.
                    if wallet.unshielded?.served != false { askUnshielded() }
                }
                return false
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
            for (index, message) in frame.messages.enumerated() {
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
            // The unshielded rows: the frame's own height, with the message of this wallet's address when the block
            // changed something of it. A frame with no such message is a height with no change.
            let half = wallet.unshielded
            var mine: UnshieldedChanges?
            var mineIndex: Int?
            var mineCount = 0
            for changes in frame.unshielded {
                let own = half != nil && changes.address == half!.address
                records.append(SocketMessageView(topic: unshieldedTopic, height: frame.height ?? 0,
                                                 entries: [("created", changes.created.count), ("spent", changes.spent.count)],
                                                 outcome: own ? .waitingForTheWallet : .notATopicOfThisWallet))
                if own {
                    mineCount += 1
                    mine = mine ?? changes
                    mineIndex = mineIndex ?? records.count - 1
                }
            }
            // A frame is placed by its own height and block hash and lists its messages, one at most for this wallet's
            // address (the server's frames always do): one that does not cannot be placed, and the routes are read.
            let following = half != nil && unshieldedSubscription == .subscribed
            let unplaced = following && (frame.height == nil || frame.hash == nil || !frame.listed || mineCount > 1)
            if unplaced {
                for (index, message) in records.enumerated() where message.topic == unshieldedTopic && message.outcome == .waitingForTheWallet {
                    records[index].outcome = .gap
                }
            }
            _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: records.first?.height ?? frame.height, messages: records), raw)
            if following {
                if unplaced {
                    missedUnshielded()
                } else if let height = frame.height {
                    unshieldedHeight(UnshieldedHeight(height: height, hash: frame.hash, message: mine, serial: number, index: mineIndex))
                }
            }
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
    /// after a reconnect: until then the files' tails are read about every `tailReadSeconds`, and the unshielded rows
    /// with them.
    public func closed() -> Bool {
        connected = false
        socket = nil
        unshieldedSubscription = .none
        unshieldedGap = true
        unshieldedWaiting = []
        unshieldedAsked = false
        unshieldedDueAt = nil
        unshieldedEpoch += 1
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
        unshieldedDueAt = nil
        unshieldedAsked = false
        // The frames that wait are not applied after Stop (spec 00105, C3).
        waiting = []
        unshieldedWaiting = []
        unshieldedEpoch += 1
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
                    for subscription in opened() { socket?.send(subscription) }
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

    /// Reads a frame whole, before anything of it is applied: its JSON, its type, its own height and hash, the topics a
    /// `subscribed` frame names, what an `error` frame refused, and for a `height` frame each message by its topic's
    /// schema: the entries of the wallet's own `generations` topics checked to be whole entries of their files (and the
    /// spend chunks decoded), a message of `unshielded.changes` to be `{ address, spent, created }`. One message that is
    /// not of its topic's shape makes the frame unreadable.
    static func read(_ raw: String, wallet: Wallet) -> ReadFrame {
        guard let json = try? JSON.value(raw), json.members != nil else { return .unreadable }
        var frame = FrameRead(type: json["type"]?.string ?? "untyped")
        frame.height = unshieldedInteger(json["height"])
        frame.hash = unshieldedHex32(json["hash"])
        if frame.type == "subscribed", let named = json["topics"]?.array {
            let names = named.compactMap(\.string)
            if names.count == named.count { frame.topics = names }
        }
        if frame.type == "error", let error = json["error"], error.members != nil {
            frame.error = (error["code"]?.string ?? "unknown", error["message"]?.string ?? "")
        }
        if frame.type != "height" { return .frame(frame) }
        guard let given = json["messages"], !given.isNull else { return .frame(frame) }
        guard let list = given.array else { return .unreadable }
        frame.listed = true
        for item in list {
            guard let topic = item["topic"]?.string, let value = item["value"] else { return .unreadable }
            if topic == unshieldedTopic {
                // Its value names no height: the frame's own is the block's.
                guard let changes = readUnshieldedChanges(value) else { return .unreadable }
                frame.unshielded.append(changes)
                continue
            }
            guard let message = try? GenerationsMessage.decode(value) else { return .unreadable }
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
            frame.messages.append(TopicMessage(topic: topic, value: message, spendChunks: chunks))
        }
        return .frame(frame)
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

    /// The files out of step at no known height: the next update reads them as of the server's height. While the wallet
    /// works, kept until the frames that wait are taken (`drain`), as the work's own write of the heights would undo it.
    private func catchUp() {
        if holding {
            catchUpHeld = true
            return
        }
        wallet.filesAt = (nil, nil)
        missedHeight = nil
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
        // A frame's height counts as seen once the frame is applied: a gap or a refused frame may name a height no server
        // reached (spec 00105, B1).
        wallet.see(value.height)
        return .applied
    }

    private func applyDust(_ message: TopicMessage) -> SocketOutcome {
        guard let w = wallet.dust, let ownerKey = wallet.keys.dustPublicKey() else { return .notATopicOfThisWallet }
        let value = message.value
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
            // The chain's generation path is of the record before: it is dropped, and a spend syncs the chain first.
            for (i, record) in records { changeRecord(&w.state.chains[i], to: record) }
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
        // Seen once applied (spec 00105, B1).
        wallet.see(value.height)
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
