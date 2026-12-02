// UmbraDB PIR Wallet for iOS: the web wallet's screens over the Swift wallet (`UmbraWallet`), which syncs shielded
// tokens and Dust from an UmbraDB server by private information retrieval, and sends them with proofs made on the device.
// The app's model owns the wallet; the Keychain keeps its secret; what a sync reads is kept in Application Support. The
// prover's model holds the one prover; the transfer's model runs the Send sheet's steps over both.

import SwiftUI

@main
struct UmbraWalletApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var prover = ProverModel()
    @StateObject private var transfer = TransferModel()

    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(model).environmentObject(prover).environmentObject(transfer)
                .onAppear { transfer.attach(app: model, prover: prover) }
        }
    }
}
