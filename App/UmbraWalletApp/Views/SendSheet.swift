// The Send sheet: the web wallet's form (`sendSheet` in `src/ui/main.ts`): the token with what can be sent now, the
// shielded address to send to, the amount with Max, and Review, which checks them. The review shows the figures that
// need no proof: the amount, where it goes, the coins the transfer would spend (each one an input) and the change
// back to the wallet. Send now cannot be pressed, and the sheet says why: sending is phase 8 of the plan; nothing is
// proved or submitted.

import SwiftUI
import UmbraWallet

struct SendSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let view = model.view {
                    if model.send.reviewing, let review = model.send.review {
                        reviewForm(review, view: view)
                    } else {
                        form(view)
                    }
                }
            }
            .navigationTitle(model.send.reviewing ? "Review" : "Send")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
    }

    /// The token types the wallet holds unspent coins of, in the order the coins are held.
    private func types(_ view: WalletView) -> [String] {
        view.coins.filter { !$0.spent }.reduce(into: [String]()) { if !$0.contains($1.type) { $0.append($1.type) } }
    }

    @ViewBuilder
    private func form(_ view: WalletView) -> some View {
        let types = types(view)
        if types.isEmpty {
            List { Text("This wallet holds no shielded token to send.").foregroundStyle(.secondary) }
        } else {
            Form {
                Section {
                    Picker("Token", selection: Binding(get: { types.contains(model.send.type) ? model.send.type : types[0] },
                                                       set: { model.send.type = $0 })) {
                        ForEach(types, id: \.self) { type in
                            let t = tokenOf(type)
                            Text("\(t.symbol): \(units(sumValues(spendableCoins(view, type: type)), t.decimals)) available").tag(type)
                        }
                    }
                    .accessibilityIdentifier("send-token")
                }
                Section {
                    // One line that scrolls: a field that wraps an address hyphenates it where it breaks.
                    TextField("mn_shield-addr_\(view.network)1…", text: $model.send.address)
                        .font(.callout.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("send-address")
                } header: {
                    Text("To (a shielded address)")
                }
                Section {
                    HStack {
                        TextField("0", text: $model.send.amount)
                            .keyboardType(.decimalPad)
                            .font(.title3.monospacedDigit())
                            .accessibilityIdentifier("send-amount")
                        Button("Max") { model.sendMax() }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("send-max")
                    }
                } header: {
                    Text("Amount")
                }
                Section {
                    Button {
                        model.reviewSend()
                    } label: {
                        Text("Review").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("send-review")
                    Text("Review checks the transfer and shows the coins it would spend. Nothing is sent.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !model.send.problem.isEmpty {
                        Text(model.send.problem)
                            .font(.callout)
                            .foregroundStyle(Color(red: 0.75, green: 0.2, blue: 0.23))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("send-problem")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                if !types.contains(model.send.type) { model.send.type = types[0] }
            }
        }
    }

    private func reviewForm(_ review: SendReview, view: WalletView) -> some View {
        let t = tokenOf(review.type)
        return Form {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(units(review.amount, t.decimals)).font(.system(size: 34, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text(t.symbol).font(.title3)
                }
                .accessibilityIdentifier("review-amount")
                Pair(name: "To", value: shortAddress(review.to), mono: true)
                Pair(name: "Coins spent", value: "\(plural(review.inputs.count, "coin")) of \(units(review.inputs.reduce("0") { addDecimal($0, $1.value) }, t.decimals))",
                     valueID: "review-coins")
                Pair(name: "Change back to this wallet", value: review.change.map { units($0, t.decimals) } ?? "none", valueID: "review-change")
                Pair(name: "Root stated", value: "of height \(int(review.rootHeight))")
            }
            Section {
                ForEach(review.inputs, id: \.position) { input in
                    Pair(name: "Coin at position \(int(input.position))", value: units(input.value, t.decimals))
                }
            } header: {
                Text("The coins it would spend")
            }
            Section {
                Button {
                } label: {
                    Text("Send now").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(true)
                .accessibilityIdentifier("send-now")
                Text(sendNotBuilt)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("send-not-built")
                Button("Back to the form") { model.cancelReview() }
                    .accessibilityIdentifier("send-back")
            }
        }
    }
}
