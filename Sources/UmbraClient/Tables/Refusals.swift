// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The refusals of a sync module's query and masks routes: each a standard HTTP status whose JSON body says where the
// latest setup data is, `{ code, message, latest, manifest }`. Ported from UmbraDB's
// `src/private-sync/tables/refusals.ts` (the rules, the bodies and their messages, the order a height is checked in),
// with the wallet's reading of an answer that refuses (`RouteAnswerError`, from the web wallet's `src/net/http.ts`).
//
// | Order | Status | `code` | Kind | Header | When |
// |---|---|---|---|---|---|
// | 1 | 503 | `not-ready` | `unavailable` | `Retry-After` | No height published since the server started |
// | 2 | 410 | `chain-changed` | `failed-precondition` | | The request names another genesis |
// | 3 | 410 | `era-changed` | `failed-precondition` | | `mod-dust` only: the height is below the era's first |
// | 4 | 410 | `height-gone` | `out-of-range` | | The height is below the window's oldest |
// | 5 | 409 | `height-ahead` | `unavailable` | `Retry-After` | The height is above the latest |
// | 6 | 404 | `not-found` | `not-found` | | A name, table or block the module does not serve at that height |
// | 7 | 400 | `bad-call` | `invalid-argument` | | Counts or a body that are not a call at that height |
// | 8 | 503 | `server-busy` | `unavailable` | `Retry-After` | A call at any height, while the server makes as many answers as it takes at a time |
// | 9 | 503 | `height-busy` | `unavailable` | `Retry-After` | A call at an older height whose tables must be prepared again, while the server prepares as many as it does at a time |
//
// `not-found` is answered in the core's own envelope `{ "error": { "code", "message" } }`, so its refusal has no body.

import Foundation

/// The refusals' codes.
public enum RouteRefusalCode: String, Hashable, Sendable, CaseIterable {
    case notReady = "not-ready"
    case chainChanged = "chain-changed"
    case eraChanged = "era-changed"
    case heightGone = "height-gone"
    case heightAhead = "height-ahead"
    case notFound = "not-found"
    case badCall = "bad-call"
    case serverBusy = "server-busy"
    case heightBusy = "height-busy"
}

/// The core's `RouteError` kind of each refusal: what a transport other than HTTP writes.
public enum RouteRefusalKind: String, Hashable, Sendable {
    case unavailable
    case failedPrecondition = "failed-precondition"
    case outOfRange = "out-of-range"
    case invalidArgument = "invalid-argument"
    case notFound = "not-found"
}

/// One refusal's status, kind and header, as data.
public struct RouteRefusalRule: Hashable, Sendable {
    public let code: RouteRefusalCode
    public let status: Int
    public let kind: RouteRefusalKind
    /// The header it carries besides the core's: `retry-after`, or none.
    public let header: String?
    /// Whether its body is the refusals' JSON body; `not-found` is answered in the core's envelope.
    public let body: Bool
}

/// Every refusal, in the order a request is checked.
public let routeRefusals: [RouteRefusalRule] = [
    RouteRefusalRule(code: .notReady, status: 503, kind: .unavailable, header: "retry-after", body: true),
    RouteRefusalRule(code: .chainChanged, status: 410, kind: .failedPrecondition, header: nil, body: true),
    RouteRefusalRule(code: .eraChanged, status: 410, kind: .failedPrecondition, header: nil, body: true),
    RouteRefusalRule(code: .heightGone, status: 410, kind: .outOfRange, header: nil, body: true),
    RouteRefusalRule(code: .heightAhead, status: 409, kind: .unavailable, header: "retry-after", body: true),
    RouteRefusalRule(code: .notFound, status: 404, kind: .notFound, header: nil, body: false),
    RouteRefusalRule(code: .badCall, status: 400, kind: .invalidArgument, header: nil, body: true),
    RouteRefusalRule(code: .serverBusy, status: 503, kind: .unavailable, header: "retry-after", body: true),
    RouteRefusalRule(code: .heightBusy, status: 503, kind: .unavailable, header: "retry-after", body: true),
]

/// The rule of a refusal's code.
public func refusalRule(_ code: RouteRefusalCode) -> RouteRefusalRule {
    routeRefusals.first { $0.code == code }!
}

