// The Send form's address book: a fixed list of named shielded addresses, part of the app. The form offers it beside
// the address to send to, and a choice fills that field. Nothing is added, changed or removed in the app: an entry is
// changed here, in its constant.
//
// An entry is offered to a wallet of its network only (the wallet's `network`, the key the form's own address check
// uses: `preprod`, `preview`, `mainnet`, `undeployed`), and never to the wallet whose own shielded address it is (the
// whole address compared). With no entry left, the form shows no button.
//
// The addresses are public: each is what a wallet gives to be paid.

import Foundation

/// A named address of the book.
public struct AddressBookEntry: Equatable, Sendable {
    /// What the list shows first.
    public let name: String
    /// The network the address belongs to: `preprod`, `preview`, `mainnet` or `undeployed`.
    public let network: String
    /// The whole shielded address, bech32m (`mn_shield-addr_<network>1…`).
    public let address: String

    public init(name: String, network: String, address: String) {
        self.name = name
        self.network = network
        self.address = address
    }
}

/// The book's entries as given, each address in a constant of its own.
public enum AddressBook {
    /// Wallet Alice's Preprod shielded address, as given: the same 132 characters as Wallet Charlie's. One of the two is
    /// to be replaced once the right address is known.
    public static let walletAlice =
        "mn_shield-addr_preprod12kjg9g5m3semj2gwgepst0ly45j6xmkd8q40kuakx3vz2sag8znwetwl5paffs9dl5hy3ut5gxl7tjdxjwcpncqt6wyz0vfz7ul6hgcxvypya"
    /// Wallet Bob's Preprod shielded address, as given.
    public static let walletBob =
        "mn_shield-addr_preprod1c634r9jz3tzc49twj0sv8378muj5us52sfefr6g3rl08qd7dxjsajqdpkd32885wjvrjlnwqft3k422vcf03sk0tr9469cum4mrxgnsn8y03j"
    /// Wallet Charlie's Preprod shielded address, as given: the same 132 characters as Wallet Alice's.
    public static let walletCharlie =
        "mn_shield-addr_preprod12kjg9g5m3semj2gwgepst0ly45j6xmkd8q40kuakx3vz2sag8znwetwl5paffs9dl5hy3ut5gxl7tjdxjwcpncqt6wyz0vfz7ul6hgcxvypya"

    /// Every entry, in the order the list shows them.
    public static let entries: [AddressBookEntry] = [
        AddressBookEntry(name: "Wallet Alice", network: "preprod", address: walletAlice),
        AddressBookEntry(name: "Wallet Bob", network: "preprod", address: walletBob),
        AddressBookEntry(name: "Wallet Charlie", network: "preprod", address: walletCharlie),
    ]
}

/// The entries of `book` the Send form offers to a wallet of `network` whose own shielded address is `ownAddress`: those
/// of that network whose address is not the wallet's own, in the book's order. Empty when none is left.
public func addressBookEntries(ownAddress: String, network: String, book: [AddressBookEntry] = AddressBook.entries) -> [AddressBookEntry] {
    book.filter { $0.network == network && $0.address != ownAddress }
}
