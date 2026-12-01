// The Send form's checks and the figures that need no proof: the coins a transfer could spend now, the ones it would
// spend for an amount and the change back to the wallet. Ported from the web wallet's `readSendForm` (`src/ui/main.ts`)
// and `spendable` and `chooseCoins` (`src/send/shielded.ts`). Nothing here proves, signs or submits: sending is phase 8
// of the plan, so the review that follows the form shows these figures with Send now disabled.

import Foundation
import UmbraWallet

/// The coins of `type` a transfer can spend now: unspent, not in a transfer already sent, with a path to the root of
/// the last sync.
func spendableCoins(_ view: WalletView, type: String) -> [CoinView] {
    view.coins.filter { $0.type == type && !$0.spent && $0.sentIn == nil && $0.pathHeight != nil && $0.pathHeight == view.shieldedHeight }
}

func sumValues(_ coins: [CoinView]) -> String {
    coins.reduce("0") { addDecimal($0, $1.value) }
}

/// The coins that pay `amount` (base units): the smallest one that holds it, or, when none does, the largest first until
/// they do (each input is one proof). Nil when the coins do not hold it.
func chooseCoins(_ coins: [CoinView], amount: String) -> [CoinView]? {
    let byValue = coins.sorted {
        let c = compareDecimal($0.value, $1.value)
        return c != 0 ? c < 0 : $0.position < $1.position
    }
    if let one = byValue.first(where: { compareDecimal($0.value, amount) >= 0 }) { return [one] }
    var chosen: [CoinView] = []
    var sum = "0"
    for coin in byValue.reversed() {
        chosen.append(coin)
        sum = addDecimal(sum, coin.value)
        if compareDecimal(sum, amount) >= 0 { return chosen }
    }
    return nil
}

/// A transfer the form asks for, with its figures: what the review shows.
struct SendReview: Equatable {
    let type: String
    /// Base units.
    let amount: String
    let to: String
    let inputs: [(position: Int, value: String)]
    /// Base units back to the wallet; nil when the coins hold the amount exactly.
    let change: String?
    let rootHeight: Int

    static func == (a: SendReview, b: SendReview) -> Bool {
        a.type == b.type && a.amount == b.amount && a.to == b.to && a.change == b.change && a.rootHeight == b.rootHeight
            && a.inputs.map(\.position) == b.inputs.map(\.position)
    }
}

/// Checks the form and says what is wrong with it, or returns the review of the transfer it asks for.
func reviewSendForm(_ view: WalletView, type: String, address: String, amountText: String) -> Result<SendReview, SendProblem> {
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
        let rest = compareDecimal(available, balance) < 0 ? " (the rest waits for a sync)" : ""
        return .failure(SendProblem("The wallet can send \(units(available, t.decimals)) \(t.symbol) now\(rest)."))
    }
    // No proof server is asked for (the web wallet's form asks for one here): nothing is proved in this version, and
    // Config has none by default.
    if view.dust == nil { return .failure(SendProblem("This wallet has no Dust key: it cannot pay a fee.")) }
    guard let chosen = chooseCoins(coins, amount: amount) else {
        return .failure(SendProblem("The coins that can be spent now hold less than the amount."))
    }
    let total = sumValues(chosen)
    let change = compareDecimal(total, amount) > 0 ? subtractDecimal(total, amount) : nil
    return .success(SendReview(type: type, amount: amount, to: to, inputs: chosen.map { ($0.position, $0.value) }, change: change,
                               rootHeight: view.shieldedHeight ?? 0))
}

struct SendProblem: Error, Equatable {
    let text: String
    init(_ text: String) { self.text = text }
}

/// Why Send now cannot be pressed in this version.
let sendNotBuilt = "Sending is not built in this version of the app: nothing is proved, signed or submitted. The figures above need no proof."
