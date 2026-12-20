// One opening of a dApp in the modal (spec 00099, Part 4): the bridge between its page and the wallet, and the DApp
// Connector API's methods, as the web wallet's connector answers them (`src/connector/service.ts`, `umbra-web-client`):
// the same method signatures, refusals and approvals.
//
// - **The bridge**: the injected script (`ConnectorScript`) calls through the message handler `umbraConnector`, with a
//   reply. A hello gives the main frame's document its token (`ConnectorGate`); every call names it and is refused from
//   a frame, from another origin, from an earlier document, or once the session ended.
// - **What a call belongs to**: one document, its origin, the wallet open when it connected and its network. A
//   navigation of the main frame ends the document's calls, approvals, handles and connection; closing the modal, a
//   logout, another wallet or another network ends the session. Work under way is dropped: its reply is answered
//   `Disconnected` at once, its approval refused, its proof's result discarded, and nothing is held or returned after.
// - **Approvals**: native, one at a time (`ApprovalQueue`), each naming the page's origin; a refusal answers `Rejected`.
//   The calls that build a transaction (`makeTransfer`, `balanceUnsealedTransaction`) run one at a time, from their
//   draft to the transaction handed back, and not while the Send sheet sends a transfer.
//
// The transactions, the circuits and the asks to the page are in `DappTransactions.swift` and `DappCircuits.swift`.

import Foundation
import PsClient
import SwiftUI
import UmbraClient
import UmbraWallet
import WebKit

/// A connection of the page: the network and the wallet it was made with, and the transactions it was given.
struct DappConnection {
    let id: Int
    let network: String
    let walletId: String
    /// The transactions this connection's calls returned, by their bytes: `submitTransaction` sends these without an
    /// approval.
    var returned: Set<Data> = []
}

