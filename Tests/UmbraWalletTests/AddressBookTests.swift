// The Send form's address book (`Send/AddressBook.swift`): its entries as given, and the filter that chooses the ones a
// wallet is offered:
//
// - the wallet's own shielded address left out (the whole address compared);
// - an entry of another network than the wallet's left out;
// - nothing left: no entry offered, so the form shows no button;
// - Wallet Alice and Wallet Charlie, given with the same address: both offered to another wallet, both left out for the
//   wallet whose address it is.

import Foundation
@testable import UmbraWallet
import XCTest

final class AddressBookTests: XCTestCase {
    /// The Preprod shielded address of the BIP-39 test phrase of zero entropy (the UI tests' fixture wallet): public, and
    /// not in the book.
    private static let otherPreprod =
        "mn_shield-addr_preprod1jsy2ala7ahrtndz7r0xxy8g6yulmvlmhmclkt0amrq2dsnutv5j08tnsd0egept2gpmfpdrgpqd87ksj8efr2qdknapet27d0cvsx2cmgn54w"

    private func names(_ entries: [AddressBookEntry]) -> [String] { entries.map(\.name) }

    /// The book as given: three named Preprod addresses, each from its own constant, in this order.
    func testTheBookAsGiven() {
        XCTAssertEqual(names(AddressBook.entries), ["Wallet Alice", "Wallet Bob", "Wallet Charlie"])
        XCTAssertEqual(AddressBook.entries.map(\.address), [AddressBook.walletAlice, AddressBook.walletBob, AddressBook.walletCharlie])
        for entry in AddressBook.entries {
            XCTAssertEqual(entry.network, "preprod", entry.name)
            XCTAssertTrue(entry.address.hasPrefix("mn_shield-addr_preprod1"), entry.name)
            XCTAssertEqual(entry.address.count, 132, entry.name)
        }
    }

    /// Another Preprod wallet is offered every entry.
    func testAnotherWalletOfTheNetworkSeesEveryEntry() {
        let offered = addressBookEntries(ownAddress: Self.otherPreprod, network: "preprod")
        XCTAssertEqual(offered, AddressBook.entries)
    }

    /// The wallet's own address is left out, and only it.
    func testTheOwnAddressIsLeftOut() {
        XCTAssertEqual(names(addressBookEntries(ownAddress: AddressBook.walletBob, network: "preprod")), ["Wallet Alice", "Wallet Charlie"])
        // The whole address is compared: one that differs in its last character is another wallet's.
        let almost = String(AddressBook.walletBob.dropLast()) + (AddressBook.walletBob.last == "q" ? "p" : "q")
        XCTAssertEqual(names(addressBookEntries(ownAddress: almost, network: "preprod")), ["Wallet Alice", "Wallet Bob", "Wallet Charlie"])
        // Nor is a prefix of it taken for it.
        let head = String(AddressBook.walletBob.prefix(40))
        XCTAssertEqual(names(addressBookEntries(ownAddress: head, network: "preprod")), ["Wallet Alice", "Wallet Bob", "Wallet Charlie"])
    }

    /// An entry of another network than the wallet's is left out.
    func testAnotherNetworksEntryIsLeftOut() {
        let book = [
            AddressBookEntry(name: "On Preprod", network: "preprod", address: "mn_shield-addr_preprod1one"),
            AddressBookEntry(name: "On Preview", network: "preview", address: "mn_shield-addr_preview1two"),
            AddressBookEntry(name: "On Mainnet", network: "mainnet", address: "mn_shield-addr1three"),
        ]
        XCTAssertEqual(names(addressBookEntries(ownAddress: "mn_shield-addr_preview1mine", network: "preview", book: book)), ["On Preview"])
        XCTAssertEqual(names(addressBookEntries(ownAddress: "mn_shield-addr1mine", network: "mainnet", book: book)), ["On Mainnet"])
        XCTAssertEqual(names(addressBookEntries(ownAddress: Self.otherPreprod, network: "preprod", book: book)), ["On Preprod"])
        // The app's book holds Preprod entries only: a wallet of any other network is offered none of them.
        for network in ["preview", "mainnet", "undeployed", "local-test"] {
            XCTAssertEqual(addressBookEntries(ownAddress: "mn_shield-addr_\(network)1mine", network: network), [], network)
        }
    }

    /// Nothing left: the own address the only entry of the network, or no entry of it at all.
    func testNothingLeft() {
        let one = [AddressBookEntry(name: "Mine", network: "preprod", address: Self.otherPreprod)]
        XCTAssertEqual(addressBookEntries(ownAddress: Self.otherPreprod, network: "preprod", book: one), [])
        XCTAssertEqual(addressBookEntries(ownAddress: "mn_shield-addr1mine", network: "mainnet"), [])
        XCTAssertEqual(addressBookEntries(ownAddress: Self.otherPreprod, network: "preprod", book: []), [])
    }

    /// Wallet Alice and Wallet Charlie share one address as given: both offered to another wallet, both left out for the
    /// wallet whose address it is. (Once one of the two constants is replaced, that wallet sees the other entry.)
    func testTheTwoEntriesOfOneAddress() {
        XCTAssertEqual(AddressBook.walletAlice, AddressBook.walletCharlie, "as given")
        XCTAssertEqual(names(addressBookEntries(ownAddress: Self.otherPreprod, network: "preprod")),
                       ["Wallet Alice", "Wallet Bob", "Wallet Charlie"])
        XCTAssertEqual(names(addressBookEntries(ownAddress: AddressBook.walletAlice, network: "preprod")), ["Wallet Bob"])
        XCTAssertEqual(names(addressBookEntries(ownAddress: AddressBook.walletCharlie, network: "preprod")), ["Wallet Bob"])
        // The rule itself, on a made-up book: two names of one address go together.
        let book = [
            AddressBookEntry(name: "First", network: "preprod", address: "mn_shield-addr_preprod1same"),
            AddressBookEntry(name: "Second", network: "preprod", address: "mn_shield-addr_preprod1other"),
            AddressBookEntry(name: "Third", network: "preprod", address: "mn_shield-addr_preprod1same"),
        ]
        XCTAssertEqual(names(addressBookEntries(ownAddress: "mn_shield-addr_preprod1else", network: "preprod", book: book)), ["First", "Second", "Third"])
        XCTAssertEqual(names(addressBookEntries(ownAddress: "mn_shield-addr_preprod1same", network: "preprod", book: book)), ["Second"])
    }
}
