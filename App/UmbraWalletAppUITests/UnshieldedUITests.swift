// The unshielded tokens on the screens (spec 00099, part 2), as UI tests on the simulator.
//
// On the fixture wallet (made-up outputs, no request sent): the Wallet screen's switch, off at first with what the server
// would learn, and with it on a row a token type, its outputs (unspent, sent and not seen yet, spent) and an output's
// figures; what Details and Receive say in each state; a server that does not serve the unshielded module, a read that
// failed, and a server that serves the unshielded module alone.
//
// Through the stand-in server, with the wallet of the public BIP-39 test phrase: nothing under `/unshielded/` is asked
// and no subscription names the topic while the switch is off; turned on, the wallet asks `/unshielded/outputs` and
// `/unshielded/changes` with its address as Bech32m text and subscribes to `unshielded.changes` on the socket it holds;
// a return from the background sends the subscription again and reads the changes; a made-up frame of that topic that
// cannot be read makes it read the changes again; a failed read shows its reason and
// leaves the shielded tokens and the Dust as they were; and a server without the module shows as not served. The names
// on the wire are written out here, not built from the app's own.

import XCTest

extension UmbraWalletAppUITests {
    /// The fixture wallet with the switch on from the start, as a configuration saved with it on, and the fixture's case
    /// of the unshielded outputs (`notServed`, `problem`, `alone`; empty: a read that passed).
    func launchFixtureReadingUnshielded(_ state: String = "") throws -> XCUIApplication {
        let saved = try JSONSerialization.data(withJSONObject: ["unshielded": true])
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture", "-umbra-wallet-config", "<" + saved.map { String(format: "%02x", $0) }.joined() + ">"]
            + (state.isEmpty ? [] : ["-UmbraUITestFixtureUnshielded", state])
        app.launch()
        return app
    }

    /// The first element whose identifier starts with `prefix` and whose label contains `text`.
    func element(_ app: XCUIApplication, identifierPrefix prefix: String, labelContains text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", prefix, text)).firstMatch
    }

    /// The text Receive shows over the unshielded address.
    func receiveUnshieldedText(_ app: XCUIApplication) -> String {
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-unshielded"].waitForExistence(timeout: 5))
        let text = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Night and other unshielded tokens.'")).firstMatch
        let label = text.exists ? text.label : ""
        app.buttons["Done"].tap()
        return label
    }

    /// The header of Details' "Unshielded outputs", with what it says under its name.
    func unshieldedHeader(_ app: XCUIApplication) -> String {
        tab(app, "Details")
        let header = app.sectionHeader("unshielded")
        app.reveal(header)
        XCTAssertTrue(header.waitForExistence(timeout: 5), "Details' Unshielded outputs")
        return header.label
    }

