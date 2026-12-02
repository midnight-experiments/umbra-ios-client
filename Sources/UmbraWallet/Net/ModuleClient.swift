// The wallet's requests to one sync module of an UmbraDB server: the manifest routes, the file routes by byte range with
// `If-Match`, the masks route and the query route, with the refusals each gives; and the core's ledger parameters
// route. Every request is counted by the meter. Ported from the web wallet's `src/net/http.ts`, over URLSession.
//
// No request carries a key, a position or an index: a route names a module, a height, a name, a table and a block, and
// a file read names a byte range that depends on the manifests alone.

import Foundation
import UmbraClient

/// One HTTP request as the wallet sends it.
public struct HTTPRequest: Sendable {
    public let method: String
    public let url: URL
    public let headers: [String: String]
    public let body: Data?
}

/// One HTTP answer: its status, its headers by lower-case name, and its body.
public struct HTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// Where the wallet's requests go: URLSession, or a stand-in in tests. A failure to reach the server throws.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// URLSession with no cache, no cookies and no credentials stored.
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var r = URLRequest(url: request.url)
        r.httpMethod = request.method
        r.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        for (name, value) in request.headers { r.setValue(value, forHTTPHeaderField: name) }
        r.httpBody = request.body
        let (data, response) = try await session.data(for: r)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
        }
        return HTTPResponse(status: http.statusCode, headers: headers, body: data)
    }
}

/// The most bytes a file route of a sync module answers at once (`FILE_READ_BYTES`).
public let fileReadLimit = fileReadBytes

/// A file read answered `412`: the file moved on since the `etag` the read named (a manifest's, or a tail's first
/// answer's).
public struct MovedOn: Error, CustomStringConvertible, Sendable {
    public let file: String
    public var description: String { "\(file) moved on since the etag the read named" }
}

/// A tail read answered `416` with a size below the bytes the wallet holds: the server's file is not the one the wallet
/// holds (another chain, a new ledger era, a server behind another). Nothing of the read is appended; the wallet reads
/// the manifest.
public struct FileShorterThanHeld: Error, CustomStringConvertible, Sendable {
    public let file: String
    /// The byte the read asked from.
    public let held: Int
    /// The file's size, as the `416` gives it.
    public let size: Int
    public var description: String { "\(file) is \(size) bytes on the server, fewer than the \(held) the wallet holds" }
}

/// What a tail read brought: the file's bytes from the byte it began at to the file's end, as the last answer gives
/// it, the file's size, and the last answer's `ETag` (the file's, at that size).
public struct FileTail: Equatable, Sendable {
    public let bytes: [UInt8]
    public let size: Int
    /// The opaque tag, unquoted; nil when the answer had none.
    public let etag: String?
    /// The first answer's `ETag`: the one a pinned read names in `If-Match` on its further ranges.
    public let firstEtag: String?
}

/// An error of the wallet's own, with its message (the web wallet's plain `Error`).
public struct WalletError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// An error as a report names it: `<kind>: <message>`, as the web wallet writes `${e.name}: ${e.message}`.
public func describeError(_ error: Error) -> String {
    switch error {
    case let e as RouteAnswerError:
        if case .refusal = e { return "Refusal: \(e.description)" }
        return "ServerError: \(e.description)"
    case let e as MovedOn: return "MovedOn: \(e.description)"
    case let e as FileShorterThanHeld: return "FileShorterThanHeld: \(e.description)"
    case let e as SyncRestart: return "Restart: \(e.message)"
    case let e as WalletError: return "Error: \(e.message)"
    case let e as URLError: return "NetworkError: \(e.localizedDescription) (\(e.code.rawValue))"
    case let e as RangeError: return "RangeError: \(e.message)"
    case let e as Failure: return "Error: \(e.message)"
    case let e as ManifestError: return "ManifestError: \(e.description)"
    default: return "Error: \(error)"
    }
}

/// The requests to one sync module.
public final class ModuleClient: @unchecked Sendable {
    public let module: SyncModule
    private let base: String
    private let transport: HTTPTransport
    private let meter: Meter

    public init(base: String, module: SyncModule, transport: HTTPTransport, meter: Meter) {
        var b = base
        while b.hasSuffix("/") { b.removeLast() }
        self.base = b
        self.module = module
        self.transport = transport
        self.meter = meter
    }

    private func send(_ method: String, _ path: String, headers: [String: String] = [:], body: Data? = nil) async throws -> (HTTPResponse, Double) {
        let started = monotonicMilliseconds()
        guard let url = URL(string: "\(base)/\(path)") else { throw WalletError("not a URL: \(base)/\(path)") }
        var attempt = 0
        while true {
            do {
                return (try await transport.send(HTTPRequest(method: method, url: url, headers: headers, body: body)), started)
            } catch let error as URLError where error.code != .cancelled {
                // A connection the server closed while it sat idle fails the first request sent on it: sent again, twice
                // at most.
                if attempt >= 2 { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(150 * attempt) * 1_000_000)
            }
        }
    }

