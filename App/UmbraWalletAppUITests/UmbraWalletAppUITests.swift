// The app's UI tests on the simulator (plan 00067, phases 5 and 6): the first screen's two paths and an invalid
// mnemonic against a stand-in server (`scripts/stand-in-server.mjs` in front of the local server, started by
// `scripts/ui-test.sh`, whose address reaches the tests as `STAND_IN`); the WebSocket's card and its sheet while the
// wallet follows the stand-in's topics (the server's frames relayed, made-up ones between them); Config's two addresses
// (the UmbraDB server and the Midnight node) and their Tests; and each screen, Receive and Send in the tab bar, a
// token's rows and the Send form's checks on the fixture wallet (`-UmbraUITestFixture`, Debug builds only: made-up
// coins, no request sent). Receive and Send are opened through `openReceive()` and `openSend()` only, so the tests do
// not depend on how the bar is built.
//
// Config starts from the public Preprod servers (task 7.0.6). No test syncs from them or tests them: a test that opens a
// live wallet first points Config at the stand-in (its address typed in the server's field), and the Tests reach this
// Mac's UmbraDB server, typed in the same way, and the node `NODE`.
//
// No test wallet's words are typed here: XCUITest writes the text a test types into its log and its result bundle. The
// phrases typed are public: the BIP-39 test phrase of zero entropy (valid) and the same with its last word changed
// (its checksum fails).

import XCTest

final class UmbraWalletAppUITests: XCTestCase {
    /// The BIP-39 test phrase of 32 zero bytes of entropy, from the BIP-39 test vectors: not a secret.
    static let publicPhrase = Array(repeating: "abandon", count: 23).joined(separator: " ") + " art"
    /// Its shielded address on Preprod, as `umbra-sync` derives it from the phrase.
    static let publicPhraseAddress =
        "mn_shield-addr_preprod1jsy2ala7ahrtndz7r0xxy8g6yulmvlmhmclkt0amrq2dsnutv5j08tnsd0egept2gpmfpdrgpqd87ksj8efr2qdknapet27d0cvsx2cmgn54w"
    /// Its unshielded address on Preprod, as the package's tests have it.
    static let publicPhraseUnshieldedAddress = "mn_addr_preprod19kxg8sxrsty37elmm6yd68tuy7prryjst2r48eapf2fdtd8z4gpq88xj6h"
    /// The same with its last word changed: every word is in the list, and the checksum fails.
    static let badChecksum = Array(repeating: "abandon", count: 24).joined(separator: " ")
    /// A first sync of a new wallet through the stand-in reads every file: give it time on a Debug build.
    static let syncTimeout = 240.0
    /// The addresses Config starts from (`App/project.yml`), and this Mac's UmbraDB server, typed in Config.
    static let publicServer = "https://preprod-umbradb.zkdojo.com"
    static let publicNode = "wss://preprod-rpc.zkdojo.com"
    static let localServer = "http://127.0.0.1:10540"

    var standIn: String {
        ProcessInfo.processInfo.environment["STAND_IN"] ?? ""
    }

    override func setUp() {
        continueAfterFailure = false
    }

    func launch(fixture: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset"] + (fixture ? ["-UmbraUITestFixture"] : [])
        app.launch()
        return app
    }

    /// Waits until the status at the top names a height and no sync runs.
    func waitForSynced(_ app: XCUIApplication) {
        let status = app.buttons["sync-status"]
        XCTAssertTrue(status.waitForExistence(timeout: Self.syncTimeout))
        let synced = NSPredicate(format: "label BEGINSWITH 'Height 3,' AND NOT (label CONTAINS 'syncing')")
        wait(for: [expectation(for: synced, evaluatedWith: status)], timeout: Self.syncTimeout)
    }

    /// The first element of any kind with this identifier (a row's label and the row itself can both carry it).
    func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Restore's field for the words in either state: a secure text field while they are hidden (at each opening of the
    /// screen; its value is dots), the text editor while the eye (`words-eye`) shows them.
    func wordsField(_ app: XCUIApplication) -> XCUIElement {
        el(app, "mnemonic-field")
    }

    /// Scrolls the screen up until `element` is on it: a list draws its rows only as they come into view.
    func reveal(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func tab(_ app: XCUIApplication, _ name: String) {
        app.tabBars.buttons[name].tap()
    }

    /// Points Config at the stand-in and saves, with no wallet open.
    func useStandIn(_ app: XCUIApplication) throws {
        try XCTSkipIf(standIn.isEmpty, "STAND_IN is not set: run scripts/ui-test.sh")
        tab(app, "Config")
        let field = app.textFields["address-server"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.clearText()
        XCTAssertEqual(field.value as? String ?? "", "http://…", "the field still holds text")
        // The return key ends the editing, so the keyboard no longer covers the tab bar.
        field.typeText(standIn + "\n")
        reveal(app, app.buttons["save-config"])
        app.buttons["save-config"].tap()
        XCTAssertTrue(app.staticTexts["config-notice"].waitForExistence(timeout: 5))
        tab(app, "Wallet")
        // The first screen's foot names the server saved.
        let line = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Server \(standIn) on Preprod")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5))
    }

    // MARK: - the first screen, against the stand-in server

    /// Logout on Config, confirmed: the wallet closes, its key and what was synced for it are deleted, and the first
    /// screen returns.
    func logout(_ app: XCUIApplication) {
        tab(app, "Config")
        let button = app.buttons["logout"]
        centre(app, button)
        button.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Logout's confirmation")
        alert.buttons["Logout"].tap()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 10))
    }