    /// The switch is off at first and says what turning it on tells the server; turned on, the section shows one row a
    /// token type and its outputs, Details and Receive follow, and turned off again nothing of them shows.
    func testUnshieldedSwitchAndRows() {
        let app = launch(fixture: true)
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        let toggle = app.switches["unshielded-switch"]
        bring(app, toggle)
        XCTAssertEqual(toggle.value as? String, "0", "off until it is turned on")
        let off = el(app, "unshielded-off")
        XCTAssertTrue(off.exists)
        XCTAssertTrue(off.label.contains("each read names this wallet's unshielded address to the server"), off.label)
        XCTAssertTrue(off.label.contains("Nothing of the shielded tokens or the Dust is in those requests."), off.label)
        XCTAssertFalse(el(app, "unshielded-token-NIGHT").exists)
        XCTAssertTrue(receiveUnshieldedText(app).contains("This wallet does not read them"))
        XCTAssertTrue(unshieldedHeader(app).contains("Not read: off on the Wallet screen"))

        tab(app, "Wallet")
        setSwitch(app, "unshielded-switch", true)
        let night = el(app, "unshielded-token-NIGHT")
        XCTAssertTrue(night.waitForExistence(timeout: 30), "the NIGHT row after the switch's sync")
        bring(app, night)
        XCTAssertTrue(night.label.contains("2 outputs, 1 spent, 1 sent and not seen yet"), night.label)
        XCTAssertTrue(night.label.contains("5,000"), night.label)
        let other = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'unshielded-token-' AND identifier != 'unshielded-token-NIGHT'")).firstMatch
        XCTAssertTrue(other.exists, "a row a token type: NIGHT and one other")
        XCTAssertTrue(other.label.contains("1 output"), other.label)
        XCTAssertTrue(other.label.hasSuffix("42"), "the other type, in base units: \(other.label)")
        XCTAssertTrue(el(app, "unshielded-on").label.contains("is asked for this wallet's unshielded address, in the clear"))
        let lastRead = el(app, "unshielded-wallet-read")
        XCTAssertTrue(lastRead.label.hasPrefix("Read at "), lastRead.label)
        XCTAssertTrue(lastRead.label.contains("UTC, at height 3,652,800."), lastRead.label)
        // The shielded token of the same screen is not the unshielded one.
        XCTAssertTrue(el(app, "token-twUSDC").exists)

        night.tap()
        let unspent = element(app, identifierPrefix: "output-", labelContains: "4,000")
        XCTAssertTrue(unspent.waitForExistence(timeout: 5))
        XCTAssertTrue(unspent.label.contains("unspent"), unspent.label)
        let pending = element(app, identifierPrefix: "output-", labelContains: "1,000")
        XCTAssertTrue(pending.label.contains("sent, not seen yet"), pending.label)
        let spent = element(app, identifierPrefix: "output-", labelContains: "250")
        XCTAssertTrue(spent.label.contains("spent"), spent.label)
        bring(app, spent)
        centre(app, spent)
        spent.tap()
        XCTAssertTrue(app.staticTexts["height 3,650,800, transaction 1"].waitForExistence(timeout: 5), "where it was created")
        XCTAssertTrue(app.staticTexts["height 3,652,700, transaction 2"].exists, "where it was spent")
        XCTAssertTrue(app.staticTexts["number 0 of the intent"].exists)

        // The fixture does not follow: what arrives shows at the next sync.
        XCTAssertTrue(receiveUnshieldedText(app).contains("What arrives shows on the Wallet screen at the next sync."))
        XCTAssertTrue(unshieldedHeader(app).contains("4 outputs at height 3,652,800"))
        app.openSection("unshielded")
        let served = el(app, "unshielded-served")
        app.reveal(served)
        XCTAssertEqual(served.label, "yes")
        XCTAssertEqual(el(app, "unshielded-held").label, "4, 3 unspent")
        XCTAssertTrue(el(app, "unshielded-last-read").label.contains("every output, then the changes since, 4 rows in 2 pages"))
        XCTAssertEqual(el(app, "unshielded-topic").label, "not subscribed")

        tab(app, "Wallet")
        setSwitch(app, "unshielded-switch", false)
        XCTAssertTrue(el(app, "unshielded-off").waitForExistence(timeout: 30))
        XCTAssertFalse(el(app, "unshielded-token-NIGHT").exists)
    }

    /// Each part alone: a server that does not serve the unshielded module leaves the shielded tokens and the Dust as
    /// they are; a read that failed keeps the outputs of the read before it; a server that serves the unshielded module
    /// alone shows them, and says of the two others that they are not served.
    func testUnshieldedStatesOfAServer() throws {
        let absent = try launchFixtureReadingUnshielded("notServed")
        XCTAssertTrue(el(absent, "token-twUSDC").waitForExistence(timeout: 20))
        XCTAssertEqual(absent.staticTexts["dust-balance"].label, "50,000")
        let notServed = el(absent, "unshielded-not-served")
        bring(absent, notServed)
        XCTAssertTrue(notServed.label.hasPrefix("This server does not serve unshielded tokens (its module mod-unshielded answers not found)."), notServed.label)
        XCTAssertEqual(absent.switches["unshielded-switch"].value as? String, "1")
        XCTAssertFalse(absent.staticTexts["problem"].exists, "not an error")
        XCTAssertTrue(receiveUnshieldedText(absent).contains("This server does not serve them"))
        XCTAssertTrue(unshieldedHeader(absent).contains("Not served by this server"))
        absent.terminate()

        let failed = try launchFixtureReadingUnshielded("problem")
        XCTAssertTrue(el(failed, "token-twUSDC").waitForExistence(timeout: 20))
        let problem = el(failed, "unshielded-problem")
        bring(failed, problem)
        XCTAssertTrue(problem.label.hasPrefix("The unshielded outputs could not be read: HTTP 500"), problem.label)
        XCTAssertTrue(problem.label.contains("The outputs below are of height 3,652,790"), problem.label)
        let kept = el(failed, "unshielded-token-NIGHT")
        bring(failed, kept)
        XCTAssertTrue(kept.label.contains("5,000"), "the outputs of the read before it")
        XCTAssertFalse(failed.staticTexts["problem"].exists, "the shielded tokens' and the Dust's sync did not fail")
        XCTAssertTrue(failed.buttons["sync-status"].label.hasPrefix("Height 3,652,800"), failed.buttons["sync-status"].label)
        failed.terminate()

        let alone = try launchFixtureReadingUnshielded("alone")
        let night = el(alone, "unshielded-token-NIGHT")
        XCTAssertTrue(night.waitForExistence(timeout: 20), "the unshielded tokens of a server with no sync module")
        XCTAssertTrue(el(alone, "dust-not-served").exists)
        XCTAssertTrue(el(alone, "dust-not-served").label.contains("This server does not serve mod-dust"))
        XCTAssertTrue(el(alone, "shielded-not-served").exists)
        XCTAssertFalse(el(alone, "first-sync-title").exists, "not held at the first sync's screen")
        // The unshielded rows' own height: no module the server does not serve gives the status its height.
        XCTAssertTrue(alone.buttons["sync-status"].label.hasPrefix("Height 3,652,797"), alone.buttons["sync-status"].label)
    }

