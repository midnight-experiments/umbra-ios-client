// The chain's node, for a transfer: a second reading of the root a spend states, the node's verdict, and the
// submission. Ported from the web wallet's `src/send/node.ts` (`umbra-web-client` 3ba6dfb), function for function:
//
// - **JSON-RPC over one WebSocket** (`NodeConnection`), opened for the transfer and closed after it; the socket is the
//   follower's (`TopicSocket`: the system's `URLSessionWebSocketTask`, or a test's stand-in).
// - **The root** (`zswapRootAt`: `midnight_zswapStateRoot` of the block at a height): the node's own Zswap root after
//   that block, the field element in SCALE compact form. The wallet compares it with the root its paths lead to.
// - **The extrinsic** (`extrinsicFor`): a Midnight transaction travels as the unsigned extrinsic
//   `Midnight.send_mn_transaction(bytes)`, version 4; the pallet's and the call's indexes are read from the node's
//   metadata (`Metadata.swift`), not assumed.
// - **The node's verdict before submission** (`nodeVerdict`: `TaggedTransactionQueue_validate_transaction`, a read): the
//   node checks the extrinsic against its newest state as its pool would, and takes nothing.
// - **Submission** (`submitTransaction`: `author_submitAndWatchExtrinsic`), which follows the extrinsic into a block and
//   to finality. It spends the coins and cannot be undone: nothing in this phase calls it but the tests, against a
//   stand-in node on 127.0.0.1.
//
// What crosses here is the proved, bound transaction, which every node sees once it is submitted: not a secret.

import Foundation
import UmbraClient

/// A refusal of the node, with its own words: `<method>: <message> (<data>)`, as the web wallet's `NodeRefusal`.
public struct NodeRefusal: Error, CustomStringConvertible, Sendable {
    public let method: String
    public let code: Int?
    public let message: String?
    public let data: JSONValue?

    public var description: String {
        let detail = data.map { " (\($0.string ?? $0.compactText))" } ?? ""
        return "\(method): \(message ?? "refused")\(detail)"
    }
}

/// A submission the node took whose outcome is not known: no block came within the time after the node's first status,
/// or the node failed the lookup of the block that holds it. Not a refusal, whatever its words: the transaction may be
/// in the chain, so what it spends stays marked.
public struct SubmissionUnknown: Error, CustomStringConvertible, Sendable {
    public let reason: String

    public init(_ reason: String) { self.reason = reason }

    public var description: String { reason }
}

/// A subscription's notifications, handed to its handler one at a time and in the order they came.
private final class Delivery {
    let handler: (JSONValue) -> Void
    var pending: [JSONValue] = []
    /// Whether a caller is handing them out: whoever finds it idle hands out every one that waits.
    var draining = false

    init(_ handler: @escaping (JSONValue) -> Void) { self.handler = handler }
}

/// One JSON-RPC connection to a node over a WebSocket. Calls are answered in any order; a subscription's notifications
/// that arrive before its identifier is known are kept for it, and handed out before any later one.
public final class NodeConnection: @unchecked Sendable {
    private let socket: TopicSocket
    private let url: String
    private let lock = NSLock()
    private var next = 1
    private var waiting: [Int: (method: String, continuation: CheckedContinuation<JSONValue, Error>)] = [:]
    private var subscriptions: [String: Delivery] = [:]
    /// Notifications that arrived before their subscription's identifier was known.
    private var early: [(subscription: String, result: JSONValue)] = []
    private var closed: Error?
    /// Why the socket ended, once it did; and those waiting for it (`ended`).
    private var endedWith: Error?
    private var endWaiters: [CheckedContinuation<Error, Never>] = []
    private enum Opening { case connecting, open, failed(Error) }
    private var opening = Opening.connecting
    private var openWaiter: CheckedContinuation<Void, Error>?
    private var reader: Task<Void, Never>?

    private init(socket: TopicSocket, url: String) {
        self.socket = socket
        self.url = url
        reader = Task { [weak self] in
            guard let events = self?.socket.events else { return }
            for await event in events {
                guard let self else { return }
                switch event {
                case .opened: self.didOpen()
                case let .message(text): self.receive(text)
                case .closed: self.end("closed")
                }
            }
        }
    }

    deinit { reader?.cancel() }