    /// Create new wallet: 24 words shown once, the wallet syncs through the stand-in, the words go away at "I saved
    /// them"; Logout brings the first screen back.
    func testCreateNewWallet() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        app.buttons["create-wallet"].tap()
        let words = app.staticTexts["new-words"]
        XCTAssertTrue(words.waitForExistence(timeout: 30))
        XCTAssertEqual(words.label.split(separator: " ").count, 24)
        // The first sync of a new wallet: it finds no shielded coin.
        waitForSynced(app)
        XCTAssertEqual(app.staticTexts["no-coins"].label, "No shielded coin found.")
        app.buttons["hide-words"].tap()
        XCTAssertFalse(app.staticTexts["new-words"].exists)
        logout(app)
    }

    /// Restore wallet: the field, Back to the choice, a phrase whose checksum fails refused with nothing derived, and
    /// a valid phrase opened and synced through the stand-in.
    func testRestoreWallet() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        app.buttons["restore-wallet"].tap()
        let field = wordsField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["open-wallet"].exists)
        app.buttons["back"].tap()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 5))

        // An invalid mnemonic: refused, the field emptied, still on the Restore screen.
        app.buttons["restore-wallet"].tap()
        field.tap()
        field.typeText(Self.badChecksum)
        app.buttons["open-wallet"].tap()
        let problem = app.staticTexts["problem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        XCTAssertTrue(problem.label.contains("not a valid BIP-39 mnemonic"), problem.label)
        XCTAssertEqual((field.value as? String) ?? "", "")
        XCTAssertFalse(app.buttons["sync-status"].exists)

        // An empty field.
        app.buttons["open-wallet"].tap()
        XCTAssertTrue(app.staticTexts["problem"].label.contains("Type your wallet's words"))

        // A valid phrase: the wallet opens and syncs.
        field.tap()
        field.typeText(Self.publicPhrase)
        app.buttons["open-wallet"].tap()
        waitForSynced(app)
        XCTAssertFalse(field.exists)
        // On Preprod this public phrase holds one coin, spent, of a token the app does not name (read by umbra-sync
        // on 2026-12-01 at height 3,653,303: position 69,310, 777 base units).
        let token = el(app, "token-12a7a6df…")
        XCTAssertTrue(token.waitForExistence(timeout: 5))
        XCTAssertTrue(token.label.contains("0 coins, 1 spent"), token.label)
        // Its keys are the ones umbra-sync derives: the same shielded address.
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["address-shielded"].label, Self.publicPhraseAddress)
        app.buttons["Done"].tap()
    }

    // MARK: - following new heights, through the stand-in's topics

    /// Scrolls the screen by short drags until `element` is in the middle of it: a button at the foot of a list can be
    /// in view and still under the tab bar, where a tap would not reach it.
    func centre(_ app: XCUIApplication, _ element: XCUIElement) {
        let height = app.frame.height
        for _ in 0..<16 {
            guard element.exists else {
                app.swipeUp()
                continue
            }
            let y = element.frame.midY
            if y > height * 0.3 && y < height * 0.65 { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y >= height * 0.65 ? 0.35 : 0.75))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }

    /// A screenshot to the folder `SHOTS` names, when it is set: what the card and its sheet look like.
    func shot(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["SHOTS"] else { return }
        let shots = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        Thread.sleep(forTimeInterval: 0.6)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: shots.appendingPathComponent("\(name).png"))
    }

    /// The WebSocket's card while the wallet follows: connected, the heights received with what became of each frame
    /// (the stand-in's made-up frames among them: a frame again, text that is not JSON, another module's topic, a type
    /// the wallet does not know, a height 1,000 ahead), the sheet of every frame, Stop WebSocket and Resync.
    func testWebSocketCard() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        app.buttons["restore-wallet"].tap()
        let field = wordsField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(Self.publicPhrase)
        app.buttons["open-wallet"].tap()
        waitForSynced(app)
        tab(app, "Details")
        // The card's header names the socket's state.
        let state = app.sectionHeader("socket")
        app.openSection("socket")
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Connected'"), evaluatedWith: state)], timeout: 60)
        XCTAssertTrue(app.staticTexts["socket-frames"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["socket-heights"].label.hasPrefix("shielded "), app.staticTexts["socket-heights"].label)
        try shot("socket-card-top")
        // Enough frames for the card to list 4 and send the rest to its sheet: the server's and the stand-in's.
        let all = app.buttons["socket-all-frames"]
        for _ in 0..<12 where !(all.exists && all.isHittable) {
            Thread.sleep(forTimeInterval: 5)
            reveal(app, all)
        }
        XCTAssertTrue(all.waitForExistence(timeout: 60))
        centre(app, all)
        let rows = app.descendants(matching: .any).matching(identifier: "frame-row")
        XCTAssertGreaterThanOrEqual(rows.count, 4)
        try shot("socket-card")
        // The sheet: every frame the log keeps, newest first, with what became of them.
        all.tap()
        let count = app.staticTexts["frames-count"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.hasPrefix("The last "), count.label)
        XCTAssertTrue(count.label.hasSuffix("The log keeps 50."), count.label)
        let outcomes = app.descendants(matching: .any).matching(identifier: "frame-row").allElementsBoundByIndex.map(\.label).joined(separator: " | ")
        XCTAssertTrue(outcomes.contains("applied") || outcomes.contains("already held"), outcomes)
        XCTAssertTrue(outcomes.contains("unreadable") || outcomes.contains("note") || outcomes.contains("not a topic of this wallet"), outcomes)
        try shot("socket-frames")
        app.buttons["Done"].tap()
        XCTAssertTrue(count.waitForNonExistence(timeout: 10), "the sheet closes")
        // Stop WebSocket: stopped, and Resync offered; Resync syncs, then opens it again.
        let stop = app.buttons["socket-stop"]
        centre(app, stop)
        stop.tap()
        let resync = app.buttons["socket-resync"]
        XCTAssertTrue(resync.waitForExistence(timeout: 10))
        // The card's header, scrolled back into view (a list draws only the rows in view).
        for _ in 0..<8 where !(state.exists && state.isHittable) { app.swipeDown() }
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Stopped'"), evaluatedWith: state)], timeout: 10)
        try shot("socket-stopped")
        centre(app, resync)
        resync.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: Self.syncTimeout), "the socket opens again after the sync")
        for _ in 0..<8 where !(state.exists && state.isHittable) { app.swipeDown() }
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Connected'"), evaluatedWith: state)], timeout: 60)
    }

    // MARK: - Config's two addresses and their Tests

    /// Tests one address as typed and returns what the screen says of it.
    private func testAddress(_ app: XCUIApplication, _ which: String, _ address: String?) -> String {
        let field = app.textFields["address-\(which)"]
        reveal(app, field)
        if let address {
            field.clearText()
            field.tap()
            field.typeText(address + "\n")
        }
        let result = app.staticTexts["test-result-\(which)"]
        let before = result.exists ? result.label : ""
        app.buttons["test-\(which)"].tap()
        let ended = NSPredicate(format: "label != %@ AND (label BEGINSWITH 'Works' OR label BEGINSWITH 'Failed')", before)
        wait(for: [expectation(for: ended, evaluatedWith: result)], timeout: 20)
        print("ADDRESS-TEST \(which) \(address ?? "(default)"): \(result.label)")
        return result.label
    }

    /// Each Test against a good address and a wrong one: this Mac's UmbraDB server (typed) and the node (`NODE`), and a
    /// port where nothing listens (`CLOSED_PORT`). No proof server is asked anything: the app has none.
    func testAddressTests() throws {
        let closed = ProcessInfo.processInfo.environment["CLOSED_PORT"] ?? ""
        let node = ProcessInfo.processInfo.environment["NODE"] ?? ""
        try XCTSkipIf(closed.isEmpty || node.isEmpty, "CLOSED_PORT and NODE are not set: run scripts/ui-test.sh")
        let app = launch(fixture: false)
        tab(app, "Config")
        XCTAssertTrue(app.textFields["address-server"].waitForExistence(timeout: 10))

        let server = testAddress(app, "server", Self.localServer)
        XCTAssertTrue(server.hasPrefix("Works"), server)
        XCTAssertTrue(server.contains("genesis as expected; mod-shielded answers; mod-dust answers; mod-unshielded answers; the topics' WebSocket subscribes"),
                      server)
        // The same Test through the stand-in, which counts what it is sent: the four routes and the subscription, each
        // once, under the areas' names, and nothing else (no wallet is open). The unshielded outputs' route is asked with
        // no address.
        if !standIn.isEmpty {
            let routes = ["^/chain/parameters$", "^/shielded/manifest$", "^/dust/manifest$", "^/unshielded/outputs$"]
            let subscribe = #"{"type":"subscribe","topics":["shielded.generations"]}"#
            let before = routes.map { received(match: $0) } + [frames(subscribe), received("/")]
            let through = testAddress(app, "server", standIn)
            XCTAssertTrue(through.hasPrefix("Works"), through)
            XCTAssertTrue(through.contains("mod-shielded answers; mod-dust answers; mod-unshielded answers; the topics' WebSocket subscribes"), through)
            let after = routes.map { received(match: $0) } + [frames(subscribe), received("/")]
            XCTAssertEqual(zip(after, before).map { $0 - $1 }, [1, 1, 1, 1, 1, 4], "the Test's requests and its subscription, as the stand-in received them")
            // A server with no `mod-unshielded` (the stand-in answers its routes `404`, as a server without the module):
            // the Test names it as absent and still passes on the two sync modules.
            control("absent", body: #"{"prefix":"/unshielded/"}"#)
            let without = testAddress(app, "server", nil)
            control("clear")
            XCTAssertTrue(without.hasPrefix("Works"), without)
            XCTAssertTrue(without.contains("mod-shielded answers; mod-dust answers; no mod-unshielded; the topics' WebSocket subscribes"), without)
        }
        let wrongServer = testAddress(app, "server", "http://127.0.0.1:\(closed)")
        XCTAssertTrue(wrongServer.hasPrefix("Failed: unreachable"), wrongServer)

        let goodNode = testAddress(app, "node", node)
        XCTAssertTrue(goodNode.hasPrefix("Works"), goodNode)
        XCTAssertTrue(goodNode.contains("genesis as expected; finalized height "), goodNode)
        let wrongNode = testAddress(app, "node", "ws://127.0.0.1:\(closed)")
        XCTAssertTrue(wrongNode.hasPrefix("Failed"), wrongNode)
        // A server that answers, but is not a node: the UmbraDB server's own topics socket.
        let notNode = testAddress(app, "node", "ws://127.0.0.1:10540")
        XCTAssertTrue(notNode.hasPrefix("Failed"), notNode)
        XCTAssertFalse(app.textFields["address-prover"].exists, "no proof server's field")
        XCTAssertFalse(app.buttons["test-prover"].exists, "no proof server's Test")
    }

    /// Config's addresses: the public Preprod server and node are where Config starts, the node's field named "Midnight
    /// Node RPC", with no choice of servers and no proof server; an address typed and saved is kept over a new launch. A
    /// configuration an earlier build saved (with its proof server's address, and this Mac's server chosen) loads with no
    /// error and keeps its server: it is handed to the app as the saved value through the launch's arguments, which the
    /// app's user defaults read as they read the value saved. No wallet is open, so no server is asked anything.
    func testConfigAddresses() throws {
        let app = launch(fixture: false)
        tab(app, "Config")
        let server = app.textFields["address-server"]
        XCTAssertTrue(server.waitForExistence(timeout: 10))
        XCTAssertEqual(server.value as? String, Self.publicServer)
        XCTAssertEqual(app.textFields["address-node"].value as? String, Self.publicNode)
        XCTAssertTrue(labelled(app, "Midnight Node RPC").exists, "the node's field's name")
        XCTAssertFalse(labelled(app, "Node (WebSocket URL)").exists)
        XCTAssertTrue(labelled(app, "UmbraDB server (base URL)").exists)
        for gone in ["servers-public", "servers-local", "test-prover"] { XCTAssertFalse(app.buttons[gone].exists, gone) }
        XCTAssertFalse(app.staticTexts["servers-text"].exists)
        XCTAssertFalse(app.textFields["address-prover"].exists, "no proof server's field")
        XCTAssertFalse(labelled(app, "Preprod servers").exists)
        XCTAssertFalse(labelled(app, "Proof server (base URL)").exists)
        let hint = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The private-sync server the wallet syncs from'")).firstMatch
        XCTAssertTrue(hint.exists)
        XCTAssertFalse(hint.label.contains("Mac") || hint.label.contains("127.0.0.1"), hint.label)
        record("config-addresses.txt", "defaults\tserver \(server.value as? String ?? "")\tnode \(app.textFields["address-node"].value as? String ?? "")"
            + "\thint \(hint.label)")
        try shot("config-addresses")

        // A server of a developer's own, typed, then Save.
        server.clearText()
        server.tap()
        server.typeText(Self.localServer + "\n")
        save(app, expect: "Saved.")
        tab(app, "Wallet")
        let line = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Server \(Self.localServer) on Preprod")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5))

        // Kept over a new launch.
        app.terminate()
        let again = XCUIApplication()
        again.launch()
        tab(again, "Config")
        let field = again.textFields["address-server"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, Self.localServer)
        XCTAssertEqual(again.textFields["address-node"].value as? String, Self.publicNode, "the node is not changed")
        again.terminate()

        // A configuration saved by an earlier build: every field it saved, the proof server's among them, and this Mac's
        // server (its "This Mac" choice).
        let earlier: [String: Any] = ["server": Self.localServer, "network": "preprod", "genesis": "", "startDate": "", "padding": "pow2",
                                      "scanner": "cpu", "persist": true, "follow": false, "delay": 0, "prover": "http://127.0.0.1:10573",
                                      "node": Self.publicNode, "materialSource": "https://srs.midnight.network/"]
        let saved = try JSONSerialization.data(withJSONObject: earlier, options: [.sortedKeys])
        let old = XCUIApplication()
        old.launchArguments = ["-UmbraUITestReset", "-umbra-wallet-config", "<" + saved.map { String(format: "%02x", $0) }.joined() + ">"]
        old.launch()
        XCTAssertTrue(old.buttons["create-wallet"].waitForExistence(timeout: 20))
        let oldLine = old.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Server \(Self.localServer) on Preprod")).firstMatch
        XCTAssertTrue(oldLine.waitForExistence(timeout: 5), "the earlier build's server")
        XCTAssertFalse(old.staticTexts["problem"].exists, "no error at launch")
        tab(old, "Config")
        XCTAssertTrue(old.textFields["address-server"].waitForExistence(timeout: 10))
        let oldServer = old.textFields["address-server"].value as? String ?? ""
        XCTAssertEqual(oldServer, Self.localServer)
        XCTAssertEqual(old.textFields["address-node"].value as? String, Self.publicNode)
        XCTAssertFalse(old.textFields["address-prover"].exists)
        XCTAssertFalse(old.staticTexts["config-problem"].exists)
        bring(old, old.switches["follow-switch"])
        XCTAssertEqual(old.switches["follow-switch"].value as? String, "0", "the earlier build's other settings read too")
        record("config-addresses.txt", "earlier build's configuration\tserver \(oldServer)\tfollow off\tno error")
    }

    // MARK: - the fixture wallet

    /// Each screen shows its content, in the web wallet's order.
    func testEachScreen() {
        let app = launch(fixture: true)
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["dust-balance"].exists)
        XCTAssertEqual(app.staticTexts["dust-balance"].label, "50,000")
        XCTAssertTrue(el(app, "token-pssUSD").exists)

        // The status at the top: the height, and its details on a tap.
        let status = app.buttons["sync-status"]
        XCTAssertTrue(status.label.hasPrefix("Height 3,652,800"), status.label)
        openStatus(app)
        XCTAssertEqual(statusValue(app, "status-height"), "3,652,800")
        app.buttons["status-details"].tap()

        // Details: the last full sync, its phases and requests, the sizes, the scan, the parameters.
        let full = app.sectionHeader("last-full")
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        XCTAssertTrue(full.label.hasPrefix("Last full sync, 1.37 s"), full.label)
        app.openSection("last-full")
        XCTAssertTrue(app.staticTexts["shielded · scan"].waitForExistence(timeout: 5))
        XCTAssertTrue(el(app, "requests-full").exists)
        el(app, "requests-full").tap()
        XCTAssertTrue(app.staticTexts["GET /shielded/3652800/manifest"].waitForExistence(timeout: 5))
        app.openSection("scan")
        app.reveal(app.buttons["measure-scan"])
        app.buttons["measure-scan"].tap()
        XCTAssertTrue(app.staticTexts["75,000 entries"].waitForExistence(timeout: 10))
        app.openSection("parameters")
        XCTAssertTrue(app.sectionHeader("parameters").label.hasPrefix("Ledger parameters of the last sync"))

        // Config: the two addresses with Test, the network, the sync, this wallet.
        tab(app, "Config")
        XCTAssertTrue(app.textFields["address-server"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["address-server"].value as? String, Self.publicServer)
        XCTAssertEqual(app.textFields["address-node"].value as? String, Self.publicNode)
        XCTAssertFalse(app.textFields["address-prover"].exists)
        XCTAssertTrue(app.buttons["test-server"].exists)
        XCTAssertTrue(app.buttons["test-node"].exists)
        reveal(app, app.buttons["logout"])
        XCTAssertTrue(app.buttons["logout"].exists)

        // Receive: the three addresses, each with Copy.
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["address-shielded"].label.hasPrefix("mn_shield-addr_preprod1"))
        XCTAssertTrue(app.staticTexts["address-unshielded"].label.hasPrefix("mn_addr_preprod1"))
        reveal(app, app.staticTexts["address-dust"])
        XCTAssertTrue(app.staticTexts["address-dust"].label.hasPrefix("mn_dust_preprod1"))
        XCTAssertTrue(app.buttons["copy-shielded"].exists)
        app.buttons["Done"].tap()
    }

    /// Receive and Send in the tab bar: absent with no wallet open (three entries); with the fixture wallet open, five in
    /// order; each sheet opened on the first tap from each screen, twice in a row, and after it closes the screen is
    /// still the one shown and the one selected, Receive and Send never selected; gone again after Logout.
    func testReceiveAndSendInTheTabBar() {
        let none = launch(fixture: false)
        XCTAssertTrue(none.buttons["create-wallet"].waitForExistence(timeout: 20))
        XCTAssertEqual(none.tabBars.buttons.allElementsBoundByIndex.map(\.label), ["Wallet", "Details", "Config"])
        XCTAssertFalse(none.receiveEntry.exists)
        XCTAssertFalse(none.sendEntry.exists)
        none.terminate()

        let app = launch(fixture: true)
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        XCTAssertEqual(app.tabBars.buttons.allElementsBoundByIndex.map(\.label), ["Wallet", "Receive", "Send", "Details", "Config"])
        // What shows that a screen is the one shown.
        let screens: [(name: String, mark: XCUIElement)] = [
            ("Wallet", app.staticTexts["dust-balance"]),
            ("Details", app.sectionHeader("last-full")),
            ("Config", app.textFields["address-server"]),
        ]
        func stillShown(_ name: String, _ mark: XCUIElement, after what: String) {
            XCTAssertTrue(mark.waitForExistence(timeout: 5), "\(name) still shown after \(what)")
            XCTAssertTrue(app.tabBars.buttons[name].isSelected, "\(name) still selected after \(what)")
            XCTAssertFalse(app.receiveEntry.isSelected, "Receive selected after \(what)")
            XCTAssertFalse(app.sendEntry.isSelected, "Send selected after \(what)")
            for other in screens where other.name != name {
                XCTAssertFalse(app.tabBars.buttons[other.name].isSelected, "\(other.name) selected after \(what)")
            }
        }
        for (name, mark) in screens {
            tab(app, name)
            stillShown(name, mark, after: "its tap")
            for round in 1...2 {
                app.openReceive()
                XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5), "Receive from \(name), tap \(round)")
                app.buttons["Done"].tap()
                XCTAssertTrue(app.staticTexts["address-shielded"].waitForNonExistence(timeout: 5))
                stillShown(name, mark, after: "Receive \(round)")
            }
            for round in 1...2 {
                app.openSend()
                XCTAssertTrue(app.buttons["send-review"].waitForExistence(timeout: 5), "Send from \(name), tap \(round)")
                app.buttons["Close"].tap()
                XCTAssertTrue(app.buttons["send-review"].waitForNonExistence(timeout: 5))
                stillShown(name, mark, after: "Send \(round)")
            }
        }

        // Logout closes the wallet: the two entries go with it.
        logout(app)
        XCTAssertEqual(app.tabBars.buttons.allElementsBoundByIndex.map(\.label), ["Wallet", "Details", "Config"])
    }

    /// A token's rows: its coins one line each, a coin's details on a tap.
    func testTokenRows() {
        let app = launch(fixture: true)
        let token = el(app, "token-twUSDC")
        XCTAssertTrue(token.waitForExistence(timeout: 20))
        XCTAssertTrue(token.label.contains("twUSDC"))
        XCTAssertTrue(token.label.contains("2 coins, 1 spent"))
        XCTAssertTrue(token.label.contains("13.25"))
        token.tap()
        let coin = el(app, "coin-70001")
        XCTAssertTrue(coin.waitForExistence(timeout: 5))
        XCTAssertTrue(coin.label.contains("12.5"))
        XCTAssertTrue(coin.label.contains("unspent"))
        XCTAssertTrue(el(app, "coin-69990").label.contains("spent"))
        coin.tap()
        XCTAssertTrue(app.staticTexts["70,001"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["to the root of 3,652,800"].exists)
        el(app, "coin-69990").tap()
        XCTAssertTrue(app.staticTexts["height 3,652,700"].waitForExistence(timeout: 5))

        // The Dust chains on a tap.
        app.swipeDown()
        app.staticTexts["dust-balance"].tap()
        XCTAssertTrue(el(app, "chain-1052").waitForExistence(timeout: 5))
    }

    /// The shielded address on Preprod of the BIP-39 test phrase of 16 zero bytes of entropy ("abandon … about"): a
    /// wallet other than the fixture's, to send to. Public, computed by `umbra-sync` from that phrase.
    static let otherAddress = "mn_shield-addr_preprod1ywxc2p9986usecc9xert79afzq4m9x35u62sx0a4e2tc5w6mta5ulwhc432vhrlpnvygfep3pxcdt8tgzfstesrm6tf7hjc5jgpl20g4qnup6"

    /// A field of the Send form: a one-line text field, or the text view a vertical one is.
    func field(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.textViews[id].exists ? app.textViews[id] : app.textFields[id]
    }

    func type(_ app: XCUIApplication, _ id: String, _ text: String) {
        let f = field(app, id)
        // The field takes the keyboard's focus first: a tap at its end alone sometimes left it without (seen on the
        // amount field, beside Max, while another field's keyboard was going).
        f.tap()
        f.clearText()
        f.tap()
        f.typeText(text)
    }

    /// The banner of an incoming coin whose private read is due while following (a delay of 0, the fixture's made-up
    /// following, which never reads): it says the wallet is reading and offers no button; once the wait has passed with
    /// the coin still unread (3 s here, `-UmbraUITestShortReadWait`), it offers Sync now again.
    func testPendingBannerWithAReadDue() {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture", "-UmbraUITestFixtureFollowing", "-UmbraUITestFixtureReadDue",
                               "-UmbraUITestShortReadWait"]
        app.launch()
        let when = app.staticTexts["pending-when"]
        XCTAssertTrue(when.waitForExistence(timeout: 20))
        XCTAssertEqual(when.label, "Seen on the chain by this device's scan; reading its amount privately…")
        XCTAssertEqual(app.staticTexts["pending-what"].label, "1 incoming coin")
        XCTAssertFalse(app.buttons["pending-sync"].exists, "no button while the wallet reads")
        let button = app.buttons["pending-sync"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Sync now once the wait has passed")
        XCTAssertEqual(when.label, "Seen on the chain by this device's scan; its amount is not read yet. Sync now reads it.")
        XCTAssertEqual(button.label, "Sync now")
    }

    /// The banner of incoming coins while following with a delay of 5 blocks before a private read (the fixture's made-up
    /// following: the coin found 2 heights ago), and the status while following.
    func testPendingBannerWhileFollowing() {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture", "-UmbraUITestFixtureFollowing"]
        app.launch()
        let when = app.staticTexts["pending-when"]
        XCTAssertTrue(when.waitForExistence(timeout: 20))
        XCTAssertEqual(when.label, "Seen on the chain by this device's scan; an update reads its amount privately in 3 blocks, or Sync now at once.")
        XCTAssertEqual(app.staticTexts["pending-what"].label, "1 incoming coin")
        XCTAssertTrue(app.buttons["pending-sync"].exists, "Sync now while a delay is left")
        let status = app.buttons["sync-status"]
        XCTAssertTrue(status.label.hasPrefix("Height 3,652,802"), status.label)
        XCTAssertTrue(status.label.hasSuffix("following new heights"), status.label)
        openStatus(app)
        XCTAssertEqual(statusValue(app, "status-socket"), "Yes, connected")
        XCTAssertEqual(statusValue(app, "status-height"), "3,652,802")
    }

    /// The Send form's checks, the review's coins and change, and Send now disabled. Opening Send starts a sync (the
    /// fixture's held 8 s here): the sheet says so, and Review waits for it.
    func testSendForm() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture", "-UmbraUITestFixtureSyncSeconds", "8"]
        app.launch()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        waitForSynced(app)

        // The fixture's own addresses, from Receive.
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5))
        let own = app.staticTexts["address-shielded"].label
        let unshielded = app.staticTexts["address-unshielded"].label
        app.buttons["Done"].tap()

        app.openSend()
        let review = app.buttons["send-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        let problem = app.staticTexts["send-problem"]
        func refused(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
            review.tap()
            XCTAssertTrue(problem.waitForExistence(timeout: 5), file: file, line: line)
            XCTAssertEqual(problem.label, text, file: file, line: line)
        }

        // The sync opening Send started (8 s), and Review pressed during it: it waits, then checks the form.
        let syncing = el(app, "send-sync")
        XCTAssertTrue(syncing.waitForExistence(timeout: 2), "the sync opening Send started")
        XCTAssertTrue(syncing.label.hasPrefix("Syncing: a transfer is built from what this sync reads"), syncing.label)
        review.tap()
        XCTAssertEqual(review.label, "Review, after the sync…")
        XCTAssertFalse(problem.exists, "no review before the sync ends")
        try shot("send-review-waits-for-the-sync")
        XCTAssertTrue(problem.waitForExistence(timeout: 15), "the review after the sync")
        XCTAssertEqual(problem.label, "Give the address to send to.")
        XCTAssertFalse(syncing.exists)
        XCTAssertFalse(el(app, "send-sync-failed").exists)
        XCTAssertEqual(review.label, "Review")
        record("send.txt", "opening Send\tsyncing, Review waited, then: \(problem.label)")

        refused("Give the address to send to.")
        type(app, "send-address", "not an address")
        refused("The address is not a Midnight address.")
        type(app, "send-address", unshielded)
        refused("The address is not a shielded address of Preprod (it starts with mn_addr_preprod).")
        type(app, "send-address", own)
        refused("That is this wallet's own address.")
        type(app, "send-address", Self.otherAddress)
        refused("Give an amount of twUSDC, with at most 6 decimals.")
        type(app, "send-amount", "1.1234567")
        refused("Give an amount of twUSDC, with at most 6 decimals.")
        type(app, "send-amount", "0")
        refused("Give an amount of twUSDC, with at most 6 decimals.")
        type(app, "send-amount", "100")
        refused("The wallet can send 13.25 twUSDC now.")

        // Max: every unit that can be sent now; two coins, no change.
        app.buttons["send-max"].tap()
        XCTAssertEqual(field(app, "send-amount").value as? String, "13.25")
        review.tap()
        XCTAssertTrue(el(app, "review-amount").waitForExistence(timeout: 5))
        XCTAssertTrue(el(app, "review-coins").label.contains("2 coins of 13.25"))
        XCTAssertTrue(el(app, "review-change").label.contains("none"))
        // Send now waits for the prover's material (a clean start holds none), and says so. Both lie below the screen's
        // first rows: brought into view before they are looked for.
        let sendNow = app.buttons["send-now"]
        bring(app, sendNow)
        XCTAssertTrue(sendNow.exists)
        XCTAssertFalse(sendNow.isEnabled)
        let material = el(app, "send-material")
        bring(app, material)
        XCTAssertTrue(material.label.hasPrefix("The prover needs its proving material"), material.label)

        // One coin that holds the amount, and its change.
        app.buttons["send-back"].tap()
        type(app, "send-amount", "1")
        review.tap()
        XCTAssertTrue(el(app, "review-coins").waitForExistence(timeout: 5))
        XCTAssertTrue(el(app, "review-coins").label.contains("1 coin of 12.5"))
        XCTAssertTrue(el(app, "review-change").label.contains("11.5"))
        bring(app, app.buttons["send-now"])
        XCTAssertFalse(app.buttons["send-now"].isEnabled)

        // A comma typed, as a phone's decimal pad gives in many regions: it shows as a dot and is the decimal separator.
        app.buttons["send-back"].tap()
        type(app, "send-amount", "1,5")
        XCTAssertEqual(field(app, "send-amount").value as? String, "1.5")
        review.tap()
        XCTAssertTrue(el(app, "review-coins").waitForExistence(timeout: 5))
        XCTAssertTrue(el(app, "review-amount").label.contains("1.5"), el(app, "review-amount").label)
        XCTAssertTrue(el(app, "review-change").label.contains("11"), el(app, "review-change").label)

        // A token whose coin waits for a sync of its path: it counts, as the transfer syncs the coins it uses before its
        // draft (step Paths, Decision 8 of spec 00105). Back to the form lies below the review's first rows: brought
        // into view before it is tapped.
        bring(app, app.buttons["send-back"])
        app.buttons["send-back"].tap()
        app.buttons["send-token"].tap()
        let eth = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'twETH'")).firstMatch
        XCTAssertTrue(eth.waitForExistence(timeout: 5))
        eth.tap()
        type(app, "send-amount", "0.02")
        refused("The wallet can send 0.01 twETH now.")
        type(app, "send-amount", "0.01")
        review.tap()
        XCTAssertTrue(el(app, "review-coins").waitForExistence(timeout: 5))
        XCTAssertTrue(el(app, "review-coins").label.contains("1 coin of 0.01"), el(app, "review-coins").label)
    }
}

