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
                        block("Unshielded", unshieldedText, u)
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

    /// What the unshielded address is for, and when what arrives shows: only while the wallet reads its unshielded tokens,
    /// from a server that serves them; as its block is committed while the topic keeps the rows current, within about
    /// 10 seconds while the wallet follows without it, at the next sync otherwise.
    private var unshieldedText: String {
        let what = "Night and other unshielded tokens. "
        guard let u = model.view?.unshielded else {
            return what + "This wallet does not read them: what arrives here is not shown until the Wallet screen's Unshielded tokens section "
                + "turns the reading on."
        }
        if u.served == false { return what + "This server does not serve them: what arrives here is not shown." }
        if u.problem != nil { return what + "The last read failed: what arrives here shows once a read passes." }
        guard let following = model.view?.following else { return what + "What arrives shows on the Wallet screen at the next sync." }
        if following.connected && u.topic == .subscribed { return what + "What arrives shows on the Wallet screen as its block is committed." }
        return what + "What arrives shows on the Wallet screen within about 10 seconds of its block."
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
