// Config → dApps (spec 00099, Part 4): the dApp addresses the user added, an address field with Add, and each address
// a row that opens the dApp in the modal; a row is deleted by swiping it. An address is taken as `https`, or as plain
// `http` for a local one; a refusal says why under the field.

import SwiftUI
import UmbraWallet

struct DappsScreen: View {
    @EnvironmentObject var connector: ConnectorModel
    @EnvironmentObject var model: AppModel
    @State private var typed = ""
    @State private var problem = ""

    var body: some View {
        Form {
            Section {
                TextField("https://dapp.example.org", text: $typed)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.callout.monospaced())
                    .submitLabel(.done)
                    .onSubmit(add)
                    .accessibilityIdentifier("dapp-field")
                Button("Add", action: add)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("dapp-add")
                if !problem.isEmpty {
                    Message(text: "The address cannot be added: \(problem).", place: "dapps")
                }
            } header: {
                Text("Add a dApp").font(.headline).textCase(nil).foregroundStyle(.primary)
            } footer: {
                Text("An https address, or plain http for an address of this device or the local network.")
            }
            Section {
                if connector.dapps.isEmpty {
                    Text("No dApp yet.").foregroundStyle(.secondary).accessibilityIdentifier("dapps-none")
                }
                ForEach(connector.dapps, id: \.self) { address in
                    Button { connector.open(address) } label: {
                        HStack {
                            Text(address).font(.callout.monospaced()).lineLimit(2).truncationMode(.middle)
                            Spacer()
                            Image(systemName: "arrow.up.forward.app").foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("dapp-row-\(address)")
                    .swipeActions {
                        Button("Delete", role: .destructive) { connector.delete(address) }
                    }
                }
            } header: {
                Text("dApps").font(.headline).textCase(nil).foregroundStyle(.primary)
            } footer: {
                Text(model.state == nil
                     ? "A dApp connects to the wallet open in the app: open one first. Each connection and each transaction asks for your approval."
                     : "A dApp sees the wallet's addresses and balances once you approve its connection, and asks again before each transaction.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Brand.black.ignoresSafeArea())
        .navigationTitle("dApps")
    }

    private func add() {
        if let refused = connector.add(typed) {
            problem = refused
        } else {
            problem = ""
            typed = ""
        }
    }
}
