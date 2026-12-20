// Config → dApps (spec 00099, Part 4): the dApp addresses the user added, kept in the app's user defaults (public
// addresses, nothing secret), and the dApp open in the modal, one at a time. An address is added only as `https`, or as
// plain `http` for a local one (`dappAddressProblem`). Tapping one opens it in the modal (`DappModal`), a session of its
// own (`DappSession`); closing the modal ends the session, and so do a logout, another wallet and another network.
//
// In Debug builds `-UmbraUITestDapp <address>` adds an address at launch, for the UI tests, and `-UmbraUITestReset`
// empties the list.

import Foundation
import SwiftUI
import UmbraWallet

@MainActor
final class ConnectorModel: ObservableObject {
    @Published private(set) var dapps: [String]
    /// The dApp open in the modal.
    @Published var session: DappSession?
    private weak var app: AppModel?
    private weak var prover: ProverModel?
    private weak var transfer: TransferModel?
    private static let key = "umbra-dapps"

    init() {
        var kept = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UmbraUITestReset") { kept = [] }
        if let i = arguments.firstIndex(of: "-UmbraUITestDapp"), i + 1 < arguments.count, dappAddressProblem(arguments[i + 1]) == nil,
           !kept.contains(arguments[i + 1]) {
            kept.append(arguments[i + 1])
        }
        UserDefaults.standard.set(kept, forKey: Self.key)
        #endif
        dapps = kept
    }

    func attach(app: AppModel, prover: ProverModel, transfer: TransferModel) {
        self.app = app
        self.prover = prover
        self.transfer = transfer
    }

    /// Adds an address; returns why it cannot be added, or nil.
    func add(_ text: String) -> String? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = dappAddressProblem(address) { return problem }
        if dapps.contains(address) { return "this address is in the list already" }
        dapps.append(address)
        UserDefaults.standard.set(dapps, forKey: Self.key)
        return nil
    }

    func delete(_ address: String) {
        dapps.removeAll { $0 == address }
        UserDefaults.standard.set(dapps, forKey: Self.key)
    }

    /// Opens a listed address in the modal.
    func open(_ address: String) {
        guard session == nil, dappAddressProblem(address) == nil, let url = URL(string: address), let app, let prover, let transfer else { return }
        let opened = DappSession(address: url)
        opened.attach(app: app, prover: prover, transfer: transfer)
        session = opened
    }

    /// The modal's Close: the session ends, as a navigation of the main frame ends a document.
    func close() {
        session?.end("the wallet's page for this dApp was closed: open it again and connect")
        session = nil
    }

    /// The wallet was logged out, another opened, or the network or server changed: the session ends.
    func walletChanged() {
        guard let session else { return }
        session.end("the wallet was logged out, or another wallet or network was opened: connect again")
        self.session = nil
    }
}
