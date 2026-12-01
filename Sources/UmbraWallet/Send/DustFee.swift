// The fee of a transfer, paid with one of the wallet's Dust coins, up to what the Rust library's `draftTransfer` takes:
// the coin that pays and the public data its spend needs. Ported from the web wallet's `src/send/dust.ts`
// (`umbra-web-client` 3ba6dfb): which chain pays is `feeChains` (in `Wallet.swift`, ported with the sync), the most
// valuable first; what `dustLocalState` builds its one-use local state from is gathered here. The local state itself,
// the spend and the fee's rounds (`dustLocalState`, `payFeeWithDust`) are the Rust library's `draftTransfer`.
//
// - **The coin**: a chain's last coin, with its path in the Dust commitment tree and its Night record's path in the
//   generation tree, both read and checked by the wallet's last sync at one height of `mod-dust`.
// - **The roots**: that height's, from the manifest (`paths.root`, `generation-paths.root`); the library refuses paths
//   that do not lead to them.
// - **The declared time**: that height's block time. The ledger takes the spend while that time is within
//   `dustGracePeriodSeconds` of the block that holds it.
// Everything here is public; the Dust secret key stays in the Rust library's `WalletKeys`.

import Foundation
import PsClient
import UmbraClient

/// What `draftTransfer` takes of the chain `from` pays with: its last coin, its Night record and index, both its paths
/// and the roots they lead to, the height and block time they were read at, and the Dust parameters of that height. The
/// inputs of the web wallet's `dustLocalState(ledger, keys, wallet, from.chain)` and of `payFeeWithDust`'s spend.
public func dustFee(keys: WalletKeys, wallet: DustWallet, from: FeeChain) throws -> DustFee {
    guard let m = wallet.state.manifest, let owner = keys.dustPublicKey().map({ [UInt8]($0) }) else {
        throw WalletError("the wallet holds no Dust key or no Dust sync")
    }
    let chain = from.chain
    guard let commitmentPath = chain.commitmentPath, let generationPath = chain.generationPath else {
        throw WalletError("the chain's paths were not read: sync again")
    }
    guard let commitmentRoot = m.names["paths"]?.root, let generationRoot = m.names["generation-paths"]?.root else {
        throw WalletError("the wallet's last Dust sync holds no roots of the Dust trees")
    }
    return DustFee(coin: try qualified(chain.last, owner: owner), generationInfo: try generationInfo(owner: owner, record: [UInt8](chain.record)),
                   generationIndex: UInt64(chain.index), commitmentSiblings: commitmentPath, generationSiblings: generationPath,
                   commitmentRoot: Data(try Bytes.fromHex(commitmentRoot, length: 32)),
                   generationRoot: Data(try Bytes.fromHex(generationRoot, length: 32)),
                   height: UInt64(from.height), blockTime: from.ctime, parameters: try dustParameters(m))
}
