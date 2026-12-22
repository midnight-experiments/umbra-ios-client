// The Send form's checks and the figures that need no proof: the coins or unshielded outputs a transfer could spend now,
// the ones it would spend for an amount and the change back to the wallet. Ported from the web wallet's `readSendForm`
// and `sendChoices` (`src/ui/main.ts`) and `spendable` (`src/send/shielded.ts`); the coins it would spend are
// `UmbraWallet`'s `chooseCoins`, the outputs `chooseOutputs`: the choices the transfer itself makes (`transferInputs`,
// and the Rust library's `draftUnshieldedTransfer`). Nothing here proves or submits: Send now, after the review, does
// (`TransferModel`).
//
// A transfer has a kind: shielded coins, or unshielded outputs (NIGHT and other unshielded tokens). The form's token
// choice carries it, as the web wallet's: a shielded token by its type, an unshielded one by `u:` and its type, since
// the two kinds of token type are different sets and a value of one could be a value of the other. The unshielded
// tokens are offered only while the wallet reads them (the Wallet screen's switch, which Send never turns on).

import Foundation
import UmbraWallet

/// What a transfer sends.
enum SendKind: Equatable {
    case shielded, unshielded
}

/// The prefix of an unshielded token's choice in the form.
let unshieldedChoice = "u:"

/// A choice of the form: its kind and its token type (hex).
func choiceOf(_ value: String) -> (kind: SendKind, type: String) {
    value.hasPrefix(unshieldedChoice) ? (.unshielded, String(value.dropFirst(unshieldedChoice.count))) : (.shielded, value)
}

/// A choice's token: an unshielded token's symbol and decimals for an unshielded choice, a shielded token's otherwise.
func choiceToken(_ value: String) -> (symbol: String, decimals: Int) {
    let c = choiceOf(value)
    return c.kind == .unshielded ? unshieldedTokenOf(c.type) : tokenOf(c.type)
}

/// The coins of `type` a transfer can spend: unspent, and not in a transfer already sent. A coin whose path waits for a
/// sync is among them: the transfer syncs the coins it chooses before its draft (step Paths, Decision 8 of spec 00105).
func spendableCoins(_ view: WalletView, type: String) -> [CoinView] {
    view.coins.filter { $0.type == type && !$0.spent && $0.sentIn == nil }
}

/// The outputs of `type` an unshielded transfer can spend now: unspent, and not in a transfer already sent.
func spendableOutputs(_ view: WalletView, type: String) -> [UnshieldedOutputView] {
    (view.unshielded?.outputs ?? []).filter { $0.type == type && !$0.spent && $0.sentIn == nil }
}

func sumValues(_ coins: [CoinView]) -> String {
    coins.reduce("0") { addDecimal($0, $1.value) }
}

func sumValues(_ outputs: [UnshieldedOutputView]) -> String {
    outputs.reduce("0") { addDecimal($0, $1.value) }
}

/// What the wallet can send now of a choice, in base units.
func availableOf(_ view: WalletView, choice: String) -> String {
    let c = choiceOf(choice)
    return c.kind == .unshielded ? sumValues(spendableOutputs(view, type: c.type)) : sumValues(spendableCoins(view, type: c.type))
}

/// The form's token choices: the shielded tokens with an unspent coin, then the unshielded ones with an unspent output,
/// each in the order held.
func sendChoices(_ view: WalletView) -> [String] {
    var choices: [String] = []
    for c in view.coins where !c.spent && !choices.contains(c.type) { choices.append(c.type) }
    for o in view.unshielded?.outputs ?? [] where !o.spent && !choices.contains(unshieldedChoice + o.type) {
        choices.append(unshieldedChoice + o.type)
    }
    return choices
}

/// A transfer the form asks for, with its figures: what the review shows.
struct SendReview: Equatable {
    let kind: SendKind
    let type: String
    /// Base units.
    let amount: String
    let to: String
    /// The coins a shielded transfer would spend; none for an unshielded one.
    let inputs: [(position: Int, value: String)]
    /// The outputs an unshielded transfer would spend; none for a shielded one.
    let outputs: [(intentHash: String, outputNo: Int, value: String)]
    /// Base units back to the wallet; nil when the coins or outputs hold the amount exactly.
    let change: String?
    /// The height whose root a shielded transfer's paths lead to; for an unshielded transfer, the height its outputs are
    /// synced to.
    let rootHeight: Int

    static func == (a: SendReview, b: SendReview) -> Bool {
        a.kind == b.kind && a.type == b.type && a.amount == b.amount && a.to == b.to && a.change == b.change && a.rootHeight == b.rootHeight
            && a.inputs.map(\.position) == b.inputs.map(\.position)
            && a.outputs.map { "\($0.intentHash)/\($0.outputNo)" } == b.outputs.map { "\($0.intentHash)/\($0.outputNo)" }
    }

    /// The token's symbol and decimals, of the transfer's kind.
    var token: (symbol: String, decimals: Int) { kind == .unshielded ? unshieldedTokenOf(type) : tokenOf(type) }
}

