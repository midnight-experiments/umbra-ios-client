// The DApp Connector API 4.1.0 as the app gives it to a dApp's page (spec 00099, Part 4), the parts with no web view in
// them: the web wallet's connector (`src/connector/`, `umbra-web-client`) ported where the app's bridge differs from its
// `postMessage` one.
//
// - **Errors** (`ConnectorError`): a code of the API and a reason, as the page receives them.
// - **Values** (`PageValue`): what crosses the bridge. A script message carries strings, numbers, booleans, null,
//   arrays and objects; the injected script writes a byte array as `{"$bytes": base64}`, a big integer as
//   `{"$bigint": decimal}` and `undefined` as `{"$undefined": true}`, and reads the app's replies the same way.
// - **Calls** (`ConnectorCall`): a method of the API with its arguments, the refusals of the web wallet's bridge for one
//   that is malformed or names no method of the API.
// - **The gate** (`ConnectorGate`): every request belongs to one document of the page's main frame, its origin, the
//   wallet session and the network. The injected script says hello at document start and receives the document's
//   token; a call from a frame, from another origin, with an earlier document's token (a later hello, or a navigation
//   of the main frame, ended it) or after the session ended is refused.
// - **Approvals** (`ApprovalQueue`): one shown at a time, the others waiting in order; each is the user's choice alone.
//   Clearing the queue refuses every approval shown or waiting.
// - **Turns** (`TurnLock`, `DocumentLife`): the calls that build a transaction, and the asks for a page's key material,
//   one at a time; a holder still running from an ended document cannot free a later document's turn, and work queued
//   on the wallet reads whether its document ended.
// - **The dApps' addresses** (`dappAddressProblem`): `https`, or plain `http` for an address of this device or the local
//   network.
//
// Nothing here is secret: the page's values are the page's own, and nothing of the wallet's keys crosses.

import Foundation

/// A code of the DApp Connector API's errors.
public enum ConnectorErrorCode: String, CaseIterable, Sendable {
    case internalError = "InternalError"
    case rejected = "Rejected"
    case invalidRequest = "InvalidRequest"
    case permissionRejected = "PermissionRejected"
    case disconnected = "Disconnected"
    case insufficientFunds = "InsufficientFunds"
}

/// A refusal or a failure as the page receives it: the API's error with its code and reason.
public struct ConnectorError: Error, Equatable, CustomStringConvertible, Sendable {
    public let code: ConnectorErrorCode
    public let reason: String

    public init(_ code: ConnectorErrorCode, _ reason: String) {
        self.code = code
        self.reason = reason
    }

    public var description: String { "\(code.rawValue): \(reason)" }
}

/// The wallet as the page lists it, and the API's method names.
public enum ConnectorAPI {
    /// The version of `@midnightntwrk/dapp-connector-api` the wallet implements.
    public static let version = "4.1.0"
    /// The wallet's own key in `window.midnight`: the example dApp's bundled web-wallet shim writes another key and
    /// leaves this one in place.
    public static let key = "5b1f0c1e-4c2a-4f6e-9a3d-7e2b8c9d0a14"
    public static let rdns = "io.github.midnight-experiments.umbra-ios-client"
    public static let name = "UmbraDB PIR Wallet"

    /// The methods of a connected API.
    public static let connectedMethods = [
        "getShieldedBalances", "getUnshieldedBalances", "getDustBalance", "getShieldedAddresses", "getUnshieldedAddress", "getDustAddress",
        "getTxHistory", "balanceUnsealedTransaction", "balanceSealedTransaction", "makeTransfer", "makeIntent", "signData",
        "submitTransaction", "getProvingProvider", "getConfiguration", "getConnectionStatus", "hintUsage",
    ]
    /// A proving provider's methods, called with its handle first.
    public static let provingMethods = ["check", "prove"]
    /// Every method a call can name.
    public static let methods = ["connect"] + connectedMethods + provingMethods
    /// What the wallet may ask a dApp's key material provider for.
    public static let keyMaterialCalls = ["getZKIR", "getProverKey", "getVerifierKey"]
    /// The methods the web wallet refuses as not implemented, refused here the same way.
    public static let notImplemented: Set<String> = ["getUnshieldedBalances", "getTxHistory", "signData", "balanceSealedTransaction", "makeIntent"]

