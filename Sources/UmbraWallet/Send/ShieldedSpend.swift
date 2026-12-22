// The shielded part of a transfer, up to what the Rust library's `draftTransfer` takes: the coins a transfer may spend,
// the ones it spends for an amount, and each one's path to the root of the wallet's last sync. Ported from the web
// wallet's `src/send/shielded.ts` (`spendable`, `chooseCoins`, `coinPath`; `umbra-web-client` 3ba6dfb). The rest of
// that file (`shieldedTransfer`, `inputOf`: the inputs, the payment and the change) is the Rust library's
// `draftTransfer`, which builds them with the ledger crate.
//
// - **A coin's path** comes from what the sync holds, with no request: the last manifest (its root, its `openRoot`, the
//   tree's size), the full groups' roots of `file/paths`, and the coin's group record. It must lead to that manifest's
//   root, or the coin is not spent.
// - Everything here is public: a coin's position, value and path, the root. The coin secret key stays in the Rust
//   library's `WalletKeys`.

import Foundation
import PsClient
import UmbraClient

/// A coin with a position and a value in base units (decimal): what `chooseCoins` reads. The wallet's coins and the
/// screens' coin rows both are.
public protocol ValuedCoin {
    var position: Int { get }
    /// Base units, decimal.
    var value: String { get }
}

extension WalletCoin: ValuedCoin {}
extension CoinView: ValuedCoin {}

/// The coins of `type` (hex) a transfer may spend once synced: unspent, not in a transfer already sent. A coin whose
/// path waits for a sync is among them: the wallet syncs the coins it chooses before the draft (`coinNotSynced`,
/// Decision 8 of spec 00105), so the wait is no reason to leave one out. The web wallet's `spendable`.
public func spendable(_ wallet: ShieldedWallet, type: String) -> [WalletCoin] {
    wallet.state.coins.filter { $0.type == type && !$0.isSpent && $0.sentIn == nil }
}

/// Why a coin is not synced, or nil when it is: synced, its path leads to the root of the last sync (its `pathHeight`
/// is that sync's height) and its group's record is held as `coinPath` takes it (a full group, or the open group read
/// at that height; a record whose answer failed its check is dropped). A draft spends only synced coins. The web
/// wallet's `coinNotSynced`.
public func coinNotSynced(_ wallet: ShieldedWallet, _ coin: WalletCoin) -> String? {
    guard let height = wallet.state.manifest?.height else { return "the wallet has not synced yet" }
    guard let pathHeight = coin.pathHeight else { return "its group was not read yet" }
    if pathHeight != height { return "its path leads to the root of height \(pathHeight), not to the last sync's (\(height))" }
    guard let held = wallet.groups[coin.position / groupSize] else { return "its group's record was dropped: an answer failed its check" }
    if !held.full && held.height != height { return "its group was read while filling, at height \(held.height)" }
    return nil
}

/// The coins that pay `amount` (base units, decimal): the smallest one that holds it, or, when none does, the largest
/// first until they do (each input is one proof). Coins of the same value are taken by position, lowest first. Throws,
/// as the web wallet's `chooseCoins`, for an amount that is not positive or that the coins do not hold.
public func chooseCoins<Coin: ValuedCoin>(_ coins: [Coin], amount: String) throws -> [Coin] {
    guard isDecimal(amount), compareDecimal(amount, "0") > 0 else { throw WalletError("the amount must be positive") }
    let byValue = coins.sorted {
        let c = compareDecimal($0.value, $1.value)
        return c != 0 ? c < 0 : $0.position < $1.position
    }
    if let one = byValue.first(where: { compareDecimal($0.value, amount) >= 0 }) { return [one] }
    var chosen: [Coin] = []
    var sum = "0"
    for coin in byValue.reversed() {
        chosen.append(coin)
        sum = addDecimal(sum, coin.value)
        if compareDecimal(sum, amount) >= 0 { return chosen }
    }
    throw WalletError("the coins that can be spent now hold \(sum), less than \(amount)")
}

/// A coin's path to the root of the wallet's last sync, from what that sync holds: the manifest's roots and size, the
/// full groups' roots, and the coin's group record (which must hold the coin's commitment in its slot). The web
/// wallet's `coinPath`.
public func coinPath(_ wallet: ShieldedWallet, _ coin: WalletCoin) throws -> MerklePath {
    guard let m = wallet.state.manifest, let paths = m.names["paths"], let root = paths.root, let openRoot = paths.openRoot else {
        throw WalletError("the wallet holds no manifest with the paths: sync first")
    }
    let size = try m.groupsOf("paths").treeSize
    if coin.position >= size { throw WalletError("the coin at position \(coin.position) is past the tree of the last sync") }
    let group = coin.position / groupSize
    guard let held = wallet.groups[group] else {
        throw WalletError("the wallet has not read the group of position \(coin.position) yet: sync again")
    }
    if !held.full && held.height != m.height {
        throw WalletError("the group of position \(coin.position) was read while filling, at height \(held.height): sync again")
    }
    let slot = coin.position % groupSize
    let record = [UInt8](held.record)
    let commitment = try Bytes.fromHex(coin.commitment, length: 32)
    if record.count != groupSize * nodeBytes || Array(record[(slot * nodeBytes)..<((slot + 1) * nodeBytes)]) != commitment {
        throw WalletError("the group's slot does not hold the coin's commitment")
    }
    let roots = GroupRoots(size: size, closedRoots: wallet.roots, openRoot: try Bytes.fromHex(openRoot, length: 32))
    return try merklePath(RustTreeHash(), roots: roots, position: coin.position, record: record,
                          options: PathOptions(expectedRoot: try Bytes.fromHex(root, length: 32), memo: try wallet.memo(), tree: wallet.tree))
}

/// Whether `text` is a non-negative decimal integer, digits only.
func isDecimal(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
}