extension XCUIApplication {
    /// Receive's and Send's entries of the tab bar, there while a wallet is open.
    var receiveEntry: XCUIElement { tabBars.buttons["Receive"] }
    var sendEntry: XCUIElement { tabBars.buttons["Send"] }

    /// Opens the Receive sheet over the screen shown: the one place the tests say how.
    func openReceive() {
        receiveEntry.tap()
    }

    /// Opens the Send sheet over the screen shown.
    func openSend() {
        sendEntry.tap()
    }

    /// A section's header on Details (`FoldingSection`), by its key: `last-full`, `last-incremental`, `socket`, `sizes`,
    /// `scan`, `parameters`, `earlier`, `prover`. Its label is what the header shows; its value "Open" or "Folded".
    func sectionHeader(_ key: String) -> XCUIElement {
        buttons["section-\(key)"]
    }

    /// Scrolls until `element` is on the screen clear of the bars: towards the top first, where the sections' headers
    /// are, then down; then by short drags until it is between a sixth and two thirds of the screen's height (a row at
    /// the foot of a list can be in view and still under the tab bar, where a tap does not reach it).
    func reveal(_ element: XCUIElement) {
        for _ in 0..<6 where !element.exists { swipeDown() }
        for _ in 0..<14 where !element.exists { swipeUp() }
        for _ in 0..<8 {
            guard element.exists else { return }
            let y = element.frame.midY, height = frame.height
            if y > height / 6 && y < height * 2 / 3 { return }
            let start = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y >= height * 2 / 3 ? 0.3 : 0.7)))
            if element.exists && abs(element.frame.midY - y) < 1 { return }
        }
    }

    /// Scrolls a section's header of Details into view.
    func revealSection(_ key: String) {
        reveal(sectionHeader(key))
    }

    /// Opens a section of Details, the one way the tests do: its header scrolled into view and tapped, unless the section
    /// is open already.
    func openSection(_ key: String, file: StaticString = #filePath, line: UInt = #line) {
        setSection(key, open: true, file: file, line: line)
    }

    /// Folds a section of Details.
    func closeSection(_ key: String, file: StaticString = #filePath, line: UInt = #line) {
        setSection(key, open: false, file: file, line: line)
    }

    private func setSection(_ key: String, open: Bool, file: StaticString, line: UInt) {
        let header = sectionHeader(key)
        reveal(header)
        XCTAssertTrue(header.waitForExistence(timeout: 5), "the section \(key)", file: file, line: line)
        let wanted = open ? "Open" : "Folded"
        if header.value as? String != wanted { header.tap() }
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", wanted), object: header)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 5), .completed, "the section \(key) \(wanted)", file: file, line: line)
    }
}

extension XCUIElement {
    /// Empties a text field or view: puts the caret after its text (a tap at its end) and deletes every character. A
    /// text longer than the field (the public server's address) is cut off on the screen, and the tap can put the caret
    /// before its last characters: what is left is deleted again, the caret then at its end.
    func clearText() {
        for _ in 0..<3 {
            guard let text = value as? String, !text.isEmpty, text != placeholderValue else { return }
            coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.85)).tap()
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count + 4))
        }
    }
}
