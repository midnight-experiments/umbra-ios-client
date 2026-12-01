// What the app's Logout deletes (`Wallet.deleteStored`): everything a store holds for one wallet, synced from any server,
// and nothing of another wallet's; in a store of files, the wallet's folder too. Needs no server.
@testable import UmbraWallet
import XCTest

final class StoredDataTests: XCTestCase {
    func testDeleteStoredOfOneWallet() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("umbra-wallet-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for storage in [MemoryStorage(), try FileStorage(root: root)] as [Storage] {
            // Wallet "a" synced from two servers; wallet "ab", whose identifier starts with the other's, from one.
            for key in ["wallet/a/s1/wallet.plist", "wallet/a/s1/shielded/commitments", "wallet/a/s1/dust/masks/paths/0/1",
                        "wallet/a/s2/wallet.plist", "wallet/ab/s1/wallet.plist", "wallet/ab/s1/shielded/commitments"] {
                try storage.write(key, Data([1]))
            }
            try Wallet.deleteStored(walletId: "a", storage: storage)
            let kind = "\(type(of: storage))"
            XCTAssertEqual(try storage.keys(prefix: "wallet/a/"), [], kind)
            XCTAssertEqual(try storage.keys(prefix: "wallet/"), ["wallet/ab/s1/shielded/commitments", "wallet/ab/s1/wallet.plist"], kind)
            // Again, with nothing left of it: no error.
            try Wallet.deleteStored(walletId: "a", storage: storage)
            XCTAssertThrowsError(try Wallet.deleteStored(walletId: "..", storage: storage), kind)
        }
        // The file store: the wallet's folder itself is gone, the other wallet's stays.
        let files = FileManager.default
        XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent("wallet/a").path))
        XCTAssertTrue(files.fileExists(atPath: root.appendingPathComponent("wallet/ab/s1/wallet.plist").path))
    }
}
