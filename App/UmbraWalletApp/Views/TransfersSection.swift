// Details' "Transfers sent", folded as every section (`FoldingSection`, key `transfers`): the transfers the open wallet
// sent, newest first, as its records keep them (`SentTransfer`, saved with the wallet's data, deleted by Logout). Each
// one: the token and amount, the recipient, the fee, the transaction's hash, the node's verdict (finalized, in block,
// submitted, refused, unknown) with its reason, the height of the block that holds it, the coins it spent and the change,
// and what the syncs since found (its coins seen spent, or freed when the chain could no longer take it).

import SwiftUI
import UmbraWallet

struct TransfersSection: View {
    let sent: [SentTransfer]

    var body: some View {
        FoldingSection(key: "transfers") {
            VStack(alignment: .leading, spacing: 2) {
                Text("Transfers sent")
                Text(sent.isEmpty ? "None yet" : plural(sent.count, "transfer")).font(.subheadline).foregroundStyle(.secondary)
            }
        } content: {
            if sent.isEmpty {
                Text("None yet: a transfer sent from the Send sheet is kept here, with the node's verdict.")
                    .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("transfers-none")
            }
            ForEach(Array(sent.enumerated().reversed()), id: \.element.hash) { i, t in row(t, i) }
        }
    }

    private func row(_ t: SentTransfer, _ i: Int) -> some View {
        let token = tokenOf(t.type)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(units(t.amount, token.decimals)) \(token.symbol)").font(.callout.weight(.semibold).monospacedDigit())
                Spacer()
                Badge(text: verdict(t), tone: tone(t))
            }
            Pair(name: "To", value: shortAddress(t.to), mono: true)
            Pair(name: "Fee", value: "\(dust(t.fee)) DUST")
            Pair(name: "Height", value: t.height.map { int($0) } ?? "none")
            Pair(name: "Coins it spends", value: t.positions.map { int($0) }.joined(separator: ", ") + (t.change.map { "; change \(units($0, token.decimals))" } ?? ""))
            Pair(name: "Sent", value: "\(t.at.prefix(19).replacingOccurrences(of: "T", with: " ")) UTC")
            Pair(name: "Transaction hash", value: t.hash, mono: true, long: true)
            if let settled = settledText(t) {
                Text(settled).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error = t.error {
                Text(error).font(.caption).foregroundStyle(t.status == .refused ? Brand.danger : .secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        // VoiceOver and the UI tests read a transfer as one line.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary(t))
        .accessibilityIdentifier("transfer-sent-\(i)")
    }

    private func verdict(_ t: SentTransfer) -> String {
        switch t.status {
        case .finalized: return "finalized"
        case .inBlock: return "in block"
        case .submitted: return "submitted"
        case .refused: return "refused"
        case .unknown: return "no answer"
        }
    }

    private func tone(_ t: SentTransfer) -> Tone {
        switch t.status {
        case .finalized, .inBlock: return .success
        case .submitted, .unknown: return .warning
        case .refused: return .danger
        }
    }

    private func settledText(_ t: SentTransfer) -> String? {
        switch t.settled {
        case "spent": return "A sync saw its coins spent."
        case "expired": return "Not seen spent before the chain stopped taking it: its coins are free again."
        default:
            return t.status == .refused || (t.status == .unknown && t.inBlock == nil) ? nil : "Its coins show as sent until a sync sees them spent."
        }
    }

    private func summary(_ t: SentTransfer) -> String {
        let token = tokenOf(t.type)
        var parts = ["\(units(t.amount, token.decimals)) \(token.symbol) to \(t.to)", verdict(t), "fee \(t.fee) specks",
                     "height \(t.height.map(String.init) ?? "none")", "coins \(t.positions.map(String.init).joined(separator: " "))",
                     "change \(t.change ?? "none")", "hash \(t.hash)"]
        if let s = t.settled { parts.append("settled \(s)") }
        if let e = t.error { parts.append("reason \(e)") }
        return parts.joined(separator: "; ")
    }
}