    /// Opens a connection to the node at `url` (`ws://` or `wss://`); throws when it does not answer within
    /// `timeoutSeconds` or cannot be reached. `socket` makes the WebSocket (the system's by default).
    public static func open(_ url: String, timeoutSeconds: Double = 15,
                            socket: (URL) -> TopicSocket = { URLSessionTopicSocket(url: $0) }) async throws -> NodeConnection {
        guard let address = URL(string: url), address.scheme == "ws" || address.scheme == "wss" else {
            throw WalletError("the node at \(url) is unreachable: not a WebSocket address (ws:// or wss://)")
        }
        let connection = NodeConnection(socket: socket(address), url: url)
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1e9))
            if !Task.isCancelled { connection.openFailed(WalletError("the node at \(url) did not answer in \(jsSeconds(timeoutSeconds)) s"), close: true) }
        }
        defer { timer.cancel() }
        try await connection.waitOpen()
        return connection
    }

    private func waitOpen() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let now: Result<Void, Error>? = lock.withLock {
                switch opening {
                case .open: return .success(())
                case let .failed(error): return .failure(error)
                case .connecting:
                    openWaiter = c
                    return nil
                }
            }
            if let now { c.resume(with: now) }
        }
    }

    private func didOpen() {
        let waiter: CheckedContinuation<Void, Error>? = lock.withLock {
            guard case .connecting = opening else { return nil }
            opening = .open
            defer { openWaiter = nil }
            return openWaiter
        }
        waiter?.resume()
    }

    private func openFailed(_ error: Error, close: Bool) {
        let waiter: CheckedContinuation<Void, Error>? = lock.withLock {
            guard case .connecting = opening else { return nil }
            opening = .failed(error)
            closed = closed ?? error
            defer { openWaiter = nil }
            return openWaiter
        }
        if close { socket.close() }
        waiter?.resume(throwing: error)
    }

    /// The socket ended: the opening fails if it had not opened, every call waiting fails, those waiting for the end are
    /// told, and the subscriptions' handlers are let go (no notification can come; a handler holds what its caller
    /// follows, and the connection through it). Notifications that came before their subscription's answer was taken
    /// stay, for that subscription to hand out: a node's first status, then the end, can come before the subscribing
    /// call goes on.
    private func end(_ why: String) {
        openFailed(WalletError("the node at \(url) is unreachable"), close: false)
        let (failing, told): ([CheckedContinuation<JSONValue, Error>], [CheckedContinuation<Error, Never>]) = lock.withLock {
            let error = closed ?? WalletError("the connection to the node at \(url) \(why)")
            closed = error
            endedWith = error
            subscriptions.removeAll()
            defer {
                waiting.removeAll()
                endWaiters.removeAll()
            }
            return (waiting.values.map(\.continuation), endWaiters)
        }
        let error = lock.withLock { closed! }
        for c in failing { c.resume(throwing: error) }
        for c in told { c.resume(returning: error) }
    }

    /// Waits until the socket ends (`close` included), and gives why.
    public func ended() async -> Error {
        await withCheckedContinuation { (c: CheckedContinuation<Error, Never>) in
            let now: Error? = lock.withLock {
                if let endedWith { return endedWith }
                endWaiters.append(c)
                return nil
            }
            if let now { c.resume(returning: now) }
        }
    }

    private func receive(_ text: String) {
        guard let m = try? JSON.value(text) else { return }
        if let id = m["id"]?.int {
            let entry = lock.withLock { waiting.removeValue(forKey: id) }
            guard let entry else { return }
            if let error = m["error"], !error.isNull {
                entry.continuation.resume(throwing: NodeRefusal(method: entry.method, code: error["code"]?.int, message: error["message"]?.string,
                                                                data: error["data"]))
            } else {
                entry.continuation.resume(returning: m["result"] ?? .null)
            }
            return
        }
        guard let params = m["params"], let subscription = params["subscription"].flatMap(subscriptionKey) else { return }
        let result = params["result"] ?? .null
        let idle: Delivery? = lock.withLock {
            guard let delivery = subscriptions[subscription] else {
                early.append((subscription, result))
                return nil
            }
            delivery.pending.append(result)
            if delivery.draining { return nil }
            delivery.draining = true
            return delivery
        }
        if let idle { drain(idle) }
    }

    /// Hands `delivery`'s notifications to its handler in order, outside the lock (a handler may close the connection),
    /// until none waits.
    private func drain(_ delivery: Delivery) {
        while let result = lock.withLock({ () -> JSONValue? in
            if delivery.pending.isEmpty {
                delivery.draining = false
                return nil
            }
            return delivery.pending.removeFirst()
        }) {
            delivery.handler(result)
        }
    }

    /// Calls `method` with `params` and gives its result; throws the node's refusal, or when the connection ends.
    public func call(_ method: String, _ params: [JSONValue] = []) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<JSONValue, Error>) in
            let id: Int? = lock.withLock {
                if closed != nil { return nil }
                defer { next += 1 }
                waiting[next] = (method, c)
                return next
            }
            guard let id else {
                c.resume(throwing: lock.withLock { closed! })
                return
            }
            let request = JSONValue.object([("jsonrpc", .string("2.0")), ("id", .number(JSONNumber(id))), ("method", .string(method)), ("params", .array(params))])
            socket.send(request.compactText)
        }
    }

    /// Calls a subscribing method and hands each of its notifications to `onResult`, one at a time and in the order they
    /// came, those that came early first, though the connection ended after them.
    public func subscribe(_ method: String, _ params: [JSONValue], onResult: @escaping (JSONValue) -> Void) async throws {
        let answer = try await call(method, params)
        guard let subscription = subscriptionKey(answer) else { throw WalletError("\(method): the node gave no subscription") }
        let delivery = Delivery(onResult)
        let kept: Bool = lock.withLock {
            delivery.pending = early.filter { $0.subscription == subscription }.map(\.result)
            early.removeAll { $0.subscription == subscription }
            delivery.draining = !delivery.pending.isEmpty
            // Kept only while the socket runs: after its end no notification comes.
            if endedWith == nil { subscriptions[subscription] = delivery }
            return delivery.draining
        }
        if kept { drain(delivery) }
    }

    /// Closes the connection; calls still waiting fail.
    public func close() {
        lock.withLock { closed = closed ?? WalletError("the connection to the node was closed") }
        socket.close()
    }
}

