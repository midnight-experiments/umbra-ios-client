// Following new heights: the wallet's WebSocket to the server's topics `mod-shielded.generations` and
// `mod-dust.generations` (UmbraDB's `docs/private-sync/common/generations-topic.md`), the schedule of its syncs while
// connected, and the socket's record. Ported from the class `Follow` of the web wallet's `src/wallet.ts` and its
// socket's record (`SocketView`, the last 50 frames).
//
// Each height's message is appended to the files held (shielded: the commitments and nullifier files; Dust: the
// first-coins map, the change log's entries of the wallet's own records, the spend entries) and compared with the
// wallet's keys on the device: a new output of the wallet's is a candidate, a spend of one of its coins shows at once.
// A message applies only when it is the next height of the files; one at or below it is already held; one past the
// next is a gap, left to the next sync. A sync, which reads the manifests and the masks and makes the PIR calls, runs on
// its user's request only: never because a message held something of the wallet's, nor when the subscription is taken.
// The one schedule is a setting, off by default: a sync every `everyHeights` heights (0: none), whatever they brought.
//
// Where the web wallet runs everything on one thread, here the wallet is not an actor: a `Follow` and its wallet are
// driven from one context, their owner's actor (the app's `WalletModel`, or a test's), one call at a time. `run`
// reads the socket's events on the caller's actor. The owner runs the syncs (`syncDue` tells it one is due) and tells
// the follower of each: `syncStarted` before it, `synced` or `syncFailed` after it. While a sync runs, the messages
// that arrive wait and are taken after it by the same rule, as the web wallet's; the same holds for the other wallet
// operations that suspend (`holdFrames`, `releaseFrames`), which the web wallet does not need. Applying a message never
// copies the files held: they are appended to in place. Nothing is saved here: the next sync, which reads the files
// from the counts held, saves them through its journal; until then storage holds the last sync's whole state.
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
    case leftForTheNextSync = "left for the next sync"
    case waitingForTheSync = "waiting for the sync"
    case droppedTheSyncFailed = "dropped: the sync failed"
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
    /// The schedule: a sync every `everyHeights` frames, `sinceSync` of them received since the last one.
    public let everyHeights: Int
    public let sinceSync: Int
    /// The last frames, oldest first.
    public let log: [SocketFrameView]
    /// The last frame as received, cut after 2,000 characters.
    public let lastFrame: String

    public init(url: String, state: SocketState, since: String, topics: [String], frames: Int, bytes: Int, gaps: Int, shieldedHeight: Int?,
                dustHeight: Int?, everyHeights: Int, sinceSync: Int, log: [SocketFrameView], lastFrame: String) {
        self.url = url
        self.state = state
        self.since = since
        self.topics = topics
        self.frames = frames
        self.bytes = bytes
        self.gaps = gaps
        self.shieldedHeight = shieldedHeight
        self.dustHeight = dustHeight
        self.everyHeights = everyHeights
        self.sinceSync = sinceSync
        self.log = log
        self.lastFrame = lastFrame
    }
}

/// The following as the status shows it (the web wallet's `WalletView.following`).
public struct FollowingStatus: Sendable {
    public let connected: Bool
    public let shieldedHeight: Int?
    public let dustHeight: Int?
    public let frames: Int
    public let gaps: Int