/// Checks the form and says what is wrong with it, or returns the review of the transfer it asks for. `choice` is the
/// form's token choice (`sendChoices`).
func reviewSendForm(_ view: WalletView, type choice: String, address: String, amountText: String) -> Result<SendReview, SendProblem> {
    let (kind, type) = choiceOf(choice)
    if kind == .unshielded { return reviewUnshielded(view, type: type, address: address, amountText: amountText) }
    let t = tokenOf(type)
    let to = address.trimmingCharacters(in: .whitespacesAndNewlines)
    if to.isEmpty { return .failure(SendProblem("Give the address to send to.")) }
    if let problem = shieldedAddressProblem(to, network: view.network) { return .failure(SendProblem(problem)) }
    if to == view.addresses.shielded { return .failure(SendProblem("That is this wallet's own address.")) }
    guard let amount = parseUnits(amountText, t.decimals), amount != "0" else {
        return .failure(SendProblem("Give an amount of \(t.symbol)\(t.decimals > 0 ? ", with at most \(t.decimals) decimals" : ", a whole number of base units")."))
    }
    let coins = spendableCoins(view, type: type)
    let available = sumValues(coins)
    if compareDecimal(amount, available) > 0 {
        let balance = view.balances.first { $0.type == type }?.value ?? "0"
        let rest = compareDecimal(available, balance) < 0 ? " (the rest is in a transfer sent and not seen yet)" : ""
        return .failure(SendProblem("The wallet can send \(units(available, t.decimals)) \(t.symbol) now\(rest)."))
    }
    // No proof server is asked for (the web wallet's form asks for one here): the proofs are made on this device.
    if view.dust == nil { return .failure(SendProblem("This wallet has no Dust key: it cannot pay a fee.")) }
    // The library's choice, the one the transfer makes: the smallest coin that holds the amount, or the largest first.
    guard let chosen = try? chooseCoins(coins, amount: amount) else {
        return .failure(SendProblem("The coins that can be spent now hold less than the amount."))
    }
    let total = sumValues(chosen)
    let change = compareDecimal(total, amount) > 0 ? subtractDecimal(total, amount) : nil
    return .success(SendReview(kind: .shielded, type: type, amount: amount, to: to, inputs: chosen.map { ($0.position, $0.value) }, outputs: [],
                               change: change, rootHeight: view.shieldedHeight ?? 0))
}

/// The form's checks for an unshielded token, in the web wallet's order. The outputs a transfer already sent spends,
/// until the wallet sees them spent, are not offered: a second transfer cannot spend them too.
private func reviewUnshielded(_ view: WalletView, type: String, address: String, amountText: String) -> Result<SendReview, SendProblem> {
    let t = unshieldedTokenOf(type)
    guard let u = view.unshielded else {
        return .failure(SendProblem("Unshielded tokens are not read: the switch of the Wallet screen's Unshielded tokens section turns their "
            + "reading on. Send does not turn it on."))
    }
    let to = address.trimmingCharacters(in: .whitespacesAndNewlines)
    if to.isEmpty { return .failure(SendProblem("Give the address to send to.")) }
    if let problem = unshieldedAddressProblem(to, network: view.network) { return .failure(SendProblem(problem)) }
    // Bech32m takes an address in capitals as well; the wallet's own is written in small letters.
    if to.lowercased() == view.addresses.unshielded { return .failure(SendProblem("That is this wallet's own address.")) }
    guard let amount = parseUnits(amountText, t.decimals), amount != "0" else {
        return .failure(SendProblem("Give an amount of \(t.symbol)\(t.decimals > 0 ? ", with at most \(t.decimals) decimals" : ", a whole number of base units")."))
    }
    let outputs = spendableOutputs(view, type: type)
    let available = sumValues(outputs)
    if compareDecimal(amount, available) > 0 {
        let balance = u.balances.first { $0.type == type }?.value ?? "0"
        let rest = compareDecimal(available, balance) < 0 ? " (the rest is in a transfer sent and not seen yet)" : ""
        return .failure(SendProblem("The wallet can send \(units(available, t.decimals)) \(t.symbol) now\(rest)."))
    }
    if view.dust == nil { return .failure(SendProblem("This wallet has no Dust key: it cannot pay a fee.")) }
    if u.served == false {
        return .failure(SendProblem("This server does not serve unshielded tokens: the wallet cannot tell which outputs are unspent."))
    }
    // The library's choice, the one the transfer makes: the smallest output that holds the amount, or the largest first.
    guard let chosen = try? chooseOutputs(outputs, amount: amount) else {
        return .failure(SendProblem("The outputs that can be spent now hold less than the amount."))
    }
    let total = sumValues(chosen)
    let change = compareDecimal(total, amount) > 0 ? subtractDecimal(total, amount) : nil
    return .success(SendReview(kind: .unshielded, type: type, amount: amount, to: to, inputs: [],
                               outputs: chosen.map { ($0.intentHash, $0.outputNo, $0.value) }, change: change, rootHeight: u.height ?? 0))
}

struct SendProblem: Error, Equatable {
    let text: String
    init(_ text: String) { self.text = text }
}
