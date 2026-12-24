// The wallet's requests to `mod-unshielded` of an UmbraDB server: the outputs of one address, by two routes. Ported from
// the web wallet's `src/net/unshielded.ts`.
//
// - `GET /unshielded/outputs?address=mn_addr_…&cursor=…&limit=…`: every output of the address, spent or not, in creation
//   order.
// - `GET /unshielded/changes?address=mn_addr_…&since=H&cursor=…&limit=…`: the address's outputs created or spent above
//   height `since`. An output created and spent above it comes twice in one pass, the same row both times.
//
// Both answer `{ height, hash, outputs, nextCursor }`: the committed height and block hash the answer was read at, a
// page of rows, and the cursor of the next page (null on the last).
//
// - An address is the unshielded address as the wallet writes it for the network: Bech32m text over the owner's 32
//   bytes, `mn_addr1…` on Mainnet and `mn_addr_<network>1…` elsewhere, in lower case. A request's `address`, the topic's
//   filter and a message's `address` are this text; the server refuses hex and another network's address.
// - Other bytes (an intent hash, a token type, a block hash) are `0x` lower-case hex; the wallet holds hex without the
//   `0x`. A height and a value are digits in a string (a number is taken too); a value is at most 2^128 − 1 and is held
//   as decimal text.
//
// Unlike the private-sync routes, these name the wallet's address: an unshielded address is public on chain, and the
// server sees which address a wallet asks for. A wallet reads them only when it was opened to
// (`WalletOptions.unshielded`). What the meter keeps of a request names neither the address nor a cursor.

import Foundation
import UmbraClient

/// The module's name, as a server's configuration and its messages write it.
public let unshieldedModule = "mod-unshielded"
/// The area the module's routes and topic are served under: `/unshielded/…`, `unshielded.changes`.
public let unshieldedArea = "unshielded"
/// The most rows the server gives in a page. A read of a whole list asks for it: a request with no limit gets a short
/// page.
public let unshieldedPageLimit = 1_000
/// The topic of each block's changes, filtered by address.
public let unshieldedTopic = "unshielded.changes"
/// The NIGHT token type: 32 zero bytes.
public let nightTokenType = String(repeating: "0", count: 64)

/// One unshielded output as the routes give it.
public struct UnshieldedRow: Hashable, Sendable, Codable {
    /// 32 bytes, hex. With `outputNo`, the output's identity: a row replaces the wallet's copy of the same two.
    public var intentHash: String
    public var outputNo: Int
    /// 32 bytes, hex.
    public var tokenType: String
    /// In the token's smallest unit, decimal, at most 2^128 − 1.
    public var value: String
    /// The block that created it, and the transaction's index in it.
    public var height: Int
    public var txIndex: Int
    /// The creating block's time, ISO 8601; nil for a row a topic's frame brought, which carries none.
    public var blockTime: String?
    /// The block that spent it and the transaction's index in it; both nil while unspent.
    public var spentHeight: Int?
    public var spentTxIndex: Int?
    /// Whether the output generates Dust (its nonce is in the ledger's generation index), as `core-dust-generations`
    /// tells; nil where the server gives null (it does not run that module) or nothing (spec 00105, Decision 11).
    public var registeredForDustGeneration: Bool?

    public init(intentHash: String, outputNo: Int, tokenType: String, value: String, height: Int, txIndex: Int, blockTime: String?,
                spentHeight: Int?, spentTxIndex: Int?, registeredForDustGeneration: Bool? = nil) {
        self.intentHash = intentHash
        self.outputNo = outputNo
        self.tokenType = tokenType
        self.value = value
        self.height = height
        self.txIndex = txIndex
        self.blockTime = blockTime
        self.spentHeight = spentHeight
        self.spentTxIndex = spentTxIndex
        self.registeredForDustGeneration = registeredForDustGeneration
    }

    /// An output's name in the wallet: its intent hash and output number.
    public var key: String { "\(intentHash)/\(outputNo)" }
}

/// A row of a topic's message: the output, and the index of the transaction that created or spent it in the frame's
/// block.
public struct UnshieldedChange: Hashable, Sendable {
    public let intentHash: String
    public let outputNo: Int
    public let tokenType: String
    public let value: String
    public let txIndex: Int
    /// Given only by a server whose messages carry whole rows.
    public let blockTime: String?
    /// As a row's.
    public let registeredForDustGeneration: Bool?

