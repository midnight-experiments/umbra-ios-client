// The Test buttons of the Config screen: each asks the address as typed, saved or not, whether it answers as what it
// should be, and sends nothing of the wallet. Ported from the web wallet's page (`testServer`, `testProver`,
// `testNode` in `src/ui/main.ts`):
//
// - the UmbraDB server: the ledger parameters, each sync module's manifest with its genesis against the one expected,
//   and a subscription to the topics over its WebSocket, closed once the server takes it;
// - the proof server: its version and whether it takes jobs (nothing is proved);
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

    /// The body of a `GET`, as text.
    private static func getText(_ address: String) async throws -> String {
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
        guard (200..<300).contains(http.statusCode) else { throw Failure("HTTP \(http.statusCode)") }
        return String(decoding: data, as: UTF8.self)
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

    /// The UmbraDB server: the ledger parameters, each sync module's manifest, and a subscription to the topics.
    static func server(_ base: String, genesis: String) async throws -> String {
        let r = root(base)
        let parameters = try json(try await getText("\(r)/core-ledger-parameters/v1/parameters"), "the ledger parameters")
        let shielded = try json(try await getText("\(r)/mod-shielded/manifest"), "mod-shielded")
        let height = (parameters["height"] as? String).flatMap(Int.init) ?? (shielded["height"] as? Int) ?? 0
        var parts = ["height \(int(height))", try sameGenesis(shielded["genesis"] as? String ?? "", genesis), "mod-shielded answers"]
        do {
            _ = try json(try await getText("\(r)/mod-dust/manifest"), "mod-dust")
            parts.append("mod-dust answers")
        } catch {
            parts.append("no mod-dust (\(error))")
        }
        let socketAddress = r.replacingOccurrences(of: "^http", with: "ws", options: .regularExpression)
        do {
            try await withSocket(socketAddress) { socket in
                try await socket.send(.string(#"{"type":"subscribe","topics":["mod-shielded.generations"]}"#))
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
        parts.append("the topics' WebSocket subscribes")
        return parts.joined(separator: "; ")
    }

    /// The proof server: its version and whether it takes jobs. Nothing is proved.
    static func prover(_ base: String) async throws -> String {
        let r = root(base)
        let version = try await getText("\(r)/version").trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.range(of: #"^\d+\.\d+"#, options: .regularExpression) != nil, version.count <= 40 else {
            throw Failure("the address answers, but not as a proof server")
        }
        let ready: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(with: Data(try await getText("\(r)/ready").utf8)) as? [String: Any] else {
                throw Failure("not JSON")
            }
            ready = object
        } catch {
            throw Failure("version \(version), but not ready: \(error)")
        }
        let status = ready["status"] as? String
        let used = (ready["jobsProcessing"] as? Int ?? 0) + (ready["jobsPending"] as? Int ?? 0)
        return "version \(version); \(status == "ok" ? "ready" : "status \(status ?? "undefined")"), \(int(used)) of \(int(ready["jobCapacity"] as? Int ?? 0)) jobs in use"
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