@MainActor
final class DappSession: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    /// The address the user opened.
    let address: URL
    /// The page's address now, for the modal's bar.
    @Published private(set) var shown: String
    @Published private(set) var ended = false
    let approvals = ApprovalQueue()
    let gate = ConnectorGate()

    weak var app: AppModel?
    weak var prover: ProverModel?
    weak var transfer: TransferModel?
    weak var webView: WKWebView?

    // The document's state: reset by a navigation of the main frame.
    var connection: DappConnection?
    private var nextConnection = 1
    /// The replies waiting, by call: answered once, `Disconnected` when the document or the session ends first.
    private var replies: [UUID: Reply] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    /// Proving providers this document got, each standing for a key material provider of the page.
    var providers: [String: String] = [:]
    var nextProvider = 1
    /// The page's key material, by "proving provider / key location / piece", for this document alone.
    var material: [String: Data] = [:]
    var materialAsked: [String: Task<Data, Error>] = [:]
    var circuitsOutstanding = 0
    /// The prover's requests of this document, cancelled when it ends.
    var proving: Set<UUID> = []
    /// One transaction-building call at a time.
    let building = TurnLock()
    /// One ask for the page's key material at a time, so that what crosses stays within the room the limits leave.
    let asking = TurnLock()
    /// One download or read of a circuit's parameters at a time, across sessions.
    static let parametersTurn = TurnLock()
    /// Counts the documents: a result of an earlier one is dropped.
    private(set) var epoch = 0
    /// This document's life, as work queued on the wallet reads it.
    private(set) var life = DocumentLife()

    init(address: URL) {
        self.address = address
        shown = address.absoluteString
    }

    func attach(app: AppModel, prover: ProverModel, transfer: TransferModel) {
        self.app = app
        self.prover = prover
        self.transfer = transfer
    }

    typealias Reply = @MainActor (Any?, String?) -> Void

    /// A navigation of the main frame starts.
    func navigationStarted(_ navigation: AnyHashable) {
        gate.navigationStarted(navigation)
    }

    /// A navigation committed or failed: when the document answered until now is gone, its calls, approvals, handles
    /// and connection end.
    func navigationEnded(_ navigation: AnyHashable, committed: Bool) {
        if gate.navigationEnded(navigation, committed: committed) { resetDocument(Self.moved) }
    }

    static let moved = "the page loaded again or moved while the call waited: connect again"

    /// The session ends for good: the modal closed, the wallet logged out or another opened, or the network changed.
    func end(_ reason: String) {
        guard !ended else { return }
        gate.end(reason)
        resetDocument(reason)
        ended = true
    }

    private func resetDocument(_ reason: String) {
        epoch += 1
        life.end()
        life = DocumentLife()
        let error = ConnectorError(.disconnected, reason)
        approvals.clear(error)
        for task in tasks.values { task.cancel() }
        tasks = [:]
        let waiting = replies
        replies = [:]
        for reply in waiting.values { reply(connectorReply(.failure(error)), nil) }
        for id in proving { prover?.cancel(id) }
        proving = []
        for task in materialAsked.values { task.cancel() }
        materialAsked = [:]
        connection = nil
        providers = [:]
        material = [:]
        circuitsOutstanding = 0
        let moved = ConnectorError(.disconnected, Self.moved)
        building.reset(moved)
        asking.reset(moved)
    }

    func showAddress(_ url: URL?) {
        shown = url?.absoluteString ?? shown
    }

    // MARK: - the bridge

    /// A script message: the hello, or a call.
    func received(_ message: WKScriptMessage, reply: @escaping Reply) {
        let origin = message.frameInfo.securityOrigin
        let page = pageOrigin(scheme: origin.protocol, host: origin.host, port: origin.port)
        let isMain = message.frameInfo.isMainFrame
        if let body = message.body as? [String: Any], body["hello"] != nil {
            do {
                let said = try gate.hello(origin: page, isMainFrame: isMain)
                // A later hello is a new document: the one before it ended.
                if said.replaced { resetDocument(Self.moved) }
                reply(connectorReply(.success(.string(said.token))), nil)
            } catch {
                reply(connectorReply(.failure(connectorError(error))), nil)
            }
            return
        }
        let call: ConnectorCall
        let document: ConnectorDocument
        do {
            call = try ConnectorCall.read(message.body)
            document = try gate.admit(token: call.token, origin: page, isMainFrame: isMain)
        } catch {
            reply(connectorReply(.failure(connectorError(error))), nil)
            return
        }
        let id = UUID()
        replies[id] = reply
        let mine = epoch
        tasks[id] = Task { [weak self] in
            let result: Result<PageValue, ConnectorError>
            do {
                guard let self else { return }
                result = .success(try await self.handle(call, document))
            } catch {
                result = .failure(connectorError(error))
            }
            guard let self, self.epoch == mine else { return }
            self.tasks[id] = nil
            if let waiting = self.replies.removeValue(forKey: id) { waiting(connectorReply(result), nil) }
        }
    }

    /// Whether a call of document `epoch` may still act: its document is the page's, and its task was not cancelled.
    func stillCurrent(_ mine: Int) throws {
        if Task.isCancelled || mine != epoch || ended {
            throw ConnectorError(.disconnected, gate.ended ?? Self.moved)
        }
    }

    /// `stillCurrent`, and the connection's wallet still the one open on its network: right before a submission.
    func stillAllowed(_ mine: Int, _ connection: DappConnection) throws {
        try stillCurrent(mine)
        try checkWallet(connection)
    }

    // MARK: - the methods

    private func handle(_ call: ConnectorCall, _ document: ConnectorDocument) async throws -> PageValue {
        switch call.method {
        case "connect": return try await connect(call, document)
        case "getConnectionStatus":
            guard let connection else { return .object(["status": .string("disconnected")]) }
            return .object(["status": .string("connected"), "networkId": .string(connection.network)])
        case "hintUsage":
            // Approvals are asked per call, whatever the page hints.
            return .undefined
        default:
            if ConnectorAPI.notImplemented.contains(call.method) {
                throw ConnectorError(.invalidRequest, ConnectorAPI.notImplementedReason(call.method))
            }
            guard let connection else { throw ConnectorError(.disconnected, "the wallet is not connected to this page: call connect first") }
            try checkWallet(connection)
            switch call.method {
            case "getConfiguration": return try configuration(connection)
            case "getShieldedAddresses": return try await shieldedAddresses()
            case "getUnshieldedAddress":
                guard let unshielded = try await view().addresses.unshielded else {
                    throw ConnectorError(.internalError, "the wallet was opened from a Zswap seed: it has no unshielded key")
                }
                return .object(["unshieldedAddress": .string(unshielded)])
            case "getDustAddress":
                guard let dust = try await view().addresses.dust else {
                    throw ConnectorError(.internalError, "the wallet was opened from a Zswap seed: it has no Dust key")
                }
                return .object(["dustAddress": .string(dust)])
            case "getShieldedBalances":
                let v = try await syncedView()
                return .object(Dictionary(v.balances.map { ($0.type, PageValue.bigint($0.value)) }, uniquingKeysWith: { a, _ in a }))
            case "getDustBalance": return try await dustBalance()
            case "submitTransaction": return try await submitTransaction(call, document, connection)
            case "makeTransfer": return try await makeTransfer(call, document, connection)
            case "balanceUnsealedTransaction": return try await balanceUnsealedTransaction(call, document, connection)
            case "getProvingProvider": return try getProvingProvider(call)
            case "check": return try await check(call, connection)
            case "prove": return try await prove(call, connection)
            default: throw ConnectorError(.invalidRequest, ConnectorAPI.notImplementedReason(call.method))
            }
        }
    }

    /// Opens a connection after the user's approval, naming the page's origin and the network. A network other than the
    /// open wallet's is refused before anything is shown; with no wallet open there is nothing to connect to.
    private func connect(_ call: ConnectorCall, _ document: ConnectorDocument) async throws -> PageValue {
        guard case let .string(networkId) = call.arg(0), !networkId.isEmpty else {
            throw ConnectorError(.invalidRequest, "connect takes a network id")
        }
        guard let app, let state = app.state else {
            throw ConnectorError(.internalError, "no wallet is open in the app: open one, then connect")
        }
        let network = state.view.network
        guard networkId == network else {
            throw ConnectorError(.invalidRequest, "the dApp asks for the network \(networkId), and the wallet is set to \(network)")
        }
        let mine = epoch
        try await approve(document, "Connect", [
            "\(document.origin) asks to connect to this wallet on \(network).",
            "It will see the wallet's addresses and balances, and ask again before each transaction.",
        ])
        try stillCurrent(mine)
        // A connection made again keeps the transactions it was returned.
        if connection == nil {
            connection = DappConnection(id: nextConnection, network: network, walletId: state.view.walletId)
            nextConnection += 1
        }
        return .undefined
    }

    /// The approval of `title`, naming the page's origin; a refusal answers `Rejected`.
    func approve(_ document: ConnectorDocument, _ title: String, _ lines: [String]) async throws {
        let approved = try await approvals.ask(ApprovalRequest(origin: document.origin, title: title, lines: lines))
        if !approved { throw ConnectorError(.rejected, "the user refused: \(title.lowercased())") }
    }

    /// The connection's wallet is still the one open, on its network; otherwise the session ends.
    func checkWallet(_ connection: DappConnection) throws {
        guard let state = app?.state, state.view.walletId == connection.walletId, state.view.network == connection.network else {
            let reason = "the wallet was logged out, or another wallet or network was opened, since this connection was made: connect again"
            end(reason)
            throw ConnectorError(.disconnected, reason)
        }
    }

    /// The wallet's view, after the requests before it (a sync under way among them).
    func view() async throws -> WalletView {
        try await state().view
    }

    /// The wallet's view as of its last sync, after the requests before it; `InternalError` when no sync has passed, as
    /// the web wallet's connector answers balances and drafts.
    func syncedView() async throws -> WalletView {
        let state = try await state()
        guard state.synced else {
            throw ConnectorError(.internalError, "the wallet has not synced yet" + (app?.syncFailure.map { ": \(clause($0))" } ?? ""))
        }
        return state.view
    }

    private func state() async throws -> WalletState {
        guard let app else { throw ConnectorError(.disconnected, "the wallet closed") }
        do {
            return try await app.model.inLine { try $0.currentState(version: 0, scanSetup: nil) }
        } catch {
            throw ConnectorError(.internalError, "the wallet could not be read: \(clause(connectorReason(error)))")
        }
    }

    /// The official indexer's GraphQL paths on Config's UmbraDB server, which refuses them plainly; Config's node and
    /// the network. A refusal names the setting, never its value.
    private func configuration(_ connection: DappConnection) throws -> PageValue {
        guard let config = app?.config else { throw ConnectorError(.disconnected, "the wallet closed") }
        func url(_ field: String, _ value: String, _ schemes: [String]) throws -> URLComponents {
            guard value.trimmingCharacters(in: .whitespaces) == value, let u = URLComponents(string: value), let scheme = u.scheme,
                  schemes.contains(scheme), let host = u.host, !host.isEmpty else {
                throw ConnectorError(.internalError, "the wallet's \(field) \(value.isEmpty ? "is not set" : "is not a \(schemes.map { "\($0):" }.joined(separator: " or ")) URL with a host")")
            }
            return u
        }
        let server = try url("UmbraDB server", config.server, ["http", "https"])
        _ = try url("node", config.node, ["ws", "wss", "http", "https"])
        var path = server.path
        while path.hasSuffix("/") { path.removeLast() }
        let host = server.host!.contains(":") ? "[\(server.host!)]" : server.host!
        let base = "\(host)\(server.port.map { ":\($0)" } ?? "")\(path)"
        let secure = server.scheme == "https"
        return .object([
            "indexerUri": .string("\(secure ? "https" : "http")://\(base)/api/v4/graphql"),
            "indexerWsUri": .string("\(secure ? "wss" : "ws")://\(base)/api/v4/graphql"),
            "substrateNodeUri": .string(config.node),
            "networkId": .string(connection.network),
        ])
    }

    /// The shielded address, and its two keys as the wallet SDK writes them in Bech32m.
    private func shieldedAddresses() async throws -> PageValue {
        let v = try await view()
        guard let decoded = Bech32m.decode(v.addresses.shielded), decoded.bytes.count == 64 else {
            throw ConnectorError(.internalError, "the wallet's shielded address does not read as two keys")
        }
        let prefix = { (type: String) in v.network == "mainnet" ? "mn_\(type)" : "mn_\(type)_\(v.network)" }
        return .object([
            "shieldedAddress": .string(v.addresses.shielded),
            "shieldedCoinPublicKey": .string(bech32mEncode(prefix: prefix("shield-cpk"), bytes: Array(decoded.bytes[0..<32]))),
            "shieldedEncryptionPublicKey": .string(bech32mEncode(prefix: prefix("shield-epk"), bytes: Array(decoded.bytes[32..<64]))),
        ])
    }

    /// The Dust balance and its cap: what the Night behind the chains not spent can generate.
    private func dustBalance() async throws -> PageValue {
        let v = try await syncedView()
        guard let dust = v.dust else { throw ConnectorError(.internalError, "the wallet was opened from a Zswap seed: it has no Dust key") }
        return .object(["cap": .bigint(dust.cap), "balance": .bigint(dust.balance)])
    }
}