/// The JSON body of a refusal.
public struct RouteRefusalBody: Hashable, Sendable {
    public let code: RouteRefusalCode
    public let message: String
    /// The newest height served; nil before the first height is published.
    public let latest: Int?
    /// The route of the manifest to read, with the module's prefix.
    public let manifest: String

    /// The body as the server writes it: `{ code, message, latest, manifest }` in that order.
    public var json: JSONValue {
        .object([("code", .string(code.rawValue)), ("message", .string(message)), ("latest", latest.map { .number(JSONNumber($0)) } ?? .null),
                 ("manifest", .string(manifest))])
    }
}

/// A refusal: what an HTTP answer carries, and the kind another transport writes.
public struct RouteRefusal: Hashable, Sendable {
    public let status: Int
    public let code: RouteRefusalCode
    public let kind: RouteRefusalKind
    public let message: String
    /// Headers besides the core's, names in lowercase: `retry-after` for `not-ready` and `height-ahead`.
    public let headers: [String: String]
    /// The JSON body; nil for `not-found`, which the core answers in its own envelope.
    public let body: RouteRefusalBody?
}

/// A refusal thrown by `resolveHeight`.
public struct RouteRefused: Error, CustomStringConvertible, Equatable, Sendable {
    public let refusal: RouteRefusal
    public var description: String { refusal.message }
}

/// What a sync module serves at one moment: the module, its genesis, the window of heights published since the server
/// started (`oldest` to `latest`, both nil before the first), the Dust era's first height, and each height's manifest.
public struct ServedState: Sendable {
    public let module: SyncModule
    /// The chain's genesis hash: 64 lower-case hex digits.
    public let genesis: String
    /// The newest height published; nil until the first height is published since a start.
    public let latest: Int?
    /// The oldest height of the window; nil with `latest`.
    public let oldest: Int?
    /// `mod-dust`: the first height of the ledger era served.
    public let eraFirstHeight: Int?
    /// The route prefix of the module, its area: `/shielded`.
    public let prefix: String
    private let manifests: [Int: Manifest]

    public init(module: SyncModule, genesis: String, latest: Int?, oldest: Int?, eraFirstHeight: Int?, prefix: String, manifests: [Int: Manifest] = [:]) {
        self.module = module
        self.genesis = genesis
        self.latest = latest
        self.oldest = oldest
        self.eraFirstHeight = eraFirstHeight
        self.prefix = prefix
        self.manifests = manifests
    }

    /// The manifest of a height of the window; nil for one outside it.
    public func manifest(_ height: Int) -> Manifest? { manifests[height] }

    /// The route of a height's manifest with the module's prefix, or of the latest without one.
    public func manifestRoute(_ height: Int? = nil) -> String {
        height.map { "\(prefix)/\($0)/manifest" } ?? "\(prefix)/manifest"
    }
}

/// Whole seconds a client waits before asking again, sent as `Retry-After`.
public struct RetryAfter: Hashable, Sendable {
    /// After `409 height-ahead`; 2 by default.
    public var heightAhead: Int = 2
    /// After `503 not-ready`; 5 by default.
    public var notReady: Int = 5
    public init(heightAhead: Int = 2, notReady: Int = 5) {
        self.heightAhead = heightAhead
        self.notReady = notReady
    }
}

/// What a route does not serve at the height: a name with no table, a table, or a column block.
public enum NotServed: Sendable {
    case name, table, block
}

private func latestOf(_ state: ServedState) throws -> Int {
    guard let latest = state.latest else { throw Failure("\(state.module.rawValue) has no height published: only not-ready can be answered") }
    return latest
}

private func refusal(_ code: RouteRefusalCode, _ state: ServedState, _ message: String, _ headers: [String: String] = [:]) -> RouteRefusal {
    let rule = refusalRule(code)
    let body = rule.body
        ? RouteRefusalBody(code: code, message: message, latest: state.latest, manifest: state.manifestRoute(state.latest))
        : nil
    return RouteRefusal(status: rule.status, code: code, kind: rule.kind, message: message, headers: headers, body: body)
}

