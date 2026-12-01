// Config's buttons (plan 00067, task 7.0.10), as UI tests on the simulator: Save Changes (and Sync, with a wallet open)
// and Restore Default Settings, each on a row of its own and as wide as it; and Logout, which asks first, then deletes
// the wallet's key from the Keychain and everything synced for it, from every server, and shows the first screen.
//
// What is left of the wallet in the app's container is read from the app's data folder on this simulator, found beside
// the test runner's own by its bundle identifier; the Keychain by a new launch, which opens a wallet when the Keychain
// holds a key. The wallet is the BIP-39 test phrase of zero entropy (public), through the stand-in; the second server is
// the same stand-in reached as `localhost`, whose address the wallet stores apart. What the test reads is written to
// `CHECKS/logout.txt`, the screenshots to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    /// The app's data folder on this simulator: the one beside the test runner's whose metadata names the app.
    func appDataContainer() -> URL? {
        let runner = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: runner.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let metadata = folder.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
            guard let data = try? Data(contentsOf: metadata),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  plist["MCMMetadataIdentifier"] as? String == "local.umbradb.pir-wallet" else { continue }
            return folder
        }
        return nil
    }

    /// The folder where the app stores what wallets synced: `wallet/<wallet identifier>/<server>/…` under it.
    func walletsFolder() throws -> URL {
        let container = try XCTUnwrap(appDataContainer(), "the app's data folder on this simulator")
        return container.appendingPathComponent("Library/Application Support/UmbraWallet/wallet", isDirectory: true)
    }

    /// Every file under `folder`, as paths relative to it.
    func files(under folder: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [String] = []
        for case let file as URL in walker where (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            out.append(String(file.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1)))
        }
        return out.sorted()
    }

    /// The stores of each wallet: `<wallet identifier>/<server>` for every folder a server's data is in.
    func walletStores() throws -> [String] {
        let folder = try walletsFolder()
        let names = files(under: folder).map { $0.split(separator: "/").prefix(2).joined(separator: "/") }
        return Array(Set(names)).sorted()
    }

    /// Save Changes and Restore Default Settings: their words with and without a wallet open, each on a row of its own,
    /// the first above the second, both as wide as the row; Logout with an open wallet, and nothing of the two buttons
    /// it replaces.
    func testConfigButtons() throws {
        let none = launch(fixture: false)
        tab(none, "Config")
        let save = none.buttons["save-config"], defaults = none.buttons["defaults"]
        bring(none, defaults)
        XCTAssertEqual(save.label, "Save Changes")
        XCTAssertEqual(defaults.label, "Restore Default Settings")
        XCTAssertFalse(none.buttons["logout"].exists, "no wallet open")
        none.terminate()

        let app = launch(fixture: true)
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        tab(app, "Config")
        let saveSync = app.buttons["save-config"], restore = app.buttons["defaults"]
        bring(app, restore)
        XCTAssertEqual(saveSync.label, "Save Changes and Sync")
        XCTAssertEqual(restore.label, "Restore Default Settings")
        let width = app.frame.width
        XCTAssertLessThanOrEqual(saveSync.frame.maxY, restore.frame.minY + 0.5, "Save Changes and Sync above, on its own row")
        XCTAssertGreaterThan(saveSync.frame.width, width * 0.75, "as wide as its row")
        XCTAssertEqual(saveSync.frame.width, restore.frame.width, accuracy: 1, "both as wide")
        XCTAssertEqual(saveSync.frame.minX, restore.frame.minX, accuracy: 1)
        record("logout.txt", "rows\t\(saveSync.label) \(saveSync.frame)\t\(restore.label) \(restore.frame)\tscreen \(width)")
        try shot("config-buttons")
        let logout = app.buttons["logout"]
        centre(app, logout)
        XCTAssertTrue(logout.exists)
        XCTAssertFalse(app.buttons["remove-key"].exists)
        XCTAssertFalse(app.buttons["forget-data"].exists)
        try shot("config-logout")
    }

    /// Logout through the stand-in: a wallet synced from two servers (the stand-in, and the same reached as `localhost`)
    /// has a store for each; Logout asks first, and Cancel leaves the wallet open; confirmed, the first screen shows and
    /// nothing of the wallet is left in the app's folder; a new launch opens no wallet (the Keychain holds no key) and
    /// keeps Config's settings; the same words open the wallet again with a full sync, nothing held.
    func testLogout() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        restore(app, Self.publicPhrase)
        // The second server: the same stand-in by another name, which the wallet stores apart.
        let second = standIn.replacingOccurrences(of: "127.0.0.1", with: "localhost")
        tab(app, "Config")
        let field = app.textFields["address-server"]
        bring(app, field)
        field.clearText()
        field.tap()
        field.typeText(second + "\n")
        save(app, expect: "Saved and synced.")
        let before = try walletStores()
        record("logout.txt", "stores before\t\(before.joined(separator: " "))\t\(files(under: try walletsFolder()).count) files")
        XCTAssertEqual(before.count, 2, "one store for each server: \(before)")
        XCTAssertEqual(Set(before.map { $0.split(separator: "/")[0] }).count, 1, "of one wallet")

        // The confirmation, then Cancel: nothing happens.
        let button = app.buttons["logout"]
        centre(app, button)
        button.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let text = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        XCTAssertTrue(text.contains("Log out of this wallet?"), text)
        XCTAssertTrue(text.contains("words"), text)
        record("logout.txt", "confirmation\t\(text)")
        try shot("logout-confirmation")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(button.exists, "the wallet still open")
        XCTAssertEqual(try walletStores(), before)

        // Confirmed: the first screen, and nothing of the wallet left.
        button.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Logout"].tap()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["sync-status"].exists)
        try shot("logout-first-screen")
        let left = files(under: try walletsFolder())
        record("logout.txt", "files left after Logout\t\(left.count)\t\(left.joined(separator: " "))")
        XCTAssertEqual(left, [], "nothing of the wallet left in the app's folder")

        // A new launch: no key in the Keychain, so no wallet opens; Config's settings stay.
        app.terminate()
        let again = XCUIApplication()
        again.launch()
        XCTAssertTrue(again.buttons["create-wallet"].waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(again.buttons["sync-status"].exists, "no wallet opened from the Keychain")
        tab(again, "Config")
        XCTAssertEqual(again.textFields["address-server"].value as? String, second, "the settings stay")
        record("logout.txt", "new launch\tthe first screen, no wallet opened; server \(second)")

        // The same words again: a full sync, nothing held.
        tab(again, "Wallet")
        control("mark", body: "the same words after Logout")
        restore(again, Self.publicPhrase)
        // Its first report is a first sync: the last one, or among the earlier ones once the follower synced again.
        tab(again, "Details")
        let header = lastSyncHeader(again)
        bring(again, header)
        let last = header.label
        let earlier = last.hasPrefix("Last first sync") ? "" : earlierSyncs(again)
        XCTAssertTrue(last.hasPrefix("Last first sync") || earlier.contains("first sync, "), "\(last) | \(earlier)")
        record("logout.txt", "opened again\t\(last)\t\(earlier)\t\(try walletStores().joined(separator: " "))")
    }
}