    /// The wallet's reason for something it does not implement.
    public static func notImplementedReason(_ what: String) -> String { "\(what) is not implemented by this wallet yet" }

    /// A handle the page names its key material provider with: a short text, as the web wallet's bridge takes it.
    public static func isHandle(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.unicodeScalars.allSatisfy { s in
            s.isASCII && (CharacterSet.alphanumerics.contains(s) || "_.:-".unicodeScalars.contains(s))
        }
    }
}

// MARK: - values

/// A value crossing the bridge.
public indirect enum PageValue: Equatable, Sendable {
    case undefined
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case bytes(Data)
    /// A big integer, decimal, `-` before a negative one.
    case bigint(String)
    case array([PageValue])
    case object([String: PageValue])

    /// The value of a script message's body; nil for a shape the bridge does not carry.
    public static func of(_ any: Any?) -> PageValue? {
        guard let any else { return .undefined }
        switch any {
        case is NSNull: return .null
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        case let s as String: return .string(s)
        case let a as [Any]:
            var out: [PageValue] = []
            for item in a {
                guard let v = of(item) else { return nil }
                out.append(v)
            }
            return .array(out)
        case let d as [String: Any]:
            if d.count == 1, let text = d["$bytes"] as? String {
                guard let data = Data(base64Encoded: text) else { return nil }
                return .bytes(data)
            }
            if d.count == 1, let text = d["$bigint"] as? String {
                guard isInteger(text) else { return nil }
                return .bigint(text)
            }
            if d.count == 1, d["$undefined"] != nil { return .undefined }
            var out: [String: PageValue] = [:]
            for (key, item) in d {
                guard let v = of(item) else { return nil }
                out[key] = v
            }
            return .object(out)
        default: return nil
        }
    }

    /// The value as a script message's reply carries it.
    public var reply: Any {
        switch self {
        case .undefined: return ["$undefined": true]
        case .null: return NSNull()
        case let .bool(b): return b
        case let .number(n): return n
        case let .string(s): return s
        case let .bytes(d): return ["$bytes": d.base64EncodedString()]
        case let .bigint(t): return ["$bigint": t]
        case let .array(a): return a.map(\.reply)
        case let .object(o): return o.mapValues(\.reply)
        }
    }

    public var string: String? {
        if case let .string(s) = self { return s }
        return nil
    }

    public var bytes: Data? {
        if case let .bytes(d) = self { return d }
        return nil
    }

    public subscript(key: String) -> PageValue? {
        if case let .object(o) = self { return o[key] }
        return nil
    }

    /// What a refusal names a value as, as the web wallet's `String(value)` does for the common cases.
    public var text: String {
        switch self {
        case .undefined: return "undefined"
        case .null: return "null"
        case let .bool(b): return String(b)
        case let .number(n): return n.rounded() == n && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case let .string(s): return s
        case .bytes: return "a byte array"
        case let .bigint(t): return t
        case .array: return "an array"
        case .object: return "[object Object]"
        }
    }

    private static func isInteger(_ text: String) -> Bool {
        let digits = text.hasPrefix("-") ? text.dropFirst() : Substring(text)
        return !digits.isEmpty && digits.count <= 100 && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// The reply a call's promise settles with: `{"ok": true, "value": …}` or `{"ok": false, "error": {code, reason}}`.
public func connectorReply(_ result: Result<PageValue, ConnectorError>) -> [String: Any] {
    switch result {
    case let .success(value): return ["ok": true, "value": value.reply]
    case let .failure(error): return ["ok": false, "error": ["code": error.code.rawValue, "reason": error.reason]]
    }
}

// MARK: - calls

/// A call of the page: the document's token, a method of the API and its arguments.
public struct ConnectorCall: Sendable {
    public let token: String
    public let method: String
    public let args: [PageValue]

    /// Reads a script message's body, refusing in the web wallet's bridge's words a call with no method name or no array
    /// of arguments, and one naming no method of the API.
    public static func read(_ body: Any) throws -> ConnectorCall {
        guard let value = PageValue.of(body), case let .object(o) = value, let token = o["token"]?.string, let method = o["method"]?.string,
              case let .array(args)? = o["args"] else {
            throw ConnectorError(.invalidRequest, "a malformed call: it needs a method name and an array of arguments")
        }
        guard ConnectorAPI.methods.contains(method) else {
            throw ConnectorError(.invalidRequest, "\(method) is not a method of the DApp Connector API")
        }
        return ConnectorCall(token: token, method: method, args: args)
    }

    /// The argument at `i`, `undefined` past the end, as a function's missing argument is.
    public func arg(_ i: Int) -> PageValue { i < args.count ? args[i] : .undefined }
}

// MARK: - the gate

/// The document a page's calls belong to: its token, its origin, and the connection it made, if any.
public struct ConnectorDocument: Equatable, Sendable {
    public let token: String
    public let origin: String
}

/// Which document of the page's main frame the wallet answers (see the file's description). A document's script says
/// hello at its start, and the latest hello's document is the one answered: a hello ends the document before it. A
/// navigation of the main frame that commits ends the document it left, unless the new document said hello first (the
/// two reach the app in either order); one that fails leaves it. Main actor: the web view's delegate calls reach it
/// there.
@MainActor
public final class ConnectorGate {
    public private(set) var document: ConnectorDocument?
    /// Why calls are refused once the session ended.
    public private(set) var ended: String?
    /// The token of the document each navigation under way started from, by navigation (several can overlap: a new one
    /// can start before the one it replaces is reported failed).
    private var leaving: [AnyHashable: String] = [:]
    private let makeToken: () -> String

    public init(makeToken: @escaping () -> String = { UUID().uuidString }) {
        self.makeToken = makeToken
    }

    /// A navigation of the main frame starts.
    public func navigationStarted(_ navigation: AnyHashable) {
        if let token = document?.token { leaving[navigation] = token }
    }

    /// A navigation committed (a new document replaced the one it left) or failed. Returns whether the document answered
    /// until now ended.
    @discardableResult
    public func navigationEnded(_ navigation: AnyHashable, committed: Bool) -> Bool {
        let from = leaving.removeValue(forKey: navigation)
        guard committed, let d = document, d.token == from else { return false }
        document = nil
        return true
    }

    /// Ends every document for good: the modal closed, the wallet logged out, or its network changed.
    public func end(_ reason: String) {
        ended = reason
        document = nil
        leaving = [:]
    }

    /// A document's hello, from the main frame of an `http` or `https` origin: its token. Says whether it ended the
    /// document answered before.
    public func hello(origin: String, isMainFrame: Bool) throws -> (token: String, replaced: Bool) {
        if let ended { throw ConnectorError(.disconnected, ended) }
        guard isMainFrame else { throw ConnectorError(.invalidRequest, "the wallet answers the page's main frame only") }
        guard origin.hasPrefix("https://") || origin.hasPrefix("http://") else {
            throw ConnectorError(.invalidRequest, "the wallet answers http and https pages only, not \(origin)")
        }
        let replaced = document != nil
        let d = ConnectorDocument(token: makeToken(), origin: origin)
        document = d
        return (d.token, replaced)
    }

    /// The document a call belongs to; refused from a frame, from another origin, with another document's token, or once
    /// the session ended.
    public func admit(token: String, origin: String, isMainFrame: Bool) throws -> ConnectorDocument {
        if let ended { throw ConnectorError(.disconnected, ended) }
        guard isMainFrame else { throw ConnectorError(.invalidRequest, "the wallet answers the page's main frame only") }
        guard let d = document, d.token == token else {
            throw ConnectorError(.disconnected, "the page loaded again or moved since this call's connection was made: connect again")
        }
        guard d.origin == origin else {
            throw ConnectorError(.invalidRequest, "the call comes from \(origin), not from \(d.origin), the page the wallet answers")
        }
        return d
    }
}

/// The origin of a page as `window.origin` writes it: `scheme://host`, with the port when it is not the scheme's.
public func pageOrigin(scheme: String, host: String, port: Int) -> String {
    let defaultPort = scheme == "https" ? 443 : scheme == "http" ? 80 : 0
    let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    return port == 0 || port == defaultPort ? "\(scheme)://\(shownHost)" : "\(scheme)://\(shownHost):\(port)"
}

// MARK: - approvals

/// What a call asks the user to approve: the page's origin, and what the call does in a few lines.
public struct ApprovalRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let origin: String
    public let title: String
    public let lines: [String]

    public init(origin: String, title: String, lines: [String]) {
        id = UUID()
        self.origin = origin
        self.title = title
        self.lines = lines
    }
}

/// The approvals of a page's calls: queued, the first shown, each resolved by the user's choice alone.
@MainActor
public final class ApprovalQueue: ObservableObject {
    /// The approval on the screen.
    @Published public private(set) var head: ApprovalRequest?
    /// Approvals waiting behind it.
    @Published public private(set) var behind = 0
    private var waiting: [(request: ApprovalRequest, continuation: CheckedContinuation<Bool, Error>)] = []

    public init() {}

    /// The user's choice: true to approve. Throws the error given to `clear` when the approvals are cleared, and
    /// `ConnectorError(.disconnected)` when the asking task is cancelled.
    public func ask(_ request: ApprovalRequest) async throws -> Bool {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiting.append((request, continuation))
                show()
            }
        } onCancel: {
            Task { @MainActor in self.drop(request.id, ConnectorError(.disconnected, "the call ended before its approval")) }
        }
    }

    /// The user's choice on the approval shown; ignored when `id` is not the one shown.
    public func decide(_ id: UUID, approve: Bool) {
        guard let first = waiting.first, first.request.id == id else { return }
        waiting.removeFirst()
        first.continuation.resume(returning: approve)
        show()
    }

    /// Refuses every approval shown or waiting with `error`, and shows nothing.
    public func clear(_ error: ConnectorError) {
        let all = waiting
        waiting = []
        for w in all { w.continuation.resume(throwing: error) }
        show()
    }

    private func drop(_ id: UUID, _ error: ConnectorError) {
        guard let i = waiting.firstIndex(where: { $0.request.id == id }) else { return }
        let w = waiting.remove(at: i)
        w.continuation.resume(throwing: error)
        show()
    }

    private func show() {
        head = waiting.first?.request
        behind = max(0, waiting.count - 1)
    }
}