    public init(intentHash: String, outputNo: Int, tokenType: String, value: String, txIndex: Int, blockTime: String?,
                registeredForDustGeneration: Bool? = nil) {
        self.intentHash = intentHash
        self.outputNo = outputNo
        self.tokenType = tokenType
        self.value = value
        self.txIndex = txIndex
        self.blockTime = blockTime
        self.registeredForDustGeneration = registeredForDustGeneration
    }

    public var key: String { "\(intentHash)/\(outputNo)" }
}

/// A message of `unshielded.changes`: one address's changes of one block.
public struct UnshieldedChanges: Hashable, Sendable {
    /// The address as the server writes it: Bech32m text of the network.
    public let address: String
    /// The block held more changes of the address than a message carries (256): no rows, the wallet reads `changes`.
    /// The server sends the field only when it is true.
    public let incompleteResponse: Bool
    public let spent: [UnshieldedChange]
    public let created: [UnshieldedChange]
}

/// One page of a route's answer.
public struct UnshieldedPage: Hashable, Sendable {
    public let height: Int
    /// The block hash at `height`, hex.
    public let hash: String
    public let outputs: [UnshieldedRow]
    public let nextCursor: String?
}

/// The server does not serve `mod-unshielded`: its routes answer `404`.
public struct UnshieldedNotServed: Error, CustomStringConvertible, Sendable {
    public let path: String
    public var description: String { "the server does not serve \(unshieldedModule) (\(path) answered 404)" }
}

/// `changes` refused (`400`, code `since-above-height`, of kind `out-of-range`): `since` is above the server's committed
/// height.
public struct SinceAhead: Error, CustomStringConvertible, Sendable {
    public let since: Int
    public let message: String
    public var description: String {
        "the server has not reached height \(since), the height the wallet's unshielded outputs are synced to" + (message.isEmpty ? "" : ": \(message)")
    }
}

/// The largest integer a JSON number holds exactly, as the web wallet's reader bounds a height.
private let largestSafeInteger = 9_007_199_254_740_991

private func isDigits(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
}

/// `0x` lower-case hex of 32 bytes, as the wallet holds it: without the `0x`. Nil for anything else.
func unshieldedHex32(_ value: JSONValue?) -> String? {
    guard let text = value?.string, text.hasPrefix("0x") else { return nil }
    let hex = String(text.dropFirst(2))
    return Bytes.isLowerHex(hex, bytes: 32) ? hex : nil
}

/// A non-negative integer given as a decimal string or a number, within what a JSON number holds exactly.
func unshieldedInteger(_ value: JSONValue?) -> Int? {
    guard let value else { return nil }
    let n: Int?
    switch value {
    case let .number(number): n = number.safeInteger
    case let .string(text): n = isDigits(text) && text.utf8.count <= 16 ? Int(text) : nil
    default: n = nil
    }
    guard let n, n >= 0, n <= largestSafeInteger else { return nil }
    return n
}

/// A non-negative integer of at most 2^128 − 1, given as a decimal string or a number: as decimal text with no leading
/// zero.
func unshieldedAmount(_ value: JSONValue?) -> String? {
    guard let value else { return nil }
    switch value {
    case let .string(text): return Unsigned128(decimal: text)?.description
    case let .number(number): return number.safeInteger.flatMap { $0 >= 0 ? String($0) : nil }
    default: return nil
    }
}

/// A field that may be absent or null: `.some(nil)` then, `.some(value)` when `read` takes it, nil when it does not.
private func nullable<T>(_ value: JSONValue?, _ read: (JSONValue?) -> T?) -> T?? {
    guard let value, !value.isNull else { return .some(nil) }
    guard let taken = read(value) else { return nil }
    return .some(taken)
}

