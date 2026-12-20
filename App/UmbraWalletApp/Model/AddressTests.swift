// The Test buttons of the Config screen: each asks the address as typed, saved or not, whether it answers as what it
// should be, and sends nothing of the wallet. Ported from the web wallet's page (`testServer` and `testNode` in
// `src/ui/main.ts`; its `testProver` has no counterpart: the app proves on the device and has no proof server):
//
// - the UmbraDB server: the ledger parameters, each sync module's manifest with its genesis against the one expected,
//   the unshielded outputs' route asked with no address (a served module refuses that `400`, so no address is named),
//   and a subscription to the topics over its WebSocket, closed once the server takes it. A module the server does not
//   serve (`404`) is named as absent and is not a failure, unless it serves none of the three;
// - the node: its chain's name, its genesis against the one expected and its finalized height, over JSON-RPC on a
//   WebSocket (nothing is submitted).
//
// Each gives up after 8 seconds. The requests use an ephemeral session: no cache, no cookies, no stored credentials.

import Foundation

enum AddressTests {
    static let timeoutSeconds = 8.0

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = timeoutSeconds
        c.timeoutIntervalForResource = timeoutSeconds
        return URLSession(configuration: c)
    }()

    private static func root(_ base: String) -> String {
        var r = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while r.hasSuffix("/") { r.removeLast() }
        return r
    }

    /// The body of a `GET`, as text; a status outside 200–299 is a failure.
    private static func getText(_ address: String) async throws -> String {
        let answer = try await getStatus(address)
        guard (200..<300).contains(answer.status) else { throw Failure("HTTP \(answer.status)") }
        return answer.text
    }

    /// The status and the body of a `GET`, whatever the status.
    private static func getStatus(_ address: String) async throws -> (status: Int, text: String) {
        guard let url = URL(string: address), let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()), url.host != nil else {
            throw Failure("not an HTTP address (http:// or https://)")
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch let error as URLError where error.code == .timedOut {
            throw Failure("no answer in \(Int(timeoutSeconds)) s")
        } catch {
            throw Failure("unreachable: \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else { throw Failure("not an HTTP answer") }
        return (http.statusCode, String(decoding: data, as: UTF8.self))
    }

    private static func json(_ text: String, _ what: String) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw Failure("\(what): the address answers, but not as an UmbraDB server")
        }
        return object
    }

    private static func sameGenesis(_ found: String, _ expected: String) throws -> String {
        if expected.isEmpty { return "genesis \(found.prefix(12))…" }
        if found != expected { throw Failure("its genesis \(found.prefix(12))… is not the one expected (\(expected.prefix(12))…)") }
        return "genesis as expected"
    }

    /// A WebSocket opened for one exchange: `exchange` sends and reads; the socket is closed in every case. The exchange
    /// and the timeout race, and the first to end settles it: a receive left waiting on the socket is not waited for
    /// (it does not always end when the socket is cancelled).
    private static func withSocket<T: Sendable>(_ address: String, _ exchange: @escaping @Sendable (URLSessionWebSocketTask) async throws -> T) async throws -> T {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), ["ws", "wss"].contains(scheme), url.host != nil else {
            throw Failure("not a WebSocket address (ws:// or wss://)")
        }
        let socket = session.webSocketTask(with: url)
        socket.resume()
        let settled = Settled<T>()
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            settled.continuation = continuation
            let work = Task {
                do {
                    settled.finish(.success(try await exchange(socket)))
                } catch let failure as Failure {
                    settled.finish(.failure(failure))
                } catch {
                    settled.finish(.failure(Failure("the connection failed: \(error.localizedDescription)")))
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1e9))
                settled.finish(.failure(Failure("no answer in \(Int(timeoutSeconds)) s")))
                work.cancel()
                socket.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    /// A continuation resumed once, by whichever of the exchange and the timeout ends first.
    private final class Settled<T>: @unchecked Sendable {
        private let lock = NSLock()
        var continuation: CheckedContinuation<T, Error>?

        func finish(_ result: Result<T, Error>) {
            lock.lock()
            let c = continuation
            continuation = nil
            lock.unlock()
            c?.resume(with: result)
        }
    }

    private static func receiveText(_ socket: URLSessionWebSocketTask) async throws -> String {
        switch try await socket.receive() {
        case let .string(text): return text
        case let .data(data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    /// The UmbraDB server: the ledger parameters (`/chain/parameters`), each sync module's manifest under its area
    /// (`/shielded/manifest`, `/dust/manifest`), the unshielded outputs' route with no address (`/unshielded/outputs`),
    /// and a subscription to a topic of a module it serves. What it reports names the modules; one that answers `404`
    /// is reported as absent, and the test fails only when all three are.
    static func server(_ base: String, genesis: String) async throws -> String {
        let r = root(base)
        let parameters = try json(try await getText("\(r)/chain/parameters"), "the ledger parameters")
        /// A module's answer: nil when it is not served (`404`); any other status but those `served` names is the test's
        /// failure. A served module's `200` is read as JSON; another status it is known by gives an empty object.
        func module(_ path: String, _ what: String, served: Set<Int> = [200]) async throws -> [String: Any]? {
            let answer = try await getStatus("\(r)/\(path)")
            if answer.status == 404 { return nil }
            guard served.contains(answer.status) else { throw Failure("\(what): HTTP \(answer.status)") }
            return answer.status == 200 ? try json(answer.text, what) : [:]
        }
        let shielded = try await module("shielded/manifest", "mod-shielded")
        var parts: [String] = []
        if let height = (parameters["height"] as? String).flatMap(Int.init) ?? (shielded?["height"] as? Int) { parts.append("height \(int(height))") }
        if let shielded {
            parts += [try sameGenesis(shielded["genesis"] as? String ?? "", genesis), "mod-shielded answers"]
        } else {
            parts.append("no mod-shielded (shielded tokens unavailable)")
        }
        let dust = try await module("dust/manifest", "mod-dust")
        parts.append(dust == nil ? "no mod-dust (Dust unavailable)" : "mod-dust answers")
        // A request with no address: the module refuses it `400`, which says it is served, and names no address.
        let unshielded = try await module("unshielded/outputs", "mod-unshielded", served: [200, 400])
        parts.append(unshielded == nil ? "no mod-unshielded" : "mod-unshielded answers")
        if shielded == nil && dust == nil && unshielded == nil {
            throw Failure("\(parts.joined(separator: "; ")): it serves none of the wallet's modules")
        }
        // The WebSocket: a topic of a module it serves, or, with `mod-unshielded` alone, the socket's opening (its topic
        // takes the wallet's address, which this test does not have).
        let topic = shielded != nil ? "shielded.generations" : dust != nil ? "dust.generations" : nil
        let socketAddress = r.replacingOccurrences(of: "^http", with: "ws", options: .regularExpression)
        do {
            try await withSocket(socketAddress) { socket in
                guard let topic else {
                    // Opened when a ping is answered.
                    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                        socket.sendPing { error in
                            if let error { c.resume(throwing: error) } else { c.resume() }
                        }
                    }
                    return
                }
                try await socket.send(.string("{\"type\":\"subscribe\",\"topics\":[\"\(topic)\"]}"))
                while true {
                    let text = try await receiveText(socket)
                    guard let frame = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                        throw Failure("answered, but not as the topics")
                    }
                    if frame["type"] as? String == "subscribed" { return }
                }
            }
        } catch {
            throw Failure("\(parts.joined(separator: "; ")); but the topics' WebSocket at \(socketAddress): \(error)")
        }
        parts.append(topic == nil ? "the topics' WebSocket opens" : "the topics' WebSocket subscribes")
        return parts.joined(separator: "; ")
    }

    /// The node: its chain's name, its genesis against the one expected, and its finalized height. Nothing is submitted.
    static func node(_ address: String, genesis: String) async throws -> String {
        struct Facts: Sendable {
            var chain = "", genesis = "", height = 0
        }
        let facts = try await withSocket(address.trimmingCharacters(in: .whitespacesAndNewlines)) { socket -> Facts in
            func call(_ id: Int, _ method: String, _ params: [Any] = []) async throws {
                let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
                try await socket.send(.string(String(decoding: body, as: UTF8.self)))
            }
            try await call(1, "system_chain")
            try await call(2, "chain_getBlockHash", [0])
            try await call(3, "chain_getFinalizedHead")
            var facts = Facts()
            var answered = Set<Int>()
            while !answered.isSuperset(of: [1, 2, 4]) {
                let text = try await receiveText(socket)
                guard let m = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                    throw Failure("the address answers, but not as a node")
                }
                guard let id = m["id"] as? Int else { continue }
                if let error = m["error"] as? [String: Any] {
                    throw Failure("the node refused a call: \(error["message"] as? String ?? "no reason given")")
                }
                answered.insert(id)
                switch id {
                case 1: facts.chain = m["result"] as? String ?? "?"
                case 2: facts.genesis = (m["result"] as? String ?? "").replacingOccurrences(of: "0x", with: "")
                case 3:
                    guard let head = m["result"] as? String else { throw Failure("the node gave no finalized head") }
                    try await call(4, "chain_getHeader", [head])
                default:
                    guard let header = m["result"] as? [String: Any], let number = header["number"] as? String,
                          let height = Int(number.replacingOccurrences(of: "0x", with: ""), radix: 16) else {
                        throw Failure("the node's header has no height")
                    }
                    facts.height = height
                }
            }
            return facts
        }
        return "\(facts.chain); \(try sameGenesis(facts.genesis, genesis)); finalized height \(int(facts.height))"
    }
}