/// A subscription's identifier as text, whether the node gave a string or a number (as JavaScript's `String(x)`).
private func subscriptionKey(_ value: JSONValue) -> String? {
    switch value {
    case let .string(s): return s
    case let .number(n): return n.text
    default: return nil
    }
}

/// Seconds as JavaScript writes `ms / 1000` in a template: `15`, `0.2`.
private func jsSeconds(_ seconds: Double) -> String {
    seconds == seconds.rounded() ? String(Int(seconds)) : String(seconds)
}

/// A block by its hash and height.
public struct BlockRef: Equatable, Sendable {
    public let hash: String
    public let height: Int
}

private func blockRef(_ node: NodeConnection, _ hash: String) async throws -> BlockRef {
    let header = try await node.call("chain_getHeader", [.string(hash)])
    guard let number = header["number"]?.string, let height = Int(number.hasPrefix("0x") ? String(number.dropFirst(2)) : number, radix: 16) else {
        throw WalletError("the node's header of \(hash) has no height")
    }
    return BlockRef(hash: hash, height: height)
}

/// The chain's genesis block hash, hex without `0x`.
public func genesisHash(_ node: NodeConnection) async throws -> String {
    let hash = try await node.call("chain_getBlockHash", [.number(JSONNumber(0))])
    guard let text = hash.string else { throw WalletError("the node gave no genesis hash") }
    return text.hasPrefix("0x") ? String(text.dropFirst(2)) : text
}

/// The node's Zswap root after the block at `height`, 32 bytes little-endian; nil when it has no block there yet.
public func zswapRootAt(_ node: NodeConnection, height: Int) async throws -> [UInt8]? {
    let hash = try await node.call("chain_getBlockHash", [.number(JSONNumber(height))])
    guard let text = hash.string, !(text.hasPrefix("0x") && text.dropFirst(2).allSatisfy { $0 == "0" }) else { return nil }
    let raw = try await node.call("midnight_zswapStateRoot", [.string(text)])
    guard let numbers = raw.array, numbers.allSatisfy({ ($0.int ?? -1) >= 0 && ($0.int ?? 256) < 256 }) else {
        throw WalletError("the node's Zswap root is not a list of bytes")
    }
    let value = try decodeCompact(numbers.map { UInt8($0.int!) })
    if value.count > 32 && value[32...].contains(where: { $0 != 0 }) { throw WalletError("the node's Zswap root is wider than 32 bytes") }
    return Array((value + [UInt8](repeating: 0, count: 32)).prefix(32))
}