/// An unshielded address as text: `mn_addr`, the name of a network after `_` (none for Mainnet), `1`, and Bech32's
/// lower-case characters. Bech32's characters hold no `1`, so the last `1` of the text is the separator.
func isUnshieldedAddressText(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard let split = bytes.lastIndex(of: UInt8(ascii: "1")) else { return false }
    let head = bytes[..<split], data = bytes[(split + 1)...]
    let prefix = Array("mn_addr".utf8)
    guard head.starts(with: prefix) else { return false }
    let network = head.dropFirst(prefix.count)
    if !network.isEmpty {
        let name = network.dropFirst()
        let allowed = { (c: UInt8) in (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(c) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) || c == UInt8(ascii: "-") }
        guard network.first == UInt8(ascii: "_"), !name.isEmpty, name.allSatisfy(allowed) else { return false }
    }
    let bech32 = Set("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
    return !data.isEmpty && data.allSatisfy { bech32.contains($0) }
}

/// `registeredForDustGeneration` as a row keeps it: a boolean, or nil for null or no field; nil (the row refused) for
/// another value.
private func generatesFlag(_ value: JSONValue?) -> Bool?? {
    nullable(value, { $0?.bool })
}

/// A row of a route's answer; nil for one that is not of the routes' shape.
public func readUnshieldedRow(_ value: JSONValue) -> UnshieldedRow? {
    guard value.members != nil,
          let intentHash = unshieldedHex32(value["intentHash"]),
          let outputNo = unshieldedInteger(value["outputNo"]),
          let tokenType = unshieldedHex32(value["tokenType"]),
          let amount = unshieldedAmount(value["value"]),
          let height = unshieldedInteger(value["height"]),
          let txIndex = unshieldedInteger(value["txIndex"]),
          let blockTime = nullable(value["blockTime"], { $0?.string }),
          let spentHeight = nullable(value["spentHeight"], unshieldedInteger),
          let spentTxIndex = nullable(value["spentTxIndex"], unshieldedInteger),
          let generates = generatesFlag(value["registeredForDustGeneration"]) else { return nil }
    // Spent at a height and at an index, or at neither; never before it was created.
    if (spentHeight == nil) != (spentTxIndex == nil) { return nil }
    if let spentHeight, spentHeight < height { return nil }
    return UnshieldedRow(intentHash: intentHash, outputNo: outputNo, tokenType: tokenType, value: amount, height: height, txIndex: txIndex,
                         blockTime: blockTime, spentHeight: spentHeight, spentTxIndex: spentTxIndex, registeredForDustGeneration: generates)
}

private func readUnshieldedChange(_ value: JSONValue) -> UnshieldedChange? {
    guard value.members != nil,
          let intentHash = unshieldedHex32(value["intentHash"]),
          let outputNo = unshieldedInteger(value["outputNo"]),
          let tokenType = unshieldedHex32(value["tokenType"]),
          let amount = unshieldedAmount(value["value"]),
          let txIndex = unshieldedInteger(value["txIndex"]),
          let blockTime = nullable(value["blockTime"], { $0?.string }),
          let generates = generatesFlag(value["registeredForDustGeneration"]) else { return nil }
    return UnshieldedChange(intentHash: intentHash, outputNo: outputNo, tokenType: tokenType, value: amount, txIndex: txIndex, blockTime: blockTime,
                            registeredForDustGeneration: generates)
}

/// A message's value of `unshielded.changes`; nil for one that is not of the topic's shape.
public func readUnshieldedChanges(_ value: JSONValue) -> UnshieldedChanges? {
    guard value.members != nil, let address = value["address"]?.string, isUnshieldedAddressText(address) else { return nil }
    // The field is in a message only when it is true.
    let incomplete: Bool
    if let given = value["incompleteResponse"] {
        guard let flag = given.bool else { return nil }
        incomplete = flag
    } else {
        incomplete = false
    }
    guard let spentList = value["spent"]?.array, let createdList = value["created"]?.array else { return nil }
    var spent: [UnshieldedChange] = []
    var created: [UnshieldedChange] = []
    for item in spentList {
        guard let change = readUnshieldedChange(item) else { return nil }
        spent.append(change)
    }
    for item in createdList {
        guard let change = readUnshieldedChange(item) else { return nil }
        created.append(change)
    }
    return UnshieldedChanges(address: address, incompleteResponse: incomplete, spent: spent, created: created)
}

/// A query parameter's value, every byte outside the unreserved set written `%XX`.
private func queryValue(_ text: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
}

/// The requests to `mod-unshielded`.
public final class UnshieldedClient: @unchecked Sendable {
    private let base: String
    private let transport: HTTPTransport
    private let meter: Meter?

    public init(base: String, transport: HTTPTransport, meter: Meter? = nil) {
        var b = base
        while b.hasSuffix("/") { b.removeLast() }
        self.base = b
        self.transport = transport
        self.meter = meter
    }

    /// A page of every output of `address` (Bech32m text of the server's network), in creation order.
    public func outputs(address: String, cursor: String? = nil, limit: Int? = nil) async throws -> UnshieldedPage {
        try await page("outputs", address: address, since: nil, cursor: cursor, limit: limit)
    }

    /// A page of the outputs of `address` created or spent above height `since`.
    public func changes(address: String, since: Int, cursor: String? = nil, limit: Int? = nil) async throws -> UnshieldedPage {
        try await page("changes", address: address, since: since, cursor: cursor, limit: limit)
    }

    private func page(_ route: String, address: String, since: Int?, cursor: String?, limit: Int?) async throws -> UnshieldedPage {
        let path = "\(unshieldedArea)/\(route)"
        var query = ["address=\(queryValue(address))"]
        if let since { query.append("since=\(since)") }
        if let cursor { query.append("cursor=\(queryValue(cursor))") }
        if let limit { query.append("limit=\(limit)") }
        guard let url = URL(string: "\(base)/\(path)?\(query.joined(separator: "&"))") else { throw WalletError("not a URL: \(base)/\(path)") }
        // What the meter keeps of the request: the route and its parameters' names, never the address or a cursor.
        let shown = "\(path)?address=…" + (since.map { "&since=\($0)" } ?? "") + (cursor == nil ? "" : "&cursor=…")
        let started = monotonicMilliseconds()
        var attempt = 0
        var response: HTTPResponse
        while true {
            do {
                response = try await transport.send(HTTPRequest(method: "GET", url: url, headers: [:], body: nil))
                break
            } catch let error as URLError where error.code != .cancelled {
                // A connection the server closed while it sat idle fails the first request sent on it: sent again, twice
                // at most.
                if attempt >= 2 { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(150 * attempt) * 1_000_000)
            }
        }
        meter?.record(method: "GET", path: shown, status: response.status, bytesUp: 0, bytesDown: response.body.count,
                      ms: monotonicMilliseconds() - started)
        let text = String(decoding: response.body, as: UTF8.self)
        let json = try? JSON.value(text)
        if response.status != 200 {
            let code = json?["error"]?["code"]?.string ?? json?["code"]?.string ?? "unknown"
            // The server's text is kept for the report with the address and the cursor of this request taken out of it.
            var message = json?["error"]?["message"]?.string ?? json?["message"]?.string ?? String(text.prefix(200))
            for secret in [address, queryValue(address), cursor ?? "", cursor.map(queryValue) ?? ""] where !secret.isEmpty {
                message = message.replacingOccurrences(of: secret, with: "…")
            }
            // The module's own code, or the kind the specification names it by.
            if let since, code == "since-above-height" || code == "out-of-range" { throw SinceAhead(since: since, message: message) }
            if response.status == 404 { throw UnshieldedNotServed(path: path) }
            throw RouteAnswerError.server(status: response.status, code: code, message: "\(path): \(message)")
        }
        guard let json, json.members != nil, let height = unshieldedInteger(json["height"]), let hash = unshieldedHex32(json["hash"]),
              let cursorGiven = json["nextCursor"], cursorGiven.isNull || cursorGiven.string != nil, let list = json["outputs"]?.array else {
            throw RouteAnswerError.server(status: 200, code: "unreadable", message: "\(path): the answer is not { height, hash, outputs, nextCursor }")
        }
        var rows: [UnshieldedRow] = []
        rows.reserveCapacity(list.count)
        for item in list {
            guard let row = readUnshieldedRow(item) else {
                throw RouteAnswerError.server(status: 200, code: "unreadable", message: "\(path): a row is not of the route's shape")
            }
            rows.append(row)
        }
        return UnshieldedPage(height: height, hash: hash, outputs: rows, nextCursor: cursorGiven.string)
    }
}