/// `503 not-ready`: no height is published since the server started.
public func notReady(_ state: ServedState, retry: RetryAfter = RetryAfter()) throws -> RouteRefusal {
    try checkCount(retry.notReady, "the Retry-After of not-ready")
    return refusal(.notReady, state, "no height is published yet since the server started: ask again later", ["retry-after": String(retry.notReady)])
}

/// `410 chain-changed`: the request names another genesis than the server's chain.
public func chainChanged(_ state: ServedState) throws -> RouteRefusal {
    let latest = try latestOf(state)
    return refusal(.chainChanged, state, "this server serves another chain: drop every file and sync again from the manifest of height \(latest)")
}

/// `410 era-changed`: a `mod-dust` height below the first height of the ledger era served.
public func eraChanged(_ state: ServedState) throws -> RouteRefusal {
    let latest = try latestOf(state)
    let era = state.eraFirstHeight.map(String.init) ?? "undefined"
    return refusal(.eraChanged, state,
                   "the height is before the ledger era this server serves, which starts at \(era): drop the Dust files and sync again from the manifest of height \(latest)")
}

/// `410 height-gone`: the height is below the window's oldest.
public func heightGone(_ state: ServedState) throws -> RouteRefusal {
    let latest = try latestOf(state)
    let oldest = state.oldest.map(String.init) ?? "undefined"
    return refusal(.heightGone, state, "the height has left this server's window, \(oldest) to \(latest): read the manifest of height \(latest) and ask again")
}

/// `409 height-ahead`: the height is above the latest.
public func heightAhead(_ state: ServedState, retry: RetryAfter = RetryAfter()) throws -> RouteRefusal {
    let latest = try latestOf(state)
    try checkCount(retry.heightAhead, "the Retry-After of height-ahead")
    return refusal(.heightAhead, state, "the height is not served yet; the latest is \(latest): ask again later", ["retry-after": String(retry.heightAhead)])
}

/// `400 bad-call`: a call that is not one of the name at the height (`layout`, the full call's, given: the message
/// states the height's calls, never what was sent), or one holding a request the scheme refuses.
public func badCall(_ state: ServedState, layout: CallLayout? = nil) throws -> RouteRefusal {
    let latest = try latestOf(state)
    let why: String
    if let layout {
        let tables = "\(layout.tables) table\(layout.tables == 1 ? "" : "s")"
        why = "the body is not a call of this name at this height: requests of \(layout.requestBytes) bytes, \(layout.requestsPerTable) to each of its \(tables) in the full call (\(layout.requestsPerTable * layout.tables * layout.requestBytes) bytes), or in a short call as many as its counts name, from 0 to \(layout.requestsPerTable) a table and one at least"
    } else {
        why = "a request of the call is not one the scheme answers at this height"
    }
    return refusal(.badCall, state, "\(why); the latest height is \(latest)")
}

/// `404 not-found`, in the core's envelope: a name, table or block the module does not serve at the height.
public func notFound(_ state: ServedState, _ what: NotServed) -> RouteRefusal {
    let message: String
    switch what {
    case .name: message = "this module serves no table of that name at this height"
    case .table: message = "that name has no such table at this height"
    case .block: message = "that table serves no such column block at this height"
    }
    return refusal(.notFound, state, message)
}

/// The manifest of the height asked, or a `RouteRefused` with the first refusal that holds, in the order of the table
/// above. `genesis` is the one a query or masks request names (nil for a manifest read).
public func resolveHeight(_ state: ServedState, height: Int, genesis: String? = nil, retry: RetryAfter = RetryAfter()) throws -> Manifest {
    try checkCount(height, "a height")
    guard let latest = state.latest else { throw RouteRefused(refusal: try notReady(state, retry: retry)) }
    if let genesis, genesis != state.genesis { throw RouteRefused(refusal: try chainChanged(state)) }
    if state.module == .dust, let era = state.eraFirstHeight, height < era { throw RouteRefused(refusal: try eraChanged(state)) }
    if height < (state.oldest ?? latest) { throw RouteRefused(refusal: try heightGone(state)) }
    if height > latest { throw RouteRefused(refusal: try heightAhead(state, retry: retry)) }
    guard let manifest = state.manifest(height), manifest.height == height, manifest.module == state.module else {
        throw Failure("\(state.module.rawValue) has no manifest of height \(height), inside its window \(state.oldest.map(String.init) ?? "undefined") to \(latest)")
    }
    return manifest
}