// MARK: - turns

/// One holder at a time, in the order asked. `take` gives a ticket that `give` takes back. `reset` (the document ended)
/// refuses those waiting and frees the turn; a ticket of before it gives nothing back, so a holder still running from
/// an ended document cannot free the turn a later document took.
@MainActor
public final class TurnLock {
    private var held = false
    private var generation = 0
    private var waiting: [CheckedContinuation<Int, Error>] = []

    public init() {}

    /// Those waiting for the turn.
    public var queued: Int { waiting.count }

    public func take() async throws -> Int {
        if !held {
            held = true
            return generation
        }
        return try await withCheckedThrowingContinuation { waiting.append($0) }
    }

    /// Hands the turn of `ticket` to the next waiting, or frees it; nothing for a ticket of before a reset.
    public func give(_ ticket: Int) {
        guard ticket == generation else { return }
        if waiting.isEmpty { held = false } else { waiting.removeFirst().resume(returning: generation) }
    }

    /// The document ended: those waiting are refused with `error`, and the turn is free.
    public func reset(_ error: ConnectorError) {
        generation += 1
        held = false
        let all = waiting
        waiting = []
        for w in all { w.resume(throwing: error) }
    }
}

/// Whether a document's calls may still act, as work queued on the wallet reads it: ended once, with its document.
public final class DocumentLife: @unchecked Sendable {
    private let lock = NSLock()
    private var over = false