/// One SCALE compact integer that is the whole of `bytes`, as its little-endian bytes (as the web wallet's
/// `decodeCompact`, which gives a bigint).
public func decodeCompact(_ bytes: [UInt8]) throws -> [UInt8] {
    guard let first = bytes.first else { throw WalletError("an empty SCALE integer") }
    let mode = first & 3
    let length = mode == 0 ? 1 : mode == 1 ? 2 : mode == 2 ? 4 : 1 + Int(first >> 2) + 4
    if bytes.count != length { throw WalletError("a SCALE integer of \(length) bytes in \(bytes.count)") }
    if mode == 3 { return Array(bytes.dropFirst()) }
    var value: UInt32 = 0
    for (i, b) in bytes.enumerated() { value |= UInt32(b) << (8 * UInt32(i)) }
    value >>= 2
    return [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8(value >> 24)]
}

/// A non-negative integer of little-endian bytes in SCALE compact form, as the web wallet's `scaleCompact`.
public func scaleCompact(littleEndian bytes: [UInt8]) -> [UInt8] {
    var le = bytes
    while let last = le.last, last == 0 { le.removeLast() }
    var small: UInt64 = 0
    if le.count <= 4 { for (i, b) in le.enumerated() { small |= UInt64(b) << (8 * UInt64(i)) } }
    if le.count <= 4 && small < 1 << 30 {
        if small < 1 << 6 { return [UInt8(small << 2)] }
        if small < 1 << 14 { let v = UInt16(small << 2 | 1); return [UInt8(v & 0xff), UInt8(v >> 8)] }
        let v = UInt32(small << 2 | 2)
        return [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8(v >> 24)]
    }
    while le.count < 4 { le.append(0) }
    return [UInt8((le.count - 4) << 2 | 3)] + le
}

/// `value` in SCALE compact form.
public func scaleCompact(_ value: Int) -> [UInt8] {
    scaleCompact(littleEndian: Bytes.littleEndian(UInt64(value)))
}

/// The unsigned extrinsic, version 4, of the call `pallet`.`call` with one byte-vector argument, `transaction`:
/// `compact(length) ‖ 4 ‖ pallet ‖ call ‖ compact(transaction's length) ‖ transaction`.
public func unsignedExtrinsic(_ transaction: [UInt8], pallet: UInt8, call: UInt8) -> [UInt8] {
    let body = [4, pallet, call] + scaleCompact(transaction.count) + transaction
    return scaleCompact(body.count) + body
}

/// The unsigned extrinsic that carries `transaction`, with the indexes the node's metadata gives the call.
public func extrinsicFor(_ node: NodeConnection, transaction: [UInt8]) async throws -> [UInt8] {
    let answer = try await node.call("state_getMetadata")
    guard let hex = answer.string else { throw WalletError("the node gave no metadata") }
    let metadata = try decodeMetadata(try Bytes.fromHex(hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex))
    let indexes = try midnightTransactionCall(metadata)
    return unsignedExtrinsic(transaction, pallet: indexes.pallet, call: indexes.call)
}

/// The ledger's refusals a pool validation names, by their number in `sp_runtime`'s `InvalidTransaction`.
let invalidTransactionNames = ["Call", "Payment", "Future", "Stale", "BadProof", "AncientBirthBlock", "ExhaustsResources", "Custom", "BadMandatory",
                               "MandatoryValidation", "BadSigner"]
let unknownTransactionNames = ["CannotLookup", "NoUnsignedValidator", "Custom"]

/// The verdict of `TaggedTransactionQueue_validate_transaction`'s answer: nil when the node would take it, or the
/// refusal in the runtime's words, as the web wallet writes it (`invalid: Payment`, `unknown: Custom 7`).
public func verdictOf(answer: [UInt8]) -> String? {
    func byte(_ i: Int) -> UInt8? { i < answer.count ? answer[i] : nil }
    if byte(0) == 0 { return nil }
    let invalid = byte(1) == 0
    let names = invalid ? invalidTransactionNames : unknownTransactionNames
    let name = byte(2).flatMap { Int($0) < names.count ? names[Int($0)] : nil } ?? "error \(byte(2).map { String($0) } ?? "undefined")"
    return "\(invalid ? "invalid" : "unknown"): \(name)\(name == "Custom" ? " \(byte(3).map { String($0) } ?? "undefined")" : "")"
}

