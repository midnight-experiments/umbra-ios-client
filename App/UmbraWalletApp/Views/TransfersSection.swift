// Details' "Transfers sent", folded as every section (`FoldingSection`, key `transfers`): the transfers the open wallet
// sent, newest first, as its records keep them (`SentTransfer`, saved with the wallet's data, deleted by Logout). Each
// one: the token and amount, the recipient, the fee, the transaction's hash, the node's verdict (finalized, in block,
// submitted, refused, unknown) with its reason, the height of the block that holds it, the coins it spent or, for an
// unshielded transfer, its outputs, and the change, and what the wallet found since (its coins or outputs seen spent,
// or freed when the chain could no longer take it). A transaction built for a dApp shows the page's origin and the
// verdict "returned" until the page has the wallet submit it; the fee of a dApp's own transaction shows its fee and the
// Dust chains it holds (spec 00099, Part 4; several since spec 00105, F1).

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

    /// The transfer's token: an unshielded token's for an unshielded transfer.
    private func token(_ t: SentTransfer) -> (symbol: String, decimals: Int) {
        t.isUnshielded ? unshieldedTokenOf(t.type) : tokenOf(t.type)
    }

    /// What it spends, in a word: "coins" or "outputs".
    private func spends(_ t: SentTransfer) -> String { t.isUnshielded ? "outputs" : "coins" }

    private func row(_ t: SentTransfer, _ i: Int) -> some View {
        let token = token(t)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(t.isFee ? "Fee of a dApp's transaction" : "\(units(t.amount, token.decimals)) \(token.symbol)\(t.isUnshielded ? " (unshielded)" : "")")
                    .font(.callout.weight(.semibold).monospacedDigit())
                Spacer()
                Badge(text: verdict(t), tone: tone(t))
            }
            if let dapp = t.dapp { Pair(name: "For the dApp", value: dapp, mono: true, long: true) }
            if !t.isFee { Pair(name: "To", value: shortAddress(t.to), mono: true) }
            Pair(name: "Fee", value: "\(dust(t.fee)) DUST")
            Pair(name: "Height", value: t.height.map { int($0) } ?? "none")
            if t.isFee {
                Pair(name: (t.feeChains?.count ?? 0) > 1 ? "Dust chains it holds" : "Dust chain it holds",
                     value: t.feeChains.flatMap { $0.isEmpty ? nil : $0.map(String.init).joined(separator: ", ") } ?? "none")
            } else if t.isUnshielded {
                Pair(name: "Outputs it spends", value: (t.outputs ?? []).map(shortOutput).joined(separator: ", ")
                    + (t.change.map { "; change \(units($0, token.decimals))" } ?? ""))
            } else {
                Pair(name: "Coins it spends", value: t.positions.map { int($0) }.joined(separator: ", ") + (t.change.map { "; change \(units($0, token.decimals))" } ?? ""))
            }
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
        case .returned: return "returned"
        }
    }

    private func tone(_ t: SentTransfer) -> Tone {
        switch t.status {
        case .finalized, .inBlock: return .success
        case .submitted, .unknown, .returned: return .warning
        case .refused: return .danger
        }
    }

    /// An output's name, "intent hash/output number", shortened: "output 1 of 3f2a9c01…".
    private func shortOutput(_ key: String) -> String {
        let parts = key.split(separator: "/")
        guard parts.count == 2 else { return key }
        return "output \(parts[1]) of \(parts[0].prefix(8))…"
    }

    private func settledText(_ t: SentTransfer) -> String? {
        if t.isFee {
            // A fee the Dust its transaction carries pays whole takes no chain of this wallet (spec 00105, Decision 6).
            if (t.feeChains ?? []).isEmpty {
                return t.status == .refused ? nil : "The Dust the transaction carries pays its fee: no Dust chain of this wallet is held."
            }
            let held = (t.feeChains?.count ?? 0) > 1 ? "Dust chains are" : "Dust chain is"
            return t.settled == "expired" ? "Not seen paid before the chain stopped taking it: its \(held) free again."
                : t.status == .refused ? nil : "Its \(held) held until the fee is seen paid or the chain stops taking the transaction."
        }
        if t.status == .returned, t.settled == nil {
            return "Handed back to the dApp unsubmitted: its \(spends(t)) are held until \(t.isUnshielded ? "the wallet" : "a sync") sees them spent "
                + "or the chain stops taking it."
        }
        // Unshielded outputs are seen spent by a read of their routes (at a sync, or by the topic), coins by a sync.
        let seen = t.isUnshielded ? "The wallet" : "A sync"
        switch t.settled {
        case "spent": return "\(seen) saw its \(spends(t)) spent."
        case "expired": return "Not seen spent before the chain stopped taking it: its \(spends(t)) are free again."
        default:
            return t.status == .refused || (t.status == .unknown && t.inBlock == nil)
                ? nil : "Its \(spends(t)) show as sent until \(seen.lowercased()) sees them spent."
        }
    }

    private func summary(_ t: SentTransfer) -> String {
        let token = token(t)
        let spent = t.isUnshielded ? "outputs \((t.outputs ?? []).joined(separator: " "))" : "coins \(t.positions.map(String.init).joined(separator: " "))"
        let what = t.isFee ? "fee of a dApp's transaction, Dust \(t.feeChains.map(chainsText) ?? "chain none")"
            : "\(units(t.amount, token.decimals)) \(token.symbol)\(t.isUnshielded ? " unshielded" : "") to \(t.to)"
        var parts = [what, verdict(t),
                     "fee \(t.fee) specks", "height \(t.height.map(String.init) ?? "none")", spent, "change \(t.change ?? "none")", "hash \(t.hash)"]
        if let s = t.settled { parts.append("settled \(s)") }
        if let d = t.dapp { parts.append("for \(d)") }
        if let e = t.error { parts.append("reason \(e)") }
        return parts.joined(separator: "; ")
    }
}