    public init() {}

    public var ended: Bool { lock.withLock { over } }

    public func end() { lock.withLock { over = true } }
}

// MARK: - the dApps' addresses

/// Why `text` cannot be added to the list of dApps, or nil: an `https` address, or plain `http` for a local one (this
/// device, a private network's address, a `.local` name), with a host and nothing else around it.
public func dappAddressProblem(_ text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return "an address is needed" }
    guard let url = URLComponents(string: t), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else {
        return "not an address with a scheme and a host"
    }
    if url.user != nil || url.password != nil { return "an address with a user name or a password is not taken" }
    switch scheme {
    case "https": return nil
    case "http": return isLocalHost(host) ? nil : "plain http is for a local address only (this device or the local network): use https"
    default: return "an address starts with https:// (or http:// for a local one), not \(scheme)://"
    }
}

/// Whether `host` names this device or an address of a local network: `localhost`, a `.local` name, a loopback,
/// private or link-local IPv4 address, or a loopback, unique local or link-local IPv6 address.
public func isLocalHost(_ host: String) -> Bool {
    let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") { return true }
    let parts = h.split(separator: ".", omittingEmptySubsequences: false)
    if parts.count == 4, let b = Optional(parts.compactMap { UInt8($0) }), b.count == 4 {
        switch (b[0], b[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }
    if h.contains(":") {
        if h == "::1" { return true }
        let first = h.split(separator: ":").first.flatMap { UInt16($0, radix: 16) } ?? 0
        return (first & 0xfe00) == 0xfc00 || (first & 0xffc0) == 0xfe80
    }
    return false
}

// MARK: - Bech32m

/// `bytes` in Bech32m (BIP-350) under `prefix`, with no length limit, as the web wallet's `@scure/base` writes a key.
public func bech32mEncode(prefix: String, bytes: [UInt8]) -> String {
    let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
    var values: [UInt8] = []
    var accumulator: UInt32 = 0, bits = 0
    for b in bytes {
        accumulator = (accumulator << 8 | UInt32(b)) & 0xfff
        bits += 8
        while bits >= 5 {
            bits -= 5
            values.append(UInt8((accumulator >> UInt32(bits)) & 31))
        }
    }
    if bits > 0 { values.append(UInt8((accumulator << UInt32(5 - bits)) & 31)) }
    let p = Array(prefix.utf8)
    let expanded = p.map { $0 >> 5 } + [0] + p.map { $0 & 31 }
    func polymod(_ values: [UInt8]) -> UInt32 {
        let generator: [UInt32] = [0x3b6a_57b2, 0x2650_8e6d, 0x1ea1_19fa, 0x3d42_33dd, 0x2a14_62b3]
        var chk: UInt32 = 1
        for v in values {
            let top = chk >> 25
            chk = (chk & 0x1ff_ffff) << 5 ^ UInt32(v)
            for i in 0..<5 where (top >> UInt32(i)) & 1 == 1 { chk ^= generator[i] }
        }
        return chk
    }
    let mod = polymod(expanded + values + [0, 0, 0, 0, 0, 0]) ^ 0x2bc8_30a3
    let checksum = (0..<6).map { UInt8((mod >> UInt32(5 * (5 - $0))) & 31) }
    return prefix + "1" + String((values + checksum).map { charset[Int($0)] })
}