/// Asks the node whether its pool would take `transaction` now, at its best block; nothing is submitted. Returns nil
/// when it would, or the refusal in the runtime's words.
public func nodeVerdict(_ node: NodeConnection, transaction: [UInt8]) async throws -> String? {
    let extrinsic = try await extrinsicFor(node, transaction: transaction)
    guard let at = try await node.call("chain_getBlockHash").string else { throw WalletError("the node gave no best block") }
    // The source (2: external, as a submission from outside), the extrinsic, the block validated at.
    let input = [2] + extrinsic + (try Bytes.fromHex(at.hasPrefix("0x") ? String(at.dropFirst(2)) : at, length: 32))
    let answer = try await node.call("state_call", [.string("TaggedTransactionQueue_validate_transaction"), .string("0x" + Bytes.hex(input)), .string(at)])
    guard let hex = answer.string else { throw WalletError("the node's validation gave no answer") }
    return verdictOf(answer: try Bytes.fromHex(hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex))
}

/// A submission followed: the block that took it and the finalized block, and when, in milliseconds from the
/// submission.
public struct Submission: Equatable, Sendable {
    public let inBlock: BlockRef?
    public let finalized: BlockRef?
    public let toInBlockMs: Double?
    public let toFinalizedMs: Double?
}

/// The state of one submission while its notifications arrive.
private final class Following: @unchecked Sendable {
    let lock = NSLock()
    var done = false
    /// The block that holds the transaction, once its header was read; nil before, and after a retraction.
    var inBlock: BlockRef?
    /// The block the last "in block" or "finalized" status named, its header read or not; nil after a retraction. A
    /// header's answer, or a failed lookup, counts only for it.
    var current: String?
    var toInBlockMs: Double?
    /// From the node's first status (nil before it): the time a block has to come.
    var deadline: Task<Void, Never>?
    /// That time is up while a block holds the transaction: a retraction then ends the submission at once.
    var late = false
    /// From the header of the block that holds it: the time finality has to come.
    var timer: Task<Void, Never>?
    var continuation: CheckedContinuation<Submission, Error>?
}