    private func count(_ method: String, _ path: String, status: Int, up: Int, down: Int, started: Double) {
        meter.record(method: method, path: redactGenesis(path), status: status, bytesUp: up, bytesDown: down,
                     ms: monotonicMilliseconds() - started)
    }

    private func failure(_ response: HTTPResponse, _ what: String) -> Error {
        RouteAnswerError.read(status: response.status, retryAfter: response.headers["retry-after"], body: [UInt8](response.body), what: what)
    }

    private func bytes(_ method: String, _ path: String, headers: [String: String] = [:], body: Data? = nil, ok: [Int], what: String) async throws -> [UInt8] {
        let (response, started) = try await send(method, path, headers: headers, body: body)
        let up = body?.count ?? 0
        if !ok.contains(response.status) {
            let error: Error = response.status == 412 ? MovedOn(file: what) : failure(response, what)
            count(method, path, status: response.status, up: up, down: 0, started: started)
            throw error
        }
        count(method, path, status: response.status, up: up, down: response.body.count, started: started)
        return [UInt8](response.body)
    }

    private func manifest(_ bytes: [UInt8]) throws -> Manifest {
        try parseManifest(module, String(decoding: bytes, as: UTF8.self), profiles: [.ipirSp1])
    }

    /// The latest manifest, parsed and checked (`parseManifest`).
    public func latestManifest() async throws -> Manifest {
        try manifest(try await bytes("GET", ModuleRoutes.latestManifest(module), ok: [200], what: "\(module.rawValue)'s manifest"))
    }

    /// The manifest of a height of the window.
    public func manifestAt(_ height: Int, genesis: String? = nil) async throws -> Manifest {
        try manifest(try await bytes("GET", ModuleRoutes.manifest(module, height: height, genesis: genesis), ok: [200],
                                     what: "\(module.rawValue)'s manifest of \(height)"))
    }

    /// Bytes [start, end) of `file/<name>` as the manifest whose `etag` is given describes it, in ranges of at most 8 MiB
    /// that end on a multiple of `align`. Throws `MovedOn` on `412`.
    public func fileRange(_ name: String, start: Int, end: Int, etag: String?, align: Int = 1,
                          progress: ((Int, Int) -> Void)? = nil) async throws -> [UInt8] {
        if end <= start { return [] }
        var out = [UInt8](repeating: 0, count: end - start)
        let step = Swift.max(align, fileReadLimit / align * align)
        var at = start
        while at < end {
            let last = Swift.min(end, at + step)
            var headers = ["Range": ModuleRoutes.range(at..<last)]
            if let etag { headers["If-Match"] = ModuleRoutes.ifMatch(etag) }
            let bytes = try await self.bytes("GET", ModuleRoutes.file(module, name: name), headers: headers, ok: [206, 200], what: "file/\(name)")
            // A whole file answered `200` to a range that covers it is the same bytes; any other length is not this range.
            if bytes.count != last - at {
                throw RouteAnswerError.server(status: 200, code: "wrong-length",
                                              message: "file/\(name): asked bytes \(at) to \(last - 1), got \(bytes.count) bytes")
            }
            out.replaceSubrange((at - start)..<(last - start), with: bytes)
            progress?(last - start, end - start)
            at = last
        }
        return out
    }

    /// The tail of `file/<name>`: its bytes from `from` to its end, with no manifest (`common/public-files.md`, "Reading a
    /// file's tail"). `Range: bytes=<from>-` with no `If-Match`; each `206`'s `Content-Range` gives what it holds and
    /// the file's size, and the read goes on from the byte after the last received until an answer ends at the file's
    /// last byte (the server sends at most its limit, 8 MiB, an answer). A `200` (a range ignored) is the whole file:
    /// its bytes from `from` on. A `416` whose size is the byte asked from is nothing new; of a smaller size it throws
    /// `FileShorterThanHeld`. The bytes of all answers together must be whole entries of `align` bytes, else nothing is
    /// returned. `pinned` (the spend file, whose last chunk a block rewrites): every range after the first names the
    /// first answer's `ETag` in `If-Match`, and a `412` throws `MovedOn`.
    public func fileTail(_ name: String, from: Int, align: Int = 1, pinned: Bool = false,
                         progress: ((Int, Int) -> Void)? = nil) async throws -> FileTail {
        precondition(from >= 0 && align >= 1, "a tail read from a byte, in entries of at least one byte")
        let path = ModuleRoutes.file(module, name: name)
        let what = "file/\(name)"
        var out: [UInt8] = []
        var at = from
        var size = from
        var etag: String?
        var firstEtag: String?
        var answers = 0
        func done() throws -> FileTail {
            if out.count % align != 0 {
                throw RouteAnswerError.server(status: 206, code: "partial-entry",
                                              message: "\(what): a tail of \(out.count) bytes from byte \(from) is not whole entries of \(align) bytes")
            }
            return FileTail(bytes: out, size: size, etag: etag, firstEtag: firstEtag)
        }
        func malformed(_ response: HTTPResponse, _ why: String) -> Error {
            RouteAnswerError.server(status: response.status, code: "wrong-range", message: "\(what): asked bytes from \(at), \(why)")
        }
        while true {
            var headers = ["Range": ModuleRoutes.range(from: at)]
            if pinned, answers > 0, let firstEtag { headers["If-Match"] = ModuleRoutes.ifMatch(firstEtag) }
            let (response, started) = try await send("GET", path, headers: headers)
            answers += 1
            let down = response.status == 206 || response.status == 200 ? response.body.count : 0
            count("GET", path, status: response.status, up: 0, down: down, started: started)
            let tag = entityTag(response.headers["etag"])
            if answers == 1 { firstEtag = tag }
            switch response.status {
            case 206:
                let header = response.headers["content-range"]
                guard let range = ContentRange(header), let first = range.first, let last = range.last, let total = range.size else {
                    throw malformed(response, "got a 206 whose Content-Range is \(header ?? "missing")")
                }
                guard first == at else { throw malformed(response, "got bytes \(first) to \(last)") }
                guard response.body.count == last - first + 1 else {
                    throw malformed(response, "got \(response.body.count) bytes for the range \(first) to \(last)")
                }
                out += response.body
                size = total
                etag = tag
                progress?(out.count, total - from)
                if last == total - 1 { return try done() }
                at = last + 1
            case 200:
                // A range ignored: the whole file, which replaces what earlier answers brought.
                if response.body.count < from { throw FileShorterThanHeld(file: what, held: from, size: response.body.count) }
                out = [UInt8](response.body[response.body.startIndex.advanced(by: from)...])
                size = response.body.count
                etag = tag
                return try done()
            case 416:
                let header = response.headers["content-range"]
                guard let range = ContentRange(header), range.first == nil, let total = range.size else {
                    throw malformed(response, "got a 416 whose Content-Range is \(header ?? "missing")")
                }
                if total < at { throw FileShorterThanHeld(file: what, held: at, size: total) }
                if total > at { throw malformed(response, "got a 416 for a file of \(total) bytes") }
                size = total
                etag = tag
                return try done()
            case 412:
                throw MovedOn(file: what)
            default:
                throw failure(response, what)
            }
        }
    }

