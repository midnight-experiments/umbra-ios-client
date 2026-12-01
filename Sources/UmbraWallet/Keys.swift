// A wallet's keys, derived on the device by the Rust library (`WalletKeys` of the bindings, which keeps every secret
// inside Rust and zeroes it when dropped), and what the wallet shows and stores of them. Ported from the web wallet's
// `src/keys.ts`:
//
// - A secret the user typed is a BIP-39 mnemonic of 12 to 24 words (`m/44'/2400'/0'/role/0`, role 3 Zswap, role 2 Dust,
//   role 0 Night), or a 32-byte Zswap seed in hex (shielded only). A mistyped word is refused before anything is
//   derived.
// - The wallet identifier names the wallet's stored data: a digest of its public keys, never a secret.
// - Nothing here is logged, stored or sent. The scan's secret never leaves Rust: the scan and the pads take the handle.

import Foundation
import PsClient
import UmbraClient

/// Preprod's genesis block hash (`reaching-a-server.md`, "The genesis check").
public let preprodGenesis = "df831b09a8baa92badf47762ce5ac439b7e47e3ed3d39600cfdd44fad552361b"

/// The wallet's addresses on a network, as the wallet SDK writes them.
public struct WalletAddressesView: Hashable, Sendable {
    public let shielded: String
    /// Absent for a wallet opened from a Zswap seed alone.
    public let unshielded: String?
    public let dust: String?
}

/// The keys of a secret the user typed: a mnemonic or a Zswap seed in hex. Throws for a phrase that is not a valid
/// BIP-39 phrase, before anything is derived.
public func keysFromSecret(_ secret: String) throws -> WalletKeys {
    try WalletKeys.fromSecret(secret: secret)
}

extension WalletKeys {
    /// The coin public key, hex.
    public var coinPublicKeyHex: String { Bytes.hex(coinPublicKey()) }

    /// The encryption public key, hex.
    public var encryptionPublicKeyHex: String { Bytes.hex(encryptionPublicKey()) }

    /// The wallet's addresses on `network` (`preprod`, `preview`, `mainnet`, `undeployed`).
    public func addressesView(network: String) throws -> WalletAddressesView {
        let a = try addresses(network: network)
        return WalletAddressesView(shielded: a.shielded, unshielded: a.unshielded, dust: a.dust)
    }
}