/// Submits `transaction` and follows it to finality. Throws the node's refusal (an invalid transaction is refused at
/// once and nothing is spent), when the node drops it from its pool, or when the connection ends before the node's first
/// status. A transaction in a block whose finality does not come within `finalitySeconds` is returned with `finalized` nil.
/// Throws `SubmissionUnknown` when no block holds it `finalitySeconds` after the node's first status (that time starts
/// with the status that ends `withNode`'s wait), or when the node fails the lookup of the block that holds it.
public func submitTransaction(_ node: NodeConnection, transaction: [UInt8], now: @escaping () -> Double = monotonicMilliseconds,
                              onStatus: ((String) -> Void)? = nil, finalitySeconds: Double = 180) async throws -> Submission {
    let extrinsic = try await extrinsicFor(node, transaction: transaction)
    let started = now()
    let f = Following()
    // `when`, read under the lock with the end: the submission ends only if it holds (a header's answer, a failed
    // lookup or a timer counts only while its block is still the one that holds the transaction).
    func finish(_ finalized: BlockRef?, when holds: () -> Bool = { true }) {
        let (c, submission): (CheckedContinuation<Submission, Error>?, Submission?) = f.lock.withLock {
            if f.done || !holds() { return (nil, nil) }
            f.done = true
            f.timer?.cancel()
            f.deadline?.cancel()
            defer { f.continuation = nil }
            return (f.continuation, Submission(inBlock: f.inBlock, finalized: finalized, toInBlockMs: f.toInBlockMs,
                                               toFinalizedMs: finalized == nil ? nil : now() - started))
        }
        if let c, let submission { c.resume(returning: submission) }
    }
    func fail(_ error: Error, when holds: () -> Bool = { true }) {
        let c: CheckedContinuation<Submission, Error>? = f.lock.withLock {
            if f.done || !holds() { return nil }
            f.done = true
            f.timer?.cancel()
            f.deadline?.cancel()
            defer { f.continuation = nil }
            return f.continuation
        }
        c?.resume(throwing: error)
    }
    let noBlock = SubmissionUnknown("the node took the transaction and no block held it within \(jsSeconds(finalitySeconds)) s")
    /// The time a block had to come is up: the submission ends unless a block holds the transaction now.
    func deadlinePassed() {
        let end: Bool = f.lock.withLock {
            if f.done { return false }
            if f.inBlock != nil {
                f.late = true
                return false
            }
            return true
        }
        if end { fail(noBlock) }
    }
    /// A lookup of the block `hash` failed: the outcome is not known, and the node's words are kept.
    func lookupFailed(_ hash: String, _ error: Error) -> SubmissionUnknown {
        let words: String
        switch error {
        case let e as NodeRefusal: words = e.description
        case let e as WalletError: words = e.message
        default: words = "\(error)"
        }
        return SubmissionUnknown("the node did not give the block \(hash) that holds the transaction: \(words)")
    }
    func status(_ result: JSONValue) {
        let ended: Bool = f.lock.withLock {
            if f.done { return true }
            // The node's first status: from now a block has `finalitySeconds` to come.
            if f.deadline == nil {
                f.deadline = Task {
                    try? await Task.sleep(nanoseconds: UInt64(finalitySeconds * 1e9))
                    if !Task.isCancelled { deadlinePassed() }
                }
            }
            return false
        }
        if ended { return }
        let name: String
        let value: JSONValue?
        switch result {
        case let .string(s): (name, value) = (s, nil)
        case let .object(members): (name, value) = members.first.map { ($0.0, $0.1) } ?? ("unknown", nil)
        default: (name, value) = ("unknown", nil)
        }
        // A retraction is told once its block is let go (below).
        if name != "retracted" { onStatus?(name) }
        if name == "inBlock", let hash = value?.string {
            f.lock.withLock {
                f.toInBlockMs = now() - started
                f.current = hash
            }
            Task {
                do {
                    let ref = try await blockRef(node, hash)
                    // Counted only while this block holds the transaction: not after a retraction or a later block.
                    let counts: Bool = f.lock.withLock {
                        guard !f.done, f.current == hash else { return false }
                        f.inBlock = ref
                        if f.timer == nil {
                            f.timer = Task {
                                try? await Task.sleep(nanoseconds: UInt64(finalitySeconds * 1e9))
                                // Not after a retraction that came as it woke: no block holds the transaction then.
                                if !Task.isCancelled { finish(nil, when: { f.inBlock != nil }) }
                            }
                        }
                        return true
                    }
                    if counts { onStatus?("in block \(ref.height)") }
                } catch {
                    fail(lookupFailed(hash, error), when: { f.current == hash })
                }
            }
        } else if name == "finalized", let hash = value?.string {
            f.lock.withLock { f.current = hash }
            Task {
                do {
                    let ref = try await blockRef(node, hash)
                    f.lock.withLock { if f.inBlock == nil { f.inBlock = ref } }
                    finish(ref)
                } catch {
                    fail(lookupFailed(hash, error))
                }
            }
        } else if name == "retracted" {
            // No block holds it: the time finality had stops, and starts again at the next block. The block is let go
            // under the lock before anyone is told: a finality timer that wakes meanwhile finds no block holding the
            // transaction (`finish` checks that under the same lock), whatever the status's handler does.
            let late: Bool = f.lock.withLock {
                f.inBlock = nil
                f.current = nil
                f.timer?.cancel()
                f.timer = nil
                return f.late
            }
            onStatus?(name)
            if late { fail(noBlock) }
        } else if ["invalid", "dropped", "usurped", "finalityTimeout"].contains(name) {
            fail(WalletError("the node reports the transaction as \(name)"))
        }
    }
    return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Submission, Error>) in
        f.lock.withLock { f.continuation = c }
        Task {
            do {
                try await node.subscribe("author_submitAndWatchExtrinsic", [.string("0x" + Bytes.hex(extrinsic))]) { status($0) }
            } catch {
                fail(error)
                return
            }
            // The connection ending before the node's first status (`withNode` ends it when the node gives none in time):
            // no status can come any more, and the submission ends at once. Every status that came before the end was
            // handled by then. After the first status, the deadline and the wait for finality run on.
            let why = await node.ended()
            fail(WalletError("\((why as? WalletError)?.message ?? "\(why)") before the node's first status"), when: { f.deadline == nil })
        }
    }
}