    /// `file/<name>` from byte `start` to its end, for a file whose length the manifest does not give (the Dust spend
    /// file): ranges of the route's limit, each with the same `If-Match`, until one comes back short or past the end.
    public func fileFrom(_ name: String, start: Int, etag: String) async throws -> [UInt8] {
        var out: [UInt8] = []
        var at = start
        let path = ModuleRoutes.file(module, name: name)
        while true {
            let headers = ["Range": ModuleRoutes.range(at..<(at + fileReadLimit)), "If-Match": ModuleRoutes.ifMatch(etag)]
            let (response, started) = try await send("GET", path, headers: headers)
            if response.status == 416 {
                count("GET", path, status: 416, up: 0, down: 0, started: started)
                break
            }
            if response.status != 206 && response.status != 200 {
                let error: Error = response.status == 412 ? MovedOn(file: "file/\(name)") : failure(response, "file/\(name)")
                count("GET", path, status: response.status, up: 0, down: 0, started: started)
                throw error
            }
            count("GET", path, status: response.status, up: 0, down: response.body.count, started: started)
            out += response.body
            if response.body.count < fileReadLimit { break }
            at += fileReadLimit
        }
        return out
    }

    /// A whole file whose entries vary in size (the date map), as the manifest whose `etag` is given describes it.
    public func fileWhole(_ name: String, etag: String) async throws -> [UInt8] {
        try await bytes("GET", ModuleRoutes.file(module, name: name), headers: ["If-Match": ModuleRoutes.ifMatch(etag)], ok: [200], what: "file/\(name)")
    }

    /// One column block's masks at a height (no `If-Match`: the route has no `ETag`).
    public func masks(height: Int, name: String, table: Int, block: Int, genesis: String) async throws -> [UInt8] {
        try await bytes("GET", ModuleRoutes.masks(module, height: height, name: name, table: table, block: block, genesis: genesis), ok: [200],
                        what: "masks of \(name) \(table)/\(block)")
    }

    /// A call to a name's tables at a height: the body is the requests, the answer one answer a request.
    public func query(height: Int, name: String, genesis: String, body: Data, counts: String?) async throws -> [UInt8] {
        try await bytes("POST", ModuleRoutes.query(module, height: height, name: name, genesis: genesis, counts: counts),
                        headers: ["Content-Type": octetStream], body: body, ok: [200], what: "a call to \(name)")
    }

    /// The core's ledger parameters route (`common/parameters.md`), as JSON.
    public func parameters() async throws -> JSONValue {
        let bytes = try await self.bytes("GET", ModuleRoutes.parameters, ok: [200], what: "the ledger parameters")
        return try JSON.value(String(decoding: bytes, as: UTF8.self))
    }
}

/// A route with its `genesis` parameter's value written `…`, as the meter keeps it.
func redactGenesis(_ path: String) -> String {
    guard let range = path.range(of: "genesis=") else { return path }
    var end = range.upperBound
    while end < path.endIndex, let c = path[end].asciiValue, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(c) {
        end = path.index(after: end)
    }
    if end == range.upperBound { return path }
    return path.replacingCharacters(in: range.upperBound..<end, with: "…")
}