    /// The switch belongs to the open wallet and its server: Restore Default Settings leaves it as it is; a move to
    /// another server at Save Changes and Sync turns it off; after Logout, the next wallet opened finds it off.
    func testUnshieldedSwitchEndsWithTheWalletOrItsServer() {
        let app = launch(fixture: true)
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        setSwitch(app, "unshielded-switch", true)
        XCTAssertTrue(el(app, "unshielded-token-NIGHT").waitForExistence(timeout: 30), "the NIGHT row after the switch's sync")

        tab(app, "Config")
        let defaults = app.buttons["defaults"]
        bring(app, defaults)
        defaults.tap()
        XCTAssertTrue(app.staticTexts["config-notice"].waitForExistence(timeout: 5))
        tab(app, "Wallet")
        let toggle = app.switches["unshielded-switch"]
        bring(app, toggle)
        XCTAssertEqual(toggle.value as? String, "1", "Restore Default Settings leaves the switch on")

        tab(app, "Config")
        let field = app.textFields["address-server"]
        bring(app, field)
        // In the middle of the screen: at its top the field can be under the navigation bar, where a tap does not reach it.
        centre(app, field)
        field.clearText()
        field.tap()
        field.typeText("http://127.0.0.1:1\n")
        save(app, expect: "Saved and synced.")
        tab(app, "Wallet")
        bring(app, toggle)
        XCTAssertEqual(toggle.value as? String, "0", "another server: the switch off")
        XCTAssertTrue(el(app, "unshielded-off").exists)
        XCTAssertFalse(el(app, "unshielded-token-NIGHT").exists)

        setSwitch(app, "unshielded-switch", true)
        XCTAssertTrue(el(app, "unshielded-token-NIGHT").waitForExistence(timeout: 30), "on again, at the new server")
        logout(app)
        restore(app, Self.publicPhrase)
        bring(app, toggle)
        XCTAssertEqual(toggle.value as? String, "0", "the next wallet opened finds the switch off")
        XCTAssertTrue(el(app, "unshielded-off").exists)
        XCTAssertFalse(el(app, "unshielded-token-NIGHT").exists)
    }

