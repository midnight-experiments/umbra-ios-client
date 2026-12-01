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

/// One JSON-RPC connection to a node over a WebSocket. Calls are answered in any order; a subscription's notifications
/// that arrive before its identifier is known are kept for it.
public final class NodeConnection: @unchecked Sendable {
    private let socket: TopicSocket
    private let url: String
    private let lock = NSLock()
    private var next = 1
    private var waiting: [Int: (method: String, continuation: CheckedContinuation<JSONValue, Error>)] = [:]
    private var subscriptions: [String: (JSONValue) -> Void] = [:]
    /// Notifications that arrived before their subscription's identifier was known.
    private var early: [(subscription: String, result: JSONValue)] = []
    private var closed: Error?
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

    /// The socket ended: the opening fails if it had not opened, and every call waiting fails.
    private func end(_ why: String) {
        openFailed(WalletError("the node at \(url) is unreachable"), close: false)
        let failing: [CheckedContinuation<JSONValue, Error>] = lock.withLock {
            let error = closed ?? WalletError("the connection to the node at \(url) \(why)")
            closed = error
            defer { waiting.removeAll() }
            return waiting.values.map(\.continuation)
        }
        let error = lock.withLock { closed! }
        for c in failing { c.resume(throwing: error) }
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
        let handler: ((JSONValue) -> Void)? = lock.withLock {
            if let handler = subscriptions[subscription] { return handler }
            early.append((subscription, result))
            return nil
        }
        handler?(result)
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

    /// Calls a subscribing method and hands each of its notifications to `onResult`, those that came early first.
    public func subscribe(_ method: String, _ params: [JSONValue], onResult: @escaping (JSONValue) -> Void) async throws {
        let answer = try await call(method, params)
        guard let subscription = subscriptionKey(answer) else { throw WalletError("\(method): the node gave no subscription") }
        let kept: [JSONValue] = lock.withLock {
            subscriptions[subscription] = onResult
            let mine = early.filter { $0.subscription == subscription }.map(\.result)
            early.removeAll { $0.subscription == subscription }
            return mine
        }
        for result in kept { onResult(result) }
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
    var inBlock: BlockRef?
    var toInBlockMs: Double?
    var timer: Task<Void, Never>?
    var continuation: CheckedContinuation<Submission, Error>?
}

/// Submits `transaction` and follows it to finality. Throws the node's refusal (an invalid transaction is refused at
/// once and nothing is spent), or when the node drops it from its pool. A transaction in a block whose finality does
/// not come within `finalitySeconds` is returned with `finalized` nil.
public func submitTransaction(_ node: NodeConnection, transaction: [UInt8], now: @escaping () -> Double = monotonicMilliseconds,
                              onStatus: ((String) -> Void)? = nil, finalitySeconds: Double = 180) async throws -> Submission {
    let extrinsic = try await extrinsicFor(node, transaction: transaction)
    let started = now()
    let f = Following()
    func finish(_ finalized: BlockRef?) {
        let (c, submission): (CheckedContinuation<Submission, Error>?, Submission?) = f.lock.withLock {
            if f.done { return (nil, nil) }
            f.done = true
            f.timer?.cancel()
            defer { f.continuation = nil }
            return (f.continuation, Submission(inBlock: f.inBlock, finalized: finalized, toInBlockMs: f.toInBlockMs,
                                               toFinalizedMs: finalized == nil ? nil : now() - started))
        }
        if let c, let submission { c.resume(returning: submission) }
    }
    func fail(_ error: Error) {
        let c: CheckedContinuation<Submission, Error>? = f.lock.withLock {
            if f.done { return nil }
            f.done = true
            f.timer?.cancel()
            defer { f.continuation = nil }
            return f.continuation
        }
        c?.resume(throwing: error)
    }
    func status(_ result: JSONValue) {
        if f.lock.withLock({ f.done }) { return }
        let name: String
        let value: JSONValue?
        switch result {
        case let .string(s): (name, value) = (s, nil)
        case let .object(members): (name, value) = members.first.map { ($0.0, $0.1) } ?? ("unknown", nil)
        default: (name, value) = ("unknown", nil)
        }
        onStatus?(name)
        if name == "inBlock", let hash = value?.string {
            f.lock.withLock { f.toInBlockMs = now() - started }
            Task {
                do {
                    let ref = try await blockRef(node, hash)
                    f.lock.withLock { f.inBlock = ref }
                    onStatus?("in block \(ref.height)")
                    f.lock.withLock {
                        if f.timer == nil {
                            f.timer = Task {
                                try? await Task.sleep(nanoseconds: UInt64(finalitySeconds * 1e9))
                                if !Task.isCancelled { finish(nil) }
                            }
                        }
                    }
                } catch {
                    fail(error)
                }
            }
        } else if name == "finalized", let hash = value?.string {
            Task {
                do {
                    let ref = try await blockRef(node, hash)
                    f.lock.withLock { if f.inBlock == nil { f.inBlock = ref } }
                    finish(ref)
                } catch {
                    fail(error)
                }
            }
        } else if name == "retracted" {
            f.lock.withLock { f.inBlock = nil }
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
            }
        }
    }
}
