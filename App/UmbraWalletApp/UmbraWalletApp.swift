// UmbraDB PIR Wallet for iOS: the web wallet's screens over the Swift wallet (`UmbraWallet`), which syncs shielded
// tokens and Dust from an UmbraDB server by private information retrieval. The app's model owns the wallet; the
// Keychain keeps its secret; what a sync reads is kept in Application Support.

import SwiftUI

@main
struct UmbraWalletApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var prover = ProverModel()

    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(model).environmentObject(prover)
        }
    }
}
