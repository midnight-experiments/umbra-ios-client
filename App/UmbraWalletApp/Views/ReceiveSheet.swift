// The Receive sheet: the wallet's three addresses, each with Copy, in the web wallet's words (`receiveSheet` in
// `src/ui/main.ts`). A wallet opened from a Zswap seed has the shielded address alone.

import SwiftUI
import UmbraWallet

struct ReceiveSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Each kind of asset has an address of its own. Give the sender the one for what is sent.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let a = model.view?.addresses {
                    block("Shielded", "Shielded tokens. What arrives shows here after the next sync.", a.shielded)
                    if let u = a.unshielded {
                        block("Unshielded", "Night and other unshielded tokens. This wallet does not read them yet: what arrives here is not shown.", u)
                    }
                    if let d = a.dust {
                        block("Dust", "The address Night is registered to, for the Dust it generates. Dust itself is not sent from wallet to wallet.", d)
                    }
                }
            }
            .navigationTitle("Receive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func block(_ name: String, _ what: String, _ address: String) -> some View {
        Section {
            Text(what).font(.footnote).foregroundStyle(.secondary)
            BreakingText(text: address)
                .accessibilityIdentifier("address-\(name.lowercased())")
            Button(copied == name ? "Copied" : "Copy") {
                model.copy(address)
                copied = name
            }
            .accessibilityIdentifier("copy-\(name.lowercased())")
        } header: {
            Text(name).font(.headline).textCase(nil).foregroundStyle(.primary)
        }
    }
}