    public init(connected: Bool, shieldedHeight: Int?, dustHeight: Int?, frames: Int, gaps: Int) {
        self.connected = connected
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

/// The wallet's connection to the topics, and the schedule of its syncs while connected.
public final class Follow {
    /// How long after the socket closed the follower opens another.
    public static let reconnectSeconds: Double = 3

    let wallet: Wallet
    /// The setting: a sync every this many heights, whatever they brought; 0 (the default): none, a sync runs on its
    /// user's request only.
    public let everyHeights: Int
    public private(set) var stopped = false
    private var connected = false
    private var frames = 0
    private var gaps = 0
    private var sinceSync = 0
    private var url = ""
    private var state: SocketState = .connecting
    private var since = isoNow()
    private var topics: [String] = []
    private var bytes = 0
    /// The last frames, each with a number of its own, so a message that waits can set its outcome once taken.
    private var log: [(serial: Int, frame: SocketFrameView)] = []
    private var serial = 0
    private var lastFrame = ""
    /// The height the files held are at, per module: a message applies only when it is the next one.
    private var at: (shielded: Int?, dust: Int?) = (nil, nil)
    /// Messages that arrived during a sync (or another operation of the wallet that suspends), each with its line in
    /// the log.
    private var waiting: [(message: TopicMessage, serial: Int, index: Int)] = []
    /// Whether the wallet is in a sync, or another operation that suspends: messages wait for its end.
    public private(set) var holding = false
    private var socket: TopicSocket?

    init(wallet: Wallet, everyHeights: Int) {
        self.wallet = wallet
        self.everyHeights = Swift.max(0, everyHeights)
        url = address
        synced()
    }

    /// The WebSocket's address: the server's, `ws` for `http` and `wss` for `https`.
    public var address: String {
        let server = wallet.server
        return server.hasPrefix("http") ? "ws" + server.dropFirst(4) : server
    }

    // MARK: - the owner's syncs

    /// Before a sync: the messages that arrive wait for its end.
    public func syncStarted() {
        holding = true
    }

    /// After a sync that passed: the files are at the manifests' heights, unless a manifest was behind the files (the
    /// files are read before it): that module's files are then at no known height, and its messages wait for the next
    /// sync. The messages that arrived while it ran are applied now, those of heights the sync already read left out.
    public func synced() {
        synced(shielded: wallet.shielded.filesHeight, dust: wallet.dust?.filesHeight)
    }

    /// `synced()` with the heights given: what a test's stand-in sync reached.
    func synced(shielded: Int?, dust: Int?) {
        holding = false
        at = (shielded, dust)
        sinceSync = 0
        takeWaiting()
    }

    /// After a sync that failed part way: what the files hold is not known to be one height's, so the next sync
    /// catches up.
    public func syncFailed() {
        holding = false
        if !waiting.isEmpty { gaps += 1 }
        for w in waiting { setOutcome(.droppedTheSyncFailed, serial: w.serial, index: w.index) }
        waiting = []
        at = (nil, nil)
    }

    /// Before another operation of the wallet that suspends (the read of where coins were spent, the scan's
    /// measurement): the messages that arrive wait for its end.
    public func holdFrames() {
        holding = true
    }

    /// After such an operation: the messages that waited are taken by the rule, at the heights held.
    public func releaseFrames() {
        holding = false
        takeWaiting()
    }

    private func takeWaiting() {
        let taken = waiting
        waiting = []
        for w in taken { setOutcome(apply(w.message), serial: w.serial, index: w.index) }
    }

    private func setOutcome(_ outcome: SocketOutcome, serial: Int, index: Int) {
        guard let i = log.firstIndex(where: { $0.serial == serial }) else { return }
        log[i].frame.messages[index].outcome = outcome
    }

    // MARK: - what it shows

    public var socketView: SocketView {
        SocketView(url: url, state: state, since: since, topics: topics, frames: frames, bytes: bytes, gaps: gaps, shieldedHeight: at.shielded,
                   dustHeight: at.dust, everyHeights: everyHeights, sinceSync: sinceSync, log: log.map(\.frame), lastFrame: lastFrame)
    }

    public var status: FollowingStatus {
        FollowingStatus(connected: connected, shieldedHeight: at.shielded, dustHeight: at.dust, frames: frames, gaps: gaps)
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

    /// A frame received. Returns whether a sync is due: every `everyHeights` heights when that setting is on, never
    /// otherwise. The owner starts it, or lets it join the sync that runs.
    public func received(_ raw: String) -> Bool {
        let now = isoNow()
        switch Follow.read(raw, wallet: wallet) {
        case .unreadable:
            // A frame the wallet cannot read is a gap: the next sync catches up through the routes.
            gaps += 1
            _ = record(SocketFrameView(at: now, type: "unreadable", bytes: raw.utf16.count, height: nil, messages: []), raw)
            return false
        case let .frame(type, messages):
            if type == "subscribed" {
                connected = true
                setState(.connected)
                _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: nil, messages: []), raw)
                // No sync starts here: what was published before the subscription waits for its user's request.
                sinceSync = 0
                return false
            }
            if type != "height" {
                _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: nil, messages: []), raw)
                return false
            }
            frames += 1
            let number = serial + 1
            var records: [SocketMessageView] = []
            for (index, message) in messages.enumerated() {
                var view = SocketMessageView(topic: message.topic, height: message.value.height,
                                             entries: message.value.entries.map { ($0.name, $0.bytes.count) }, outcome: .waitingForTheSync)
                // A sync reads the same heights from the routes: a message that arrives while one runs waits for its end.
                if holding {
                    waiting.append((message, number, index))
                } else {
                    view.outcome = apply(message)
                }
                records.append(view)
            }
            _ = record(SocketFrameView(at: now, type: type, bytes: raw.utf16.count, height: records.first?.height, messages: records), raw)
            // The setting, off by default: a sync every `everyHeights` heights, whatever the messages brought.
            guard everyHeights > 0 else { return false }
            sinceSync += 1
            if sinceSync >= everyHeights {
                sinceSync = 0
                return true
            }
            return false
        }
    }

    /// The socket closed. Returns whether to open another, `reconnectSeconds` later: unless stopped. After a reconnect
    /// nothing is replayed: the next sync reads the files from the counts held.
    public func closed() -> Bool {
        connected = false
        socket = nil
        if stopped { return false }
        setState(.connecting)
        return true
    }

    /// Stops following: the socket closes and no other opens.
    public func stop() {
        stopped = true
        setState(.stopped)
        socket?.close()
        socket = nil
    }

    /// Opens the socket and follows until `stop`: reads its events on the caller's actor, sends the subscription when it
    /// opens, and opens another `reconnectSeconds` after it closes. `syncDue` is called when a sync is due, `changed`
    /// after each event; both on the caller's actor.
    public func run(open: (URL) -> TopicSocket = { URLSessionTopicSocket(url: $0) }, reconnectSeconds: Double = Follow.reconnectSeconds,
                    syncDue: () -> Void, changed: () -> Void, isolation: isolated (any Actor)? = #isolation) async {
        while !stopped && !Task.isCancelled {
            connecting()
            guard let target = URL(string: url), ["ws", "wss"].contains(target.scheme ?? "") else {
                // Not an address a socket opens: as a socket that closed at once.
                if !closed() { break }
                changed()
                try? await Task.sleep(nanoseconds: UInt64(reconnectSeconds * 1_000_000_000))
                continue
            }
            let socket = open(target)
            self.socket = socket
            if stopped { socket.close() }
            for await event in socket.events {
                if stopped { break }
                switch event {
                case .opened:
                    socket.send(opened())
                case let .message(raw):
                    if received(raw) { syncDue() }
                case .closed:
                    break
                }
                changed()
            }
            let again = closed()
            changed()
            if !again { break }
            try? await Task.sleep(nanoseconds: UInt64(reconnectSeconds * 1_000_000_000))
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

    private func applyShielded(_ value: GenerationsMessage) -> SocketOutcome {
        let w = wallet.shielded
        // A height the files already hold is left out; one past the next is a gap, which the next sync closes.
        guard let held = at.shielded else { return .leftForTheNextSync }
        if value.height <= held { return .alreadyHeld }
        if value.height > held + 1 {
            gaps += 1
            at.shielded = nil
            return .gap
        }
        let commitments = value.added("commitments") ?? []
        let nullifiers = value.added("nullifiers") ?? []
        let first = w.commitmentsHeld
        let firstNullifier = w.nullifiersHeld
        // What the message brings, worked out before anything is changed: a failure leaves the files as they were.
        var candidates: [ShieldedCandidate] = []
        var spentAt: [(coin: Int, entries: [Int])] = []
        do {
            // The new entries are scanned on the device at once; a match waits for the next scheduled sync's call.
            if !commitments.isEmpty && w.state.scanned == first {
                for hit in try RustLibrary.scan(Data(commitments), wallet.keys) {
                    let start = Int(hit) * commitmentEntryBytes
                    let entry = Array(commitments[start..<(start + commitmentEntryBytes)])
                    if try RustLibrary.pads(Array(entry[0..<commitmentPointBytes]), wallet.keys) != nil {
                        candidates.append(ShieldedCandidate(position: first + Int(hit), entry: Data(entry), tries: 0))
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
            gaps += 1
            at.shielded = nil
            return .gap
        }
        w.commitments += commitments
        w.nullifiers += nullifiers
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
        at.shielded = value.height
        return .applied
    }

    private func applyDust(_ message: TopicMessage) -> SocketOutcome {
        guard let w = wallet.dust, let ownerKey = wallet.keys.dustPublicKey() else { return .notATopicOfThisWallet }
        let value = message.value
        guard let held = at.dust else { return .leftForTheNextSync }
        if value.height <= held { return .alreadyHeld }
        if value.height > held + 1 {
            gaps += 1
            at.dust = nil
            return .gap
        }
        let owner = [UInt8](ownerKey)
        let map = value.added("first-coins") ?? []
        let changes = value.added("first-coins-changes") ?? []
        var candidates: [DustCandidate] = []
        var records: [(chain: Int, record: Data)] = []
        do {
            if !map.isEmpty && w.state.scanned == w.mapHeld {
                candidates = try firstCoinMatches(map, keys: [owner], first: w.mapHeld).map { DustCandidate(index: $0.index, tries: 0) }
            }
            if !changes.isEmpty && w.state.changesHeld != nil {
                for change in try firstCoinChangesOf(changes, indexes: Set(w.state.chains.map(\.index))) {
                    let i = w.state.chains.firstIndex { $0.index == change.index }!
                    let before = records.last { $0.chain == i }?.record ?? w.state.chains[i].record
                    records.append((i, Data(try withSpentTime([UInt8](before), spentTime: change.spentTime))))
                }
            }
        } catch {
            gaps += 1
            at.dust = nil
            return .gap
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
        // The height's spends, as one chunk of the file's format holding them alone: kept as entries, walked at the
        // next sync.
        for chunk in message.spendChunks {
            if chunk.first != w.spendsHeld {
                gaps += 1
                return .gap
            }
            var words: [UInt32] = []
            words.reserveCapacity(chunk.count)
            for i in 0..<chunk.count {
                let p = i * spendPrefixBytes
                words.append(UInt32(chunk.prefixes[p]) | UInt32(chunk.prefixes[p + 1]) << 8 | UInt32(chunk.prefixes[p + 2]) << 16
                    | UInt32(chunk.prefixes[p + 3]) << 24)
            }
            w.spends.append(prefixes: words, declaredTimes: chunk.declaredTimes, positions: chunk.positions, fees: chunk.fees)
        }
        at.dust = value.height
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
