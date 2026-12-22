// Sending NIGHT and other unshielded tokens from the app (spec 00099, Part 3), as UI tests:
//
// - `testUnshieldedSendForm`, on the fixture wallet (made-up outputs, no request sent): with the Wallet screen's switch
//   turned off, Send offers the shielded tokens only and says why; with it on, the unshielded tokens are offered as
//   such, the form asks for an unshielded address with no address book, checks it, leaves out the output a transfer
//   already sent spends, and reviews the outputs a transfer would spend, with one proof to make.
// - `testUnshieldedSendAccepted`, on the transfer fixture's made-up NIGHT outputs against the stand-in node (`SEND=1`):
//   build, the chain against the node, one proof, the check before the node, the node's verdict and the submission; the
//   output pending on the Wallet screen; the record in Details; a sync where the height arrives (the output spent, the
//   change a new output, the record settled); the same after a relaunch.
// - `testUnshieldedSendRefused`: a NIGHT transfer of three outputs with change, refused by the draft before any proof
//   (it costs more to dismiss than the ledger allows: spec 00099, decision 3), with what one transfer can send: nothing
//   proved, nothing submitted, nothing marked, no record. Then one the node takes and then refuses: the mark off, the
//   record refused.
//
// The stand-in node keeps what it is sent and passes nothing on: no real node is reached. What each test read goes to
// `CHECKS/send.txt`, its screenshots to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    /// An unshielded address of the transfer fixture's network that is not its wallet's: the public test phrase's
    /// (`abandon … about`) on `local-test`.
    static let fixtureUnshieldedRecipient = "mn_addr_local-test1dwv2rta0a2skyhrvukaw2q9r2sq6yc4jhj63rf7afxpkrrv6g35qua0hfz"
    /// The same phrase's unshielded address on Preprod: not the fixture wallet's.
    static let preprodUnshieldedRecipient = "mn_addr_preprod1dwv2rta0a2skyhrvukaw2q9r2sq6yc4jhj63rf7afxpkrrv6g35q49ekgd"

    /// Send's token chosen by the start of its option's text, as the menu lists it.
    func chooseSendToken(_ app: XCUIApplication, _ prefix: String) {
        app.buttons["send-token"].tap()
        let option = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), prefix)
        option.tap()
    }

    /// The Wallet screen's switch on (as from the first sync), on the transfer fixture: its made-up NIGHT outputs show.
    func readUnshieldedOnTheTransferFixture(_ app: XCUIApplication) {
        tab(app, "Wallet")
        setSwitch(app, "unshielded-switch", true)
        let night = el(app, "unshielded-token-NIGHT")
        XCTAssertTrue(night.waitForExistence(timeout: 30), "the NIGHT row")
        bring(app, night)
        XCTAssertTrue(night.label.contains("4 outputs") && night.label.contains("9"), night.label)
    }

    /// The Send form for `amount` NIGHT to the fixture's unshielded recipient, then Review.
    func reviewUnshieldedTransfer(_ app: XCUIApplication, amount: String) {
        app.openSend()
        let review = app.buttons["send-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        chooseSendToken(app, "NIGHT (unshielded)")
        type(app, "send-address", Self.fixtureUnshieldedRecipient)
        type(app, "send-amount", amount)
        review.tap()
        XCTAssertTrue(el(app, "review-amount").waitForExistence(timeout: 5), "the review")
    }

    /// The NIGHT output of `value` (as the screen writes it) on the Wallet screen, the NIGHT row opened.
    func nightOutput(_ app: XCUIApplication, _ value: String) -> XCUIElement {
        tab(app, "Wallet")
        let night = el(app, "unshielded-token-NIGHT")
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        let output = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'output-' AND label BEGINSWITH %@", value + ",")).firstMatch
        if !output.exists {
            bring(app, night)
            night.tap()
        }
        bring(app, output)
        return output
    }

    /// The line of that output.
    func nightOutputLine(_ app: XCUIApplication, _ value: String) -> String {
        let output = nightOutput(app, value)
        return output.exists ? output.label : "absent"
    }

    // MARK: - the tests

    func testUnshieldedSendForm() throws {
        // The switch turned off: the shielded tokens alone, and why.
        let off = launch(fixture: true)
        XCTAssertTrue(el(off, "token-twUSDC").waitForExistence(timeout: 20))
        setSwitch(off, "unshielded-switch", false)
        XCTAssertTrue(el(off, "unshielded-off").waitForExistence(timeout: 30), "turned off")
        waitForSynced(off)
        off.openSend()
        // Under Review, at the form's foot.
        XCTAssertTrue(off.buttons["send-review"].waitForExistence(timeout: 5))
        let note = el(off, "send-unshielded-off")
        bring(off, note)
        XCTAssertTrue(note.waitForExistence(timeout: 5), "the note on unshielded tokens")
        XCTAssertGreaterThan(note.frame.minY, off.buttons["send-review"].frame.maxY, "below Review")
        XCTAssertTrue(note.label.contains("are not read, so they are not offered here"), note.label)
        off.buttons["send-token"].tap()
        let usdc = off.buttons.matching(NSPredicate(format: "label BEGINSWITH 'twUSDC'")).firstMatch
        XCTAssertTrue(usdc.waitForExistence(timeout: 5))
        XCTAssertFalse(off.buttons.matching(NSPredicate(format: "label CONTAINS '(unshielded)'")).firstMatch.exists)
        usdc.tap()
        record("send.txt", "unshielded off\t\(note.label)")
        try shot("send-unshielded-off")
        off.terminate()

        // On: NIGHT and the other token offered, as unshielded.
        let app = try launchFixtureReadingUnshielded()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        waitForSynced(app)
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5))
        let ownShielded = app.staticTexts["address-shielded"].label
        let ownUnshielded = app.staticTexts["address-unshielded"].label
        app.buttons["Done"].tap()

        app.openSend()
        let review = app.buttons["send-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertFalse(el(app, "send-unshielded-off").exists)
        let problem = app.staticTexts["send-problem"]
        func refused(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
            review.tap()
            XCTAssertTrue(problem.waitForExistence(timeout: 15), file: file, line: line)
            XCTAssertEqual(problem.label, text, file: file, line: line)
        }
        // A shielded token first: the address book is offered.
        XCTAssertTrue(app.buttons["send-address-book"].waitForExistence(timeout: 5), "the book, for a shielded token")
        // A section's header may be drawn in capitals: compared without case.
        XCTAssertTrue(el(app, "send-address-label").label.lowercased().contains("a shielded address"), el(app, "send-address-label").label)
        app.buttons["send-token"].tap()
        let other = app.buttons.matching(NSPredicate(format: "label CONTAINS '(unshielded): 42 available'")).firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 5), "the other unshielded token")
        let night = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'NIGHT (unshielded): 4,000 available'")).firstMatch
        XCTAssertTrue(night.exists, "NIGHT: the output a transfer already sent spends is not counted")
        record("send.txt", "unshielded choices\t\(night.label)\t\(other.label)")
        try shot("send-unshielded-choices")
        night.tap()

        XCTAssertTrue(el(app, "send-address-label").label.lowercased().contains("an unshielded address"), el(app, "send-address-label").label)
        XCTAssertEqual(app.textFields["send-address"].placeholderValue, "mn_addr_preprod1…")
        XCTAssertFalse(app.buttons["send-address-book"].exists, "no address book for an unshielded address")
        refused("Give the address to send to.")
        type(app, "send-address", "not an address")
        refused("The address is not a Midnight address.")
        type(app, "send-address", ownShielded)
        refused("The address is not an unshielded address of Preprod (it starts with mn_shield-addr_preprod).")
        type(app, "send-address", ownUnshielded)
        refused("That is this wallet's own address.")
        type(app, "send-address", Self.preprodUnshieldedRecipient)
        refused("Give an amount of NIGHT, with at most 6 decimals.")
        type(app, "send-amount", "4500")
        refused("The wallet can send 4,000 NIGHT now (the rest is in a transfer sent and not seen yet).")
        app.buttons["send-max"].tap()
        XCTAssertEqual(field(app, "send-amount").value as? String, "4000")

        type(app, "send-amount", "1000")
        review.tap()
        XCTAssertTrue(el(app, "review-amount").waitForExistence(timeout: 5))
        // The amount and its symbol are two texts of one identifier.
        XCTAssertTrue(el(app, "review-amount").label.contains("1,000"), el(app, "review-amount").label)
        XCTAssertTrue(app.staticTexts.matching(identifier: "review-amount").matching(NSPredicate(format: "label == 'NIGHT'")).firstMatch.exists,
                      "the review's symbol")
        // Read before the list scrolls: a row out of view is not in the tree.
        let outputs = el(app, "review-outputs").label
        let change = el(app, "review-change").label
        XCTAssertTrue(outputs.contains("1 output of 4,000"), outputs)
        XCTAssertTrue(change.contains("3,000"), change)
        XCTAssertFalse(el(app, "review-coins").exists)
        let signed = app.staticTexts["this wallet's unshielded key"]
        bring(app, signed)
        XCTAssertTrue(signed.exists, "signed with")
        let estimate = el(app, "send-estimate")
        centre(app, estimate)
        XCTAssertTrue(estimate.label.hasPrefix("Sending proves 1 proof on this device"), estimate.label)
        record("send.txt", "unshielded review\t\(outputs)\t\(change)\t\(estimate.label)")
        try shot("send-unshielded-review")
    }

    func testUnshieldedSendAccepted() throws {
        let submitted = submissions()
        // The Dust chain's paths wait (`-UmbraUITestPathsWait`): step Paths syncs them before the draft (Decision 8 of
        // spec 00105).
        let app = launchTransferFixture(extra: ["-UmbraUITestPathsWait"])
        try configureSending(app, node: "/accept")
        readUnshieldedOnTheTransferFixture(app)
        let spent = nightOutput(app, "1.5")
        XCTAssertTrue(spent.label.contains("unspent"), spent.label)
        let key = String(spent.identifier.dropFirst("output-".count))
        try shot("unshielded-fixture-outputs")

        reviewUnshieldedTransfer(app, amount: "1.2")
        XCTAssertTrue(el(app, "review-outputs").label.contains("1 output of 1.5"), el(app, "review-outputs").label)
        XCTAssertTrue(el(app, "review-change").label.contains("0.3"), el(app, "review-change").label)
        materialFromTheReview(app)
        try shot("unshielded-review-ready")

        let steps = ["paths", "build", "chain", "prove", "check", "verdict", "submit"]
        // No step is photographed running: the helper's swipes while it looks for one can move the outcome, which the
        // sheet scrolls to once, out of view. Each step's line is read after the outcome.
        let outcome = try sendNow(app, prefix: "unshielded-")
        XCTAssertTrue(outcome.hasPrefix("Accepted: finalized in block 1,001. Its outputs show as sent until the wallet sees them spent."), outcome)
        let hash = el(app, "transfer-hash").label
        XCTAssertNotNil(hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression), hash)
        try shot("unshielded-accepted")
        // Step Paths first, while the sheet shows its top: the steps after it scroll it out of view.
        XCTAssertTrue(stepLine(app, "paths").contains("1 sync for the paths of the coins and Dust the transfer uses"), stepLine(app, "paths"))
        for step in steps {
            XCTAssertTrue(stepLine(app, step).contains(": done"), stepLine(app, step))
        }
        XCTAssertEqual(stepLine(app, "root"), "absent", "no Zswap root: no shielded path is involved")
        XCTAssertTrue(stepLine(app, "prove").contains("1 proof"), stepLine(app, "prove"))
        XCTAssertTrue(stepLine(app, "check").contains("well formed"), stepLine(app, "check"))
        XCTAssertTrue(stepLine(app, "chain").contains("genesis"), stepLine(app, "chain"))
        XCTAssertEqual(submissions() - submitted, 1)
        app.buttons["send-close"].tap()

        // The output it spends, pending; the record in Details.
        XCTAssertTrue(nightOutputLine(app, "1.5").contains("sent, not seen yet"), nightOutputLine(app, "1.5"))
        XCTAssertTrue(nightOutputLine(app, "2").contains("unspent"), nightOutputLine(app, "2"))
        try shot("unshielded-wallet-pending")
        var rows = transfersSent(app)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].hasPrefix("1.2 NIGHT unshielded to \(Self.fixtureUnshieldedRecipient)"), rows.first ?? "")
        XCTAssertTrue(rows[0].contains("finalized") && rows[0].contains("height 1001") && rows[0].contains("hash \(hash)"), rows[0])
        XCTAssertTrue(rows[0].contains("outputs \(key)") && rows[0].contains("change 300000"), rows[0])
        record("send.txt", "unshielded details\t\(rows[0])")
        try shot("unshielded-details")

        // The height that holds it arrives: the output spent, the change a new output, the record settled.
        fixtureSync(app)
        let after = nightOutputLine(app, "1.5")
        XCTAssertTrue(after.contains("spent") && !after.contains("unspent") && !after.contains("sent, not seen yet"), after)
        let change = nightOutputLine(app, "0.3")
        XCTAssertTrue(change.contains("unspent"), change)
        record("send.txt", "unshielded arrived\t\(after)\t\(change)")
        try shot("unshielded-wallet-spent-change")
        rows = transfersSent(app)
        XCTAssertTrue(rows[0].contains("settled spent"), rows[0])

        // A new launch: the record and the outputs as they were.
        app.terminate()
        let again = launchTransferFixture(reset: false)
        rows = transfersSent(again)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].contains("hash \(hash)") && rows[0].contains("settled spent"), rows.first ?? "")
        let kept = nightOutputLine(again, "1.5")
        XCTAssertTrue(kept.contains("spent") && !kept.contains("unspent"), kept)
        XCTAssertTrue(nightOutputLine(again, "0.3").contains("unspent"))
        record("send.txt", "unshielded relaunch\t\(rows[0])")
    }

    func testUnshieldedSendRefused() throws {
        let submitted = submissions()
        let validated = validations()
        let app = launchTransferFixture()
        try configureSending(app, node: "/taken-then-invalid")
        readUnshieldedOnTheTransferFixture(app)

        // Three outputs with change: the draft refuses it before any proof, with what one transfer can send (decision 3).
        reviewUnshieldedTransfer(app, amount: "8.2")
        XCTAssertTrue(el(app, "review-outputs").label.contains("3 outputs of 8.5"), el(app, "review-outputs").label)
        XCTAssertTrue(el(app, "review-change").label.contains("0.3"), el(app, "review-change").label)
        materialFromTheReview(app)
        let outcome = try sendNow(app, prefix: "unshielded-dismiss-")
        XCTAssertEqual(outcome, "The transfer could not be built: spending 3 outputs, this transfer would take 16.023ms to dismiss, more "
            + "than the 15.000ms the ledger allows for its size: one transfer can send any amount up to 7 NIGHT. Nothing was submitted.")
        XCTAssertTrue(stepLine(app, "build").contains(": failed"), stepLine(app, "build"))
        XCTAssertEqual(stepLine(app, "prove"), "absent", "nothing is proved")
        XCTAssertEqual(stepLine(app, "check"), "absent")
        XCTAssertEqual(stepLine(app, "verdict"), "absent", "the node is not asked")
        try shot("unshielded-refused-by-the-draft")
        XCTAssertEqual(submissions() - submitted, 0)
        XCTAssertEqual(validations() - validated, 0)
        app.buttons["send-close"].tap()
        for value in ["5", "2", "1.5"] {
            XCTAssertTrue(nightOutputLine(app, value).contains("unspent"), nightOutputLine(app, value))
        }
        XCTAssertEqual(transfersSent(app).count, 0, "no record for a transfer never submitted")

        // Taken by the node, then refused: the mark off, the record refused.
        reviewUnshieldedTransfer(app, amount: "1.2")
        let refused = try sendNow(app, prefix: "unshielded-refused-")
        XCTAssertTrue(refused.hasPrefix("The node refused the transaction: the node reports the transaction as invalid. No output is marked spent."),
                      refused)
        XCTAssertEqual(submissions() - submitted, 1)
        app.buttons["send-close"].tap()
        XCTAssertTrue(nightOutputLine(app, "1.5").contains("unspent"), nightOutputLine(app, "1.5"))
        let rows = transfersSent(app)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].contains("refused") && rows[0].contains("reason the node reports the transaction as invalid"), rows.first ?? "")
        XCTAssertTrue(rows[0].contains("1.2 NIGHT unshielded"), rows[0])
        record("send.txt", "unshielded refused\t\(rows[0])")
        try shot("unshielded-details-refused")
    }
}