/// A state of the manifests of a window: `latest` and `oldest` their highest and lowest heights. Throws a `RangeError`
/// for a manifest of another module or genesis, two of one height, or one that splits a name into more tables than
/// `maxTables`.
public func servedState(module: SyncModule, genesis: String, prefix: String, manifests: [Manifest], eraFirstHeight: Int? = nil,
                        maxTables: Int = maxCallTables) throws -> ServedState {
    try checkCount(maxTables, "the most tables", min: 1)
    var byHeight: [Int: Manifest] = [:]
    for m in manifests {
        if m.module != module { throw RangeError("a manifest of \(m.module.rawValue) is not one of \(module.rawValue)") }
        if m.genesis != genesis { throw RangeError("the manifest of height \(m.height) is of another genesis") }
        if byHeight[m.height] != nil { throw RangeError("two manifests of height \(m.height)") }
        for name in m.queryNames {
            let tables = try m.tablesOf(name).tables
            if tables > maxTables {
                throw RangeError("the manifest of height \(m.height) splits \(name) into \(tables) tables, more than the \(maxTables) its query route is declared for")
            }
        }
        byHeight[m.height] = m
    }
    let latest = byHeight.keys.max()
    let oldest = byHeight.keys.min()
    let era = eraFirstHeight ?? latest.flatMap { byHeight[$0]?.eraFirstHeight }
    return ServedState(module: module, genesis: genesis, latest: latest, oldest: oldest, eraFirstHeight: module == .dust ? era : nil,
                       prefix: prefix, manifests: byHeight)
}

/// The window of a sync module's heights: every height published since the server started (`first`), up to the last
/// `heights` (the latest and the ones before it). Ported from `src/private-sync/tables/follow/window.ts`.
public func windowOf(first: Int, latest: Int, heights: Int) -> (oldest: Int, latest: Int) {
    (Swift.max(first, latest - heights + 1), latest)
}

/// The heights a server keeps in its window unless told otherwise: 20.
public let defaultWindowHeights = 20

// MARK: - The wallet's reading of a refusal

/// An answer of a sync module that is not what the wallet asked for, as the wallet reads it: a refusal with the body
/// above, an error in the core's envelope `{ "error": { "code", "message" } }`, or an answer it cannot read.
public enum RouteAnswerError: Error, Equatable, Sendable, CustomStringConvertible {
    /// `{ code, message, latest, manifest }` with its status, and the `Retry-After` seconds when the answer gives a
    /// number above 0.
    case refusal(status: Int, code: String, message: String, latest: Int?, manifest: String?, retryAfterSeconds: Double?)
    /// An error of UmbraDB's own, or an answer the wallet cannot read (`unreadable`).
    case server(status: Int, code: String, message: String)

    /// Reads an answer's status, its `Retry-After` header (when it has one) and its body; `what` names the request.
    public static func read(status: Int, retryAfter: String?, body: [UInt8], what: String) -> RouteAnswerError {
        let text = String(decoding: body, as: UTF8.self)
        guard let json = try? JSON.value(text) else {
            return .server(status: status, code: "unreadable", message: "\(what): \(String(text.prefix(200)))")
        }
        if let code = json["code"]?.string {
            let retry = retryAfter.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            let seconds = retry.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            return .refusal(status: status, code: code, message: json["message"]?.string ?? "", latest: json["latest"]?.int,
                            manifest: json["manifest"]?.string, retryAfterSeconds: seconds)
        }
        let error = json["error"]
        let code = error?["code"]?.string ?? "unknown"
        let message = error?["message"]?.string ?? String(text.prefix(200))
        return .server(status: status, code: code, message: "\(what): \(message)")
    }

    /// The refusal's code as one of the routes', when it is one.
    public var refusalCode: RouteRefusalCode? {
        if case let .refusal(_, code, _, _, _, _) = self { return RouteRefusalCode(rawValue: code) }
        return nil
    }

    public var description: String {
        switch self {
        case let .refusal(status, code, message, _, _, _): return "\(status) \(code): \(message)"
        case let .server(status, code, message): return "\(status) \(code): \(message)"
        }
    }
}
