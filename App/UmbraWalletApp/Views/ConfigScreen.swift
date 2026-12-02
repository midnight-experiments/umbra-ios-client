// The Config screen, dark: as the web wallet's Config tab (`configTab` in `src/ui/main.ts`), in its order: the three
// addresses first, each with Test (the address as typed, saved or not), the UmbraDB server's with the two Preprod servers
// a tap puts in its field (the public one, the default, and this Mac's); the network and the genesis expected; the
// start date, the padding of the PIR calls, keeping synced data, the following of new heights and its interval; Save
// Changes (and Sync, with a wallet open) and Restore Default Settings, each on a row of its own; and for an open wallet,
// Logout, which deletes its key and everything synced for it after a confirmation that its words open it again.
//
// What is typed is kept while the screen is left, and applied only by Save Changes. The scan of the commitments file is chosen
// here, as the web wallet's choice between WebGPU and the CPU's threads: Metal (the CPU's cores without it) or the CPU.

import SwiftUI
import UmbraWallet

struct ConfigScreen: View {
    @EnvironmentObject var model: AppModel
    /// Whether Logout's confirmation shows.
    @State private var confirmingLogout = false

    var body: some View {
        Form {
            addresses
            network
            sync
            actions
            if let s = model.state { thisWallet(s) }
        }
        .scrollContentBackground(.hidden)
        .background(Brand.black.ignoresSafeArea())
        .scrollDismissesKeyboard(.interactively)
        .alert("Log out of this wallet?", isPresented: $confirmingLogout) {
            Button("Logout", role: .destructive) { Task { await model.logout() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its key and everything synced for it are deleted from this device. To open it again you need its words (or its "
                 + "Zswap seed): without them, this wallet cannot be opened.")
        }
    }

    // MARK: - the addresses

    private var addresses: some View {
        Section {
            preprodServers
            address(.server, "UmbraDB server (base URL)", text: $model.draft.server,
                    hint: "The private-sync server the wallet syncs from. On the simulator, 127.0.0.1 is this Mac.")
            address(.prover, "Proof server (base URL)", text: $model.draft.prover,
                    hint: "Not used: this version of the app does not send, so only Test reaches this address. A transfer's proofs are made from "
                        + "the coins' secret keys, so a proof server must be your own. Empty: none.")
            address(.node, "Node (WebSocket URL)", text: $model.draft.node,
                    hint: "Where a transfer would be submitted, and a second reading of the root it states; this version submits nothing, so "
                        + "only Test reaches it. Empty: no node.")
        } header: {
            header("Addresses")
        }
    }

    /// The Preprod servers, one tap each: the address goes in the UmbraDB server's field (and the network to Preprod);
    /// Save applies it. The one whose address is in the field is shown chosen; an address typed is neither.
    private var preprodServers: some View {
        let chosen = model.draftServerChoice
        return VStack(alignment: .leading, spacing: 8) {
            Text("Preprod servers").font(.subheadline.weight(.medium))
            HStack {
                ForEach(serverChoices) { choice in
                    let isChosen = chosen?.key == choice.key
                    Button { model.pickServer(choice) } label: {
                        Text(choice.label).frame(maxWidth: .infinity)
                    }
                    .modifier(ChoiceStyle(chosen: isChosen))
                    .disabled(choice.server.isEmpty)
                    .accessibilityIdentifier("servers-\(choice.key)")
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
            Text(chosen?.text ?? "The address typed below, neither of the two.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("servers-text")
        }
        .padding(.vertical, 4)
    }

    private func address(_ which: UrlKey, _ label: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline.weight(.medium))
            HStack {
                TextField(which == .node ? "ws://…" : "http://…", text: text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.callout.monospaced())
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("address-\(which.rawValue)")
                Button("Test") { Task { await model.test(which) } }
                    .buttonStyle(.bordered)
                    .disabled(model.tests[which]?.outcome == .running)
                    .accessibilityIdentifier("test-\(which.rawValue)")
            }
            if let t = model.tests[which] {
                Text(t.text)
                    .font(.footnote)
                    .foregroundStyle(t.outcome == .ok ? Color(red: 0.37, green: 0.84, blue: 0.6) : t.outcome == .failed ? Color(red: 0.95, green: 0.49, blue: 0.51) : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("test-result-\(which.rawValue)")
            }
            Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    // MARK: - the network

    private var network: some View {
        Section {
            Picker("Network", selection: Binding(get: { model.draft.network }, set: { model.pickNetwork($0) })) {
                ForEach(networks, id: \.key) { n in Text(n.label).tag(n.key) }
            }
            .accessibilityIdentifier("network-picker")
            VStack(alignment: .leading, spacing: 6) {
                Text("Genesis expected (empty takes the server's)").font(.subheadline.weight(.medium))
                // One line that scrolls: a field that wraps a hash hyphenates it where it breaks.
                TextField("64 hex digits", text: $model.draft.genesis)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption.monospaced())
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("genesis")
            }
            .padding(.vertical, 4)
        } header: {
            header("Network")
        }
    }

    // MARK: - the sync

    private var startDateBinding: Binding<Date> {
        Binding(get: {
            dayFormatter.date(from: model.draft.startDate) ?? Date()
        }, set: { model.draft.startDate = dayFormatter.string(from: $0) })
    }

    private var sync: some View {
        Section {
            Toggle(isOn: Binding(get: { !model.draft.startDate.isEmpty }, set: { on in
                model.draft.startDate = on ? dayFormatter.string(from: Date()) : ""
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wallet's start date")
                    Text("Off reads every file from its start").font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("start-date-switch")
            if !model.draft.startDate.isEmpty {
                DatePicker("Start date (UTC)", selection: startDateBinding, in: ...Date(), displayedComponents: .date)
                    .environment(\.timeZone, TimeZone(identifier: "UTC")!)
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker("Scan of the commitments file", selection: $model.draft.scanner) {
                    ForEach(scannerTexts, id: \.key) { s in Text(s.label).tag(s.key) }
                }
                .accessibilityIdentifier("scanner-picker")
                Text(scannerTexts.first { $0.key == model.draft.scanner }?.text ?? "").font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("scanner-text")
            }
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 6) {
                Picker("Padding of the PIR calls", selection: $model.draft.padding) {
                    ForEach(paddingTexts, id: \.padding) { p in Text(p.padding.rawValue).tag(p.padding.rawValue) }
                }
                .accessibilityIdentifier("padding-picker")
                Text(paddingTexts.first { $0.padding.rawValue == model.draft.padding }?.text ?? "").font(.footnote)
                Text("A call's requests to a table are the wallet's rows, then dummies up to this count. The server sees the count, never which rows. "
                     + "Fewer dummies upload less and show more of how many rows the wallet reads.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            Toggle(isOn: $model.draft.persist) {
                Text("Keep what is synced on this device (never the key), so the next sync reads only what is new")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("persist-switch")
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Follow new heights", isOn: $model.draft.follow)
                    .accessibilityIdentifier("follow-switch")
                Stepper(value: $model.draft.every, in: 0...1000) {
                    Text(model.draft.every == 0 ? "No sync on a schedule (0)" : model.draft.every == 1 ? "A sync at every new height (1)"
                        : "A sync every \(int(model.draft.every)) heights")
                }
                .disabled(!model.draft.follow)
                Text("0, the default: no schedule. A sync, which reads the manifests and the masks and makes the PIR calls, runs when you ask: "
                     + "opening the wallet, Incremental Sync, Sync now. Between syncs new heights arrive on the WebSocket, and a coin the scan finds "
                     + "shows as incoming. A number above 0 also syncs every that many heights, whatever they brought. The WebSocket closes when the "
                     + "app leaves the foreground and opens again on return; after a minute away the wallet reads the files' tails first.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        } header: {
            header("Sync")
        }
    }

    // MARK: - Save Changes, Restore Default Settings

    /// The two buttons, each on a row of its own and as wide as it.
    private var actions: some View {
        Section {
            Button { Task { await model.applyConfig() } } label: {
                Text(model.state != nil ? "Save Changes and Sync" : "Save Changes").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.running)
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("save-config")
            Button { model.restoreDefaults() } label: {
                Text("Restore Default Settings").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(model.running)
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("defaults")
            if model.running {
                Text(model.busy).font(.footnote)
            } else if !model.error.isEmpty {
                Message(text: model.error, place: "config")
            } else if !model.notice.isEmpty {
                Message(text: model.notice, bad: false, place: "config")
            }
        }
    }

    // MARK: - this wallet

    private func thisWallet(_ s: WalletState) -> some View {
        Section {
            Pair(name: "Wallet", value: s.view.walletId, mono: true)
            Pair(name: "Server", value: s.view.server, mono: true, long: true)
            Pair(name: "Genesis", value: s.view.genesis ?? "not read yet", mono: true, long: true)
            Button("Logout", role: .destructive) { confirmingLogout = true }
                .disabled(model.running)
                .accessibilityIdentifier("logout")
            Text("Logout closes this wallet and deletes from this device its key, kept in the Keychain, and everything synced for it, from "
                 + "every server; the first screen returns, and the settings above stay. Opening the wallet again takes its words, and its "
                 + "first sync reads everything again.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } header: {
            header("This wallet")
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.headline).textCase(nil).foregroundStyle(.primary)
    }
}

/// A choice's button: filled when it is the one chosen, outlined otherwise.
private struct ChoiceStyle: ViewModifier {
    let chosen: Bool

    func body(content: Content) -> some View {
        if chosen {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// A day as `YYYY-MM-DD`, in UTC.
let dayFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd"
    return f
}()
