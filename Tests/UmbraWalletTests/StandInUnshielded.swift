// The stand-ins of the unshielded tests (`UnshieldedTests.swift`): a `mod-unshielded` for one address (the web wallet's
// `MockUnshielded` of `test/unshielded.test.ts`), the stand-in `mod-shielded` of `TopicTests` with the masks and the
// calls answered as zeros so that a sync's private read passes, and a store whose writes of one key fail on demand.
// Needs no server.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// A value read and written under a lock: what a test sets while a request may be answered on another thread.
@propertyWrapper
final class Guarded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(wrappedValue: Value) { value = wrappedValue }
    var wrappedValue: Value {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// An output on the stand-in's chain.
struct ChainRow: Equatable {
    let intentHash: String
    let outputNo: Int
    let tokenType: String
    /// Decimal.
    let value: String
    let height: Int
    let txIndex: Int
    var spentHeight: Int?
    var spentTxIndex: Int?

    /// The output's name in a wallet: its intent hash, a slash and its output number.
    var key: String { "\(intentHash)/\(outputNo)" }
}

/// A stand-in `mod-unshielded` for one address: the two routes over a chain of rows that a test moves, and the frame of
/// the topic each block makes.
///
/// - The route of every output answers every row of the address as of a height, the route of the changes the rows
///   created or spent above `since`, in pages of `pageSize`. A cursor carries the height of its first page: later pages
///   are read at it.
/// - The address is Bech32m text of Preprod (`mn_addr_preprod1…`, or `addressPrefix`) in a request, a filter and a
///   message; any other form is refused `400 invalid-request`. Other bytes are `0x` lower-case hex, heights and values
///   decimal strings.
/// - Every row of a route and of a message carries `registeredForDustGeneration`, as the server's do: `false` in a
///   message, `registered` in a route's row. A route's row carries its height's block time, or its own (`blockTimes`).
/// - `since` above the height is refused `400` with the code `since-above-height`; a stand-in that does not serve the
///   module answers `404` in the core's envelope.
/// - A request that is not of the module goes to `inner`, or is answered `404` in the core's envelope.
final class StandInUnshielded: HTTPTransport, @unchecked Sendable {
    /// The NIGHT token type, and another.
    static let night = String(repeating: "00", count: 32)
    static let otherToken = String(repeating: "7c", count: 32)

    private let lock = NSRecursiveLock()
    private let inner: HTTPTransport?
    private var chain: [ChainRow] = []
    private var lines: [String] = []
    private var wireLines: [String] = []
    private var otherPaths: [String] = []
    private var answers = 0
    private var made = 0

    @Guarded var address: String
    @Guarded var height: Int
    @Guarded var served = true
    @Guarded var pageSize = 2
    /// Answers the nth request of the module (from 1) with a `500`.
    @Guarded var failAt: Int?
    /// Answers every request of the module with a `500`.
    @Guarded var failing = false
    /// The body of every `200`, in place of the route's answer: an answer that is not of the routes' shape.
    @Guarded var body: String?
    /// The `registeredForDustGeneration` of every route's row, as JSON: `null` for a server without `core-dust-generations`.
    @Guarded var registered = "false"
    /// The block time a route gives a row, by the row's name, in place of its height's (`blockTime`).
    @Guarded var blockTimes: [String: String] = [:]
    /// What an address of the request starts with: Preprod's, or another network's.
    @Guarded var addressPrefix = "mn_addr_preprod1"
    /// The code of the refusal of a `since` above the height: the module's own, or the kind the specification names.
    @Guarded var aheadCode = "since-above-height"
    /// Gives every page the same cursor: pages that do not end.
    @Guarded var loop = false
    /// A page read with a cursor states the committed height, not the one its cursor carries: a pass of two heights.
    @Guarded var cursorForgetsHeight = false
    /// The text of a `500` names the request as it was sent, its address and its cursor with it.
    @Guarded var failureNamesTheRequest = false
    /// `changes` gives its rows in the module's two parts: those created above `since`, then those spent above it, so an
    /// output created and spent above `since` comes twice.
    @Guarded var twoParts = false
    /// Called after each answer of a page with how many so far: a test moves the chain there.
    @Guarded var afterAnswer: ((Int) -> Void)?
    /// While set, the answer of each request of `changes` is made when the request comes (of the chain as it is then)
    /// and held until the flag is cleared: a read under way, for a test to act meanwhile.
    @Guarded var holdingChanges = false
    private var heldNow = 0

    init(address: String, height: Int, inner: HTTPTransport? = nil) {
        self.address = address
        self.height = height
        self.inner = inner
    }

    /// The chain's rows, in the order they were created.
    var rows: [ChainRow] { lock.withLock { chain } }

    /// Each request of the module as its route, its `since`, whether it had a cursor, and its status.
    var requests: [String] { lock.withLock { lines } }

    /// Each request of the module as it was sent: `METHOD path?query`.
    var wire: [String] { lock.withLock { wireLines } }

    /// The paths of the requests that were not of the module, in order.
    var others: [String] { lock.withLock { otherPaths } }

    /// The answers of `changes` held now (`holdingChanges`).
    var held: Int { lock.withLock { heldNow } }

    /// The block hash at `height`, hex.
    func hash(_ height: Int) -> String {
        let hex = String(height, radix: 16)
        return String(repeating: "0", count: 64 - hex.count) + hex
    }

    /// The time of the block at `height`.
    static func blockTime(_ height: Int) -> String {
        isoString(milliseconds: 1_796_083_200_000 + Int64(height) * 6000)
    }

    /// An output of the address created at `height` by the transaction at `txIndex`.
    @discardableResult
    func create(_ height: Int, _ txIndex: Int, _ value: String, _ tokenType: String = StandInUnshielded.night) -> ChainRow {
        lock.withLock {
            made += 1
            let row = ChainRow(intentHash: Bytes.hex(drawnBytes(1000 + made, 32)), outputNo: made % 3, tokenType: tokenType, value: value, height: height,
                               txIndex: txIndex, spentHeight: nil, spentTxIndex: nil)
            chain.append(row)
            return row
        }
    }

    /// `row` on the chain, as made elsewhere (a fixture's output).
    func add(_ row: ChainRow) {
        lock.withLock { chain.append(row) }
    }

    /// Marks `row` spent at `height` by the transaction at `txIndex`.
    func spend(_ row: ChainRow, _ height: Int, _ txIndex: Int) {
        lock.withLock {
            guard let i = chain.firstIndex(where: { $0.key == row.key }) else { return }
            chain[i].spentHeight = height
            chain[i].spentTxIndex = txIndex
        }
    }

    /// The row of the chain with `row`'s name, as it is now.
    func now(_ row: ChainRow) -> ChainRow? { lock.withLock { chain.first { $0.key == row.key } } }

    /// A row of a topic's message: the output, and the index of the transaction that created or spent it.
    static func entry(_ row: ChainRow, txIndex: Int = 0) -> String {
        #"{"intentHash":"0x\#(row.intentHash)","outputNo":\#(row.outputNo),"tokenType":"0x\#(row.tokenType)","value":"\#(row.value)","#
            + #""txIndex":\#(txIndex),"registeredForDustGeneration":false}"#
    }

    /// A frame of the topic at `height`, with the message of the address when `spent` or `created` holds a row; `before`
    /// are the messages of other topics the frame carries first, each as JSON.
    func frame(_ height: Int, spent: [String] = [], created: [String] = [], incomplete: Bool = false, before: [String] = []) -> String {
        var messages = before
        if incomplete {
            messages.append(#"{"topic":"unshielded.changes","value":{"address":"\#(address)","incompleteResponse":true,"spent":[],"created":[]}}"#)
        } else if !spent.isEmpty || !created.isEmpty {
            messages.append(#"{"topic":"unshielded.changes","value":{"address":"\#(address)","spent":[\#(spent.joined(separator: ","))],"#
                + #""created":[\#(created.joined(separator: ","))]}}"#)
        }
        return #"{"type":"height","height":"\#(height)","hash":"0x\#(hash(height))","messages":[\#(messages.joined(separator: ","))]}"#
    }

    /// The next block: it creates an output for each value and type of `created` and spends `spent`, all in its
    /// transaction 0. Returns the frame the topic sends a subscriber of the address: with no change of the address, a
    /// frame with no message; with `incomplete`, a message with `incompleteResponse: true` and no rows. No other message
    /// has that field. `before`: the messages of other topics the frame carries.
    @discardableResult
    func block(created: [(String, String)] = [], spent: [ChainRow] = [], incomplete: Bool = false, before: [String] = []) -> String {
        lock.withLock {
            height += 1
            let at = height
            let rows = created.map { create(at, 0, $0.0, $0.1) }
            for row in spent { spend(row, at, 0) }
            if created.isEmpty && spent.isEmpty { return frame(at, before: before) }
            return frame(at, spent: spent.map { Self.entry($0) }, created: rows.map { Self.entry($0) }, incomplete: incomplete, before: before)
        }
    }

    private static func json(_ status: Int, _ body: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["content-type": "application/json"], body: Data(body.utf8))
    }

    /// `404` as the core answers a path no module serves.
    static func notFound(_ path: String) -> HTTPResponse {
        json(404, #"{"error":{"code":"not-found","message":"\#(path)"}}"#)
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.url.path
        guard path == "/unshielded/outputs" || path == "/unshielded/changes" else {
            lock.withLock { otherPaths.append(path) }
            if let inner { return try await inner.send(request) }
            return Self.notFound(path)
        }
        let response = lock.withLock { answer(request) }
        if path == "/unshielded/changes" && holdingChanges {
            lock.withLock { heldNow += 1 }
            defer { lock.withLock { heldNow -= 1 } }
            while holdingChanges { try await Task.sleep(nanoseconds: 2_000_000) }
        }
        return response
    }

    private func answer(_ request: HTTPRequest) -> HTTPResponse {
        let path = request.url.path
        let route = String(path.dropFirst("/unshielded/".count))
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func parameter(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let since = parameter("since").flatMap { Int($0) }
        let cursor = parameter("cursor")
        wireLines.append("\(request.method) \(path)\(request.url.query.map { "?\($0)" } ?? "")")
        let line = "\(route)\(since.map { " since=\($0)" } ?? "")\(cursor == nil ? "" : " cursor")"
        func respond(_ status: Int, _ body: String) -> HTTPResponse {
            lines.append("\(line) \(status)")
            return Self.json(status, body)
        }
        if !served { return respond(404, #"{"error":{"code":"not-found","message":"\#(path)"}}"#) }
        if failing || failAt == lines.count + 1 {
            let named = failureNamesTheRequest ? " at \(request.url.absoluteString)" : ""
            return respond(500, #"{"error":{"code":"internal","message":"a failure of the test\#(named)"}}"#)
        }
        if let since, since > height { return respond(400, #"{"error":{"code":"\#(aheadCode)","message":"since: above the committed height"}}"#) }
        var at = height
        var offset = 0
        if let cursor {
            let parts = cursor.split(separator: ".").compactMap { Int($0) }
            if parts.count == 2 { (at, offset) = (cursorForgetsHeight ? height : parts[0], parts[1]) }
        }
        // Hex, another network's address and an upper-case form are refused; another address of the network has no row.
        let asked = parameter("address") ?? ""
        if asked.range(of: "^\(addressPrefix)[02-9ac-hj-np-z]+$", options: .regularExpression) == nil {
            return respond(400, #"{"error":{"code":"invalid-request","message":"input/address: expected an unshielded address of this network"}}"#)
        }
        if let body { return respond(200, body) }
        var visible = asked != address ? [] : chain.filter { r in
            r.height <= at && (since == nil || r.height > since! || (r.spentHeight.map { $0 > since! && $0 <= at } ?? false))
        }
        if twoParts, let since {
            visible = visible.filter { $0.height > since } + visible.filter { r in r.spentHeight.map { $0 > since && $0 <= at } ?? false }
        }
        let outputs = visible.dropFirst(offset).prefix(pageSize).map { r -> String in
            let spent = r.spentHeight.map { $0 <= at } ?? false
            return #"{"intentHash":"0x\#(r.intentHash)","outputNo":\#(r.outputNo),"tokenType":"0x\#(r.tokenType)","value":"\#(r.value)","#
                + #""height":"\#(r.height)","txIndex":\#(r.txIndex),"blockTime":"\#(blockTimes[r.key] ?? Self.blockTime(r.height))","#
                + #""spentHeight":\#(spent ? "\"\(r.spentHeight!)\"" : "null"),"spentTxIndex":\#(spent ? String(r.spentTxIndex!) : "null"),"#
                + #""registeredForDustGeneration":\#(registered)}"#
        }
        let next = loop ? "\"\(at).0\"" : offset + pageSize < visible.count ? "\"\(at).\(offset + pageSize)\"" : "null"
        let response = respond(200, #"{"height":"\#(at)","hash":"0x\#(hash(at))","outputs":[\#(outputs.joined(separator: ","))],"nextCursor":\#(next)}"#)
        answers += 1
        afterAnswer?(answers)
        return response
    }
}

/// `length` bytes drawn from `seed`, the same at every run.
func drawnBytes(_ seed: Int, _ length: Int) -> [UInt8] {
    var x = UInt32(truncatingIfNeeded: seed &* 2_654_435_761)
    if x == 0 { x = 1 }
    var out: [UInt8] = []
    out.reserveCapacity(length)
    for _ in 0..<length {
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        out.append(UInt8(truncatingIfNeeded: x))
    }
    return out
}

/// The stand-in `mod-shielded` of `TopicTests` with what a sync's private read asks beyond it: a block of masks
/// answered as zeros and a call as one answer of zeros a request, of the lengths the manifest's table gives (what a
/// wallet sends is real, what it decodes is no record). While `failing`, every path of the module is answered `500`;
/// a path of no module is answered `404` in the core's envelope.
final class ShieldedWithTables: HTTPTransport, @unchecked Sendable {
    let module: StandInShielded
    @Guarded var failing = false
    /// A path's ending that answers `404` while it is set (`/manifest`, say): a route a served module does not have.
    @Guarded var missing: String?

    init(_ module: StandInShielded) { self.module = module }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.url.path
        guard path.hasPrefix("/shielded/") else { return StandInUnshielded.notFound(path) }
        if let missing, path.hasSuffix(missing) { return StandInUnshielded.notFound(path) }
        if failing {
            return HTTPResponse(status: 500, headers: ["content-type": "application/json"],
                                body: Data(#"{"error":{"code":"internal","message":"a failure of the shielded stand-in"}}"#.utf8))
        }
        let parts = path.split(separator: "/").map(String.init)
        if parts.count >= 4, let height = Int(parts[1]), height <= module.height {
            let named = ["x-umbra-height": String(module.height)]
            if parts[2] == "masks" { return HTTPResponse(status: 200, headers: named, body: Data(count: MasksFile.blockMasksBytes)) }
            if parts[2] == "query", let entry = module.manifest(at: height).names[parts[3]], let rows = entry.rows, let cols = entry.cols {
                let profile = module.example.profile
                let count = (request.body?.count ?? 0) / (try profile.requestBytes(rows: rows))
                return HTTPResponse(status: 200, headers: named, body: Data(count: count * (try profile.answerBytes(cols: cols))))
            }
        }
        return try await module.transport.send(request)
    }
}

/// A store in memory whose writes of the keys that end in `failingSuffix` throw while it is set.
final class FailingStorage: Storage, @unchecked Sendable {
    let inner = MemoryStorage()
    @Guarded var failingSuffix: String?

    func read(_ key: String) throws -> Data? { try inner.read(key) }

    func write(_ key: String, _ value: Data) throws {
        if let suffix = failingSuffix, key.hasSuffix(suffix) { throw WalletError("the store is full: \(key) was not written") }
        try inner.write(key, value)
    }

    func delete(_ key: String) throws { try inner.delete(key) }

    func keys(prefix: String) throws -> [String] { try inner.keys(prefix: prefix) }
}