    /// The wallet of the public phrase through the stand-in: nothing of the unshielded part is asked while the switch is
    /// off; turned on, the routes and the topic are asked by their names with the wallet's address; a return from the
    /// background subscribes again and reads the changes; a frame of the topic that cannot be read is answered by a read
    /// of the changes; a failed read and a server without the module each show
    /// in the section, with the rest of the wallet as it was.
    func testUnshieldedThroughTheStandIn() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        addTeardownBlock { [self] in
            control("clear")
            control("made-up", body: #"{"on":true}"#)
        }
        let before = received("/unshielded/")
        restore(app, Self.publicPhrase)
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-unshielded"].waitForExistence(timeout: 5))
        // The address as the screen breaks it, without the breaks.
        let address = app.staticTexts["address-unshielded"].label.replacingOccurrences(of: "\u{200B}", with: "")
        app.buttons["Done"].tap()
        XCTAssertTrue(address.hasPrefix("mn_addr_preprod1"), address)
        let subscription = #"{"type":"subscribe","topics":{"unshielded.changes":{"address":[""# + address + #""]}}}"#
        // Off: the first sync and the following asked nothing that names the address.
        XCTAssertEqual(received("/unshielded/"), before, "no request under /unshielded/ while the switch is off")
        XCTAssertEqual(frames(subscription), 0, "no subscription to unshielded.changes while the switch is off")
        bring(app, el(app, "unshielded-off"))
        XCTAssertTrue(el(app, "unshielded-off").exists, "the section says it is off")

        // On: one sync reads every output, then the changes since; the socket opened after it carries the subscription.
        setSwitch(app, "unshielded-switch", true)
        let read = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'no-outputs' OR identifier BEGINSWITH 'unshielded-token-'")).firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: Self.syncTimeout), "the unshielded rows, or that there is none")
        waitForSynced(app)
        let outputs = "^/unshielded/outputs\\?address=\(address)(&cursor=[^&]+)?$"
        let changes = "^/unshielded/changes\\?address=\(address)&since=[0-9]+(&cursor=[^&]+)?$"
        XCTAssertGreaterThanOrEqual(received(match: outputs), 1, "GET /unshielded/outputs?address=<Bech32m text>")
        XCTAssertGreaterThanOrEqual(received(match: changes), 1, "GET /unshielded/changes?address=<Bech32m text>&since=<height>")
        XCTAssertEqual(received("/mod-unshielded"), 0, "nothing under the module's name")
        XCTAssertTrue(poll(60) { frames(subscription) >= 1 }, "the subscription to unshielded.changes, on the socket the wallet holds")
        XCTAssertFalse(app.staticTexts["unshielded-problem"].exists)
        XCTAssertTrue(unshieldedHeader(app).contains("at height 3,"), "Details names the height read")
        app.openSection("unshielded")
        let topic = el(app, "unshielded-topic")
        app.reveal(topic)
        XCTAssertEqual(el(app, "unshielded-served").label, "yes")
        XCTAssertTrue(poll(90) { topic.label == "subscribed, in step" }, "the topic subscribed and the rows in step: \(topic.label)")

        // A frame of the topic that cannot be read: the wallet reads the changes by the route. The stand-in's own made-up
        // frames are stopped first, so the read is this frame's.
        control("made-up", body: #"{"on":false}"#)
        Thread.sleep(forTimeInterval: 8)
        // A return from the background: the socket, closed when the app left the foreground, opens again; the subscription
        // is sent again and the changes since the height held are read, with no sync asked for.
        let sent = frames(subscription)
        let asked = received(match: changes)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 4)
        app.activate()
        XCTAssertTrue(poll(60) { frames(subscription) > sent }, "the subscription sent again on the socket opened at the return")
        XCTAssertTrue(poll(60) { received(match: changes) > asked }, "the changes read at the return")
        XCTAssertTrue(poll(90) { topic.label == "subscribed, in step" }, "in step again after the return: \(topic.label)")
        Thread.sleep(forTimeInterval: 8)
        let settled = received(match: changes)
        let malformed = #"{"type":"height","height":"1","hash":"0x00","messages":[{"topic":"unshielded.changes","value":{"address":""# + address
            + #"","created":[{"intentHash":"not a hash"}],"spent":"none"}}]}"#
        control("frame", body: malformed)
        XCTAssertTrue(poll(60) { received(match: changes) > settled }, "a read of the changes after the frame that cannot be read")
        XCTAssertFalse(app.staticTexts["unshielded-problem"].exists, "the frame is not a failure of the wallet")

        // A read that fails: its reason in the section, the shielded tokens and the Dust as they were.
        tab(app, "Wallet")
        control("fail", body: #"{"prefix":"/unshielded/"}"#)
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        let problem = el(app, "unshielded-problem")
        XCTAssertTrue(poll(Self.syncTimeout) { bring(app, problem); return problem.exists }, "the failed read's reason")
        XCTAssertTrue(problem.label.hasPrefix("The unshielded outputs could not be read: "), problem.label)
        XCTAssertFalse(app.staticTexts["problem"].exists, "the sync of the shielded tokens and the Dust did not fail")
        XCTAssertTrue(app.buttons["sync-status"].label.hasPrefix("Height 3,"), app.buttons["sync-status"].label)
        // The server answers again: the wallet's next read, about every 10 seconds after a failure, clears it.
        control("clear")
        XCTAssertTrue(poll(90) { !problem.exists }, "the read after the failure passed")

        // A server without the module: its routes answer 404 and its topic is refused; the section says so.
        control("absent", body: #"{"prefix":"/unshielded/","topic":"unshielded.changes"}"#)
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        let notServed = el(app, "unshielded-not-served")
        XCTAssertTrue(poll(Self.syncTimeout) { bring(app, notServed); return notServed.exists }, "the section says the module is not served")
        XCTAssertFalse(app.staticTexts["problem"].exists, "not an error")
        XCTAssertTrue(app.buttons["sync-status"].label.hasPrefix("Height 3,"), app.buttons["sync-status"].label)
        control("clear")
        logout(app)
    }
}
