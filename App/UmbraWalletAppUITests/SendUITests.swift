// Sending from the app (plan 00068, phase 5), as UI tests on the transfer fixture (`-UmbraUITestTransferFixture`: a
// made-up chain whose transactions a native ledger verifier accepts) against a stand-in node on 127.0.0.1
// (`scripts/stand-in-node.mjs`, started by `scripts/ui-test.sh` with `SEND=1`; its address reaches the tests as
// `NODE_STAND_IN`, a path choosing how it answers) and the proving material's stand-in source (`MATERIAL_STAND_IN`). No
// real node is reached: the stand-in keeps what it was sent in `OUT/node-kept/` and its log in `OUT/node.jsonl`, which
// the tests read, and a verifier outside the app reads after them (`runs/5/tools/verify-sent.mjs`).
//
// - `testSendAccepted`: the material missing, its download, the review's estimate; the coins' paths waiting
//   (`-UmbraUITestPathsWait`), synced at step Paths before the draft (Decision 8 of spec 00105); build, root, prove,
//   verdict and submit, each running and done; accepted and finalized; the coins pending on the Wallet screen; Transfers sent in
//   Details; a sync where the height arrives (the coins spent, the change); the record after a relaunch, gone after Full
//   Sync and after Logout.
// - `testSendRefused`: refused at the submission after the node took it (no coin stays marked; the record says
//   refused), and refused by the node's verdict (nothing submitted, no record).
// - `testSendNodeDoesNotAnswer`: a node that never answers, a port where nothing listens, a node that does not answer
//   the submission.
// - `testSendProofFails`: the room iOS reports below what a proof needs (`-UmbraUITestProverRoom 400`).
// - `testSendNeedsTheMaterial`: a download that fails names the file; Send now waits for the material.
// - `testSendCancelDuringProof`: Cancel while the proofs run (one thread): nothing submitted, no coin marked; the next
//   transfer is accepted.
// - `testSendExpiredRoot`: the node's verdict names an unknown Merkle root once: the transfer is built and proved again
//   and accepted.
// - `testOpeningSendSyncs`: a live wallet (the public phrase) through the stand-in server: opening Send starts a sync,
//   seen on the sheet, whose requests are a sync's at one height (the manifest of that height); a sync that fails is
//   said on the sheet. Needs only the stand-in server, not the node's.
// - Spec 00105: `testSendBlockLookupFails` (D4: the node fails the lookup of the block that holds the transaction, in
//   words that read like a refusal: not known, the coins kept marked); `testSendCancelWhileWaitingForTheWallet` (D5:
//   Cancel while the submission waits for the wallet's turn, held by `-UmbraUITestWalletTurnPause`: nothing submitted);
//   `testSendWritesRefused` (D6: each of a transfer's writes refused in turn, `-UmbraUITestRefuseWrite`);
//   `testKillDuringSubmission` (D6: Android's `KillDuringSubmissionUITests`, ported: the app ended while the node holds
//   the transaction, launched again: the transfer submitted, its coins sent); `testReviewShowsEveryDecimal` (E3: the
//   fixture wallet's twETH coin, `-UmbraUITestFixtureEth`, reviewed with all 18 decimals);
//   `testSendPathsSyncedByAHeldMessage` (Decision 8: the syncs for the paths fail, a message held during them is applied
//   and the check after it passes) and `testSendPathsBoundCountsStepPathsSyncs` (Decision 8: step Paths' syncs count
//   against step Build's bound), both Android's.
//
// `-UmbraUITestStepPause 1.5` holds each step a moment, so its running state can be read and photographed; with
// `TEXT_SIZE` set (a content size category, `UICTContentSizeCategoryAccessibilityL`) the app runs at that text size.
// What each test read goes to `CHECKS/send.txt`, its screenshots to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    /// The transfer fixture's recipient: another made-up wallet of its chain.
    static let fixtureRecipient = "mn_shield-addr_local-test1amrwh808y6at8jr79sh2vm6lqjzs8shu77ctpl5cdk78ztymgxyc7l0mqlm4236xuzx7tu7gfrmr407ul92p566xpgux9a65a7prtps446w09"
    /// Its token of type 0, as the app names an unknown token.
    static let fixtureToken = "token-00000000…"

    var nodeStandIn: String { ProcessInfo.processInfo.environment["NODE_STAND_IN"] ?? "" }
    var nodeLog: String { ProcessInfo.processInfo.environment["NODE_LOG"] ?? "" }

    /// The app on the transfer fixture, from a clean start unless `reset` is false, at `TEXT_SIZE` when it is set.
    func launchTransferFixture(reset: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = (reset ? ["-UmbraUITestReset"] : []) + ["-UmbraUITestTransferFixture", "-UmbraUITestNodeSeconds", "5",
                                                                 "-UmbraUITestStepPause", "1.5"] + extra
        if let size = ProcessInfo.processInfo.environment["TEXT_SIZE"], !size.isEmpty {
            arguments += ["-UIPreferredContentSizeCategoryName", size]
        }
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(el(app, Self.fixtureToken).waitForExistence(timeout: 30), "the transfer fixture's coins")
        return app
    }

    /// Config: the node (the stand-in, answering as `path` says) and the proving material's source; saved and synced.
    func configureSending(_ app: XCUIApplication, node path: String, material: String = "good") throws {
        try XCTSkipIf(nodeStandIn.isEmpty, "NODE_STAND_IN is not set: run scripts/ui-test.sh with SEND=1")
        try XCTSkipIf(materialStandIn.isEmpty, "MATERIAL_STAND_IN is not set: run scripts/ui-test.sh with MATERIAL")
        setAddress(app, "address-node", "\(nodeStandIn)\(path)")
        setAddress(app, "address-material", "\(materialStandIn)/\(material)/")
        save(app, expect: "Saved and synced.")
        tab(app, "Wallet")
    }

    /// A Config field emptied and typed, the keyboard closed.
    func setAddress(_ app: XCUIApplication, _ id: String, _ text: String) {
        tab(app, "Config")
        let field = app.textFields[id]
        // Found wherever Config was left scrolled, then in the middle of the screen, clear of the keyboard an earlier
        // field may still be closing.
        bring(app, field)
        centre(app, field)
        XCTAssertTrue(field.waitForExistence(timeout: 10), id)
        field.tap()
        Thread.sleep(forTimeInterval: 0.5)
        field.clearText()
        field.typeText(text + "\n")
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(field.value as? String, text)
    }

    /// The Send form filled with the fixture's recipient and `amount` of its token of type 0, then Review.
    func reviewTransfer(_ app: XCUIApplication, amount: String) {
        app.openSend()
        let review = app.buttons["send-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        type(app, "send-address", Self.fixtureRecipient)
        type(app, "send-amount", amount)
        review.tap()
        XCTAssertTrue(el(app, "review-amount").waitForExistence(timeout: 5), "the review")
    }

    /// The material held, through the review's own download when it is missing.
    func materialFromTheReview(_ app: XCUIApplication) {
        // The review's "On this device" section, brought into view: a list draws its rows only as they come into view.
        let estimate = el(app, "send-estimate")
        centre(app, estimate)
        let download = app.buttons["send-material-download"]
        if !download.exists { return }
        centre(app, download)
        download.tap()
        let sendNow = app.buttons["send-now"]
        XCTAssertTrue(poll(120) { !app.buttons["send-material-download"].exists }, "the material downloaded from the review")
        centre(app, sendNow)
        XCTAssertTrue(sendNow.isEnabled)
    }

    /// A step's line: "Build: done; 120 ms; …". At a large text size the steps run past the screen's foot: a step not
    /// drawn is brought into view first.
    func stepLine(_ app: XCUIApplication, _ key: String) -> String {
        let step = el(app, "transfer-step-\(key)")
        if !step.exists { centre(app, step) }
        return step.exists ? step.label : "absent"
    }

    /// Send now, a screenshot of each step while it runs (`shots`: the step keys to photograph), then the outcome.
    @discardableResult
    func sendNow(_ app: XCUIApplication, shots: [String] = [], prefix: String = "", timeout: TimeInterval = 300) throws -> String {
        let sendNow = app.buttons["send-now"]
        centre(app, sendNow)
        XCTAssertTrue(sendNow.isEnabled, "Send now")
        sendNow.tap()
        for key in shots {
            let step = el(app, "transfer-step-\(key)")
            // Below the screen's foot at a large text size: the sheet is scrolled on until the step is drawn.
            if poll(60, {
                if !step.exists { app.swipeUp() }
                return step.exists && step.label.contains(": running")
            }) {
                try shot("\(prefix)step-\(key)-running")
            } else {
                record("send.txt", "\(prefix)\(key): not seen running (\(step.exists ? step.label : "absent"))")
            }
        }
        // The outcome shows at the top of the sheet, under the amount; the sheet scrolls back to it.
        let outcome = el(app, "transfer-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: timeout), "the outcome")
        let steps = ["sync", "paths", "build", "root", "chain", "prove", "check", "verdict", "submit"].map { el(app, "transfer-step-\($0)") }.filter(\.exists)
            .map(\.label)
        record("send.txt", "\(prefix)outcome\t\(outcome.label)")
        for s in steps { record("send.txt", "\(prefix)step\t\(s)") }
        // The hash the app showed, for a verifier outside it to compare with the transaction the stand-in received.
        let hash = el(app, "transfer-hash")
        if hash.exists { record("send.txt", "\(prefix)shown\thash \(hash.label)") }
        return outcome.label
    }

    /// The node's log as the stand-in wrote it: one request a line.
    func nodeRequests() -> [[String: Any]] {
        guard !nodeLog.isEmpty, let text = try? String(contentsOfFile: nodeLog, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    /// The submissions the stand-in received so far (its log runs over every test of a run: a test counts from its start).
    func submissions() -> Int { nodeRequests().filter { $0["method"] as? String == "author_submitAndWatchExtrinsic" }.count }

    /// The validations the stand-in received so far.
    func validations() -> Int {
        nodeRequests().filter { ($0["params"] as? [Any])?.first as? String == "TaggedTransactionQueue_validate_transaction" }.count
    }

    /// The coin at `position` on the Wallet screen, its token's row opened: its line.
    func coinLine(_ app: XCUIApplication, _ position: Int) -> String {
        tab(app, "Wallet")
        let token = el(app, Self.fixtureToken)
        XCTAssertTrue(token.waitForExistence(timeout: 10))
        let coin = el(app, "coin-\(position)")
        if !coin.exists { token.tap() }
        bring(app, coin)
        return coin.exists ? coin.label : "absent"
    }

    /// Incremental Sync, from the status's popover: on the transfer fixture, the heights that hold its transfers arrive.
    func fixtureSync(_ app: XCUIApplication) {
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        Thread.sleep(forTimeInterval: 1.5)
        if app.buttons["sync-incremental"].exists { closeStatus(app) }
    }

    /// Details' Transfers sent, opened: its rows, newest first.
    func transfersSent(_ app: XCUIApplication) -> [String] {
        tab(app, "Details")
        app.openSection("transfers")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'transfer-sent-'"))
        if let first = rows.allElementsBoundByIndex.first { app.reveal(first) }
        return rows.allElementsBoundByIndex.map(\.label)
    }

    // MARK: - the tests

    func testSendAccepted() throws {
        let submitted = submissions()
        let app = launchTransferFixture(extra: ["-UmbraUITestPathsWait"])
        try configureSending(app, node: "/accept")
        reviewTransfer(app, amount: "1500000")
        XCTAssertTrue(el(app, "review-coins").label.contains("2 coins of 1,700,000"), el(app, "review-coins").label)
        XCTAssertTrue(el(app, "review-change").label.contains("200,000"), el(app, "review-change").label)
        // The material missing: said, and Send now waits for it.
        let material = el(app, "send-material")
        centre(app, material)
        XCTAssertTrue(material.label.hasPrefix("The prover needs its proving material"), material.label)
        XCTAssertFalse(app.buttons["send-now"].isEnabled)
        let estimate = el(app, "send-estimate")
        XCTAssertTrue(estimate.label.hasPrefix("Sending proves 5 proofs on this device: not measured on this device yet"), estimate.label)
        record("send.txt", "review\t\(estimate.label)\t\(material.label)")
        try shot("review-material-missing")
        materialFromTheReview(app)
        try shot("review-ready")

        let outcome = try sendNow(app, shots: ["build", "root", "prove", "verdict", "submit"])
        XCTAssertTrue(outcome.hasPrefix("Accepted: finalized in block 1,001."), outcome)
        // The hash under the outcome, read while the sheet shows its top; then the steps, scrolled to at a large size.
        let hash = el(app, "transfer-hash").label
        XCTAssertNotNil(hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression), hash)
        record("send.txt", "accepted\thash \(hash)")
        try shot("accepted")
        for key in ["paths", "build", "root", "prove", "verdict", "submit"] {
            XCTAssertTrue(stepLine(app, key).contains(": done"), stepLine(app, key))
        }
        XCTAssertTrue(stepLine(app, "paths").contains("1 sync for the paths of the coins and Dust the transfer uses"), stepLine(app, "paths"))
        XCTAssertTrue(stepLine(app, "prove").contains("5 proofs"), stepLine(app, "prove"))
        XCTAssertEqual(submissions() - submitted, 1)
        app.buttons["send-close"].tap()

        // The coins it spent, pending; the record in Details.
        XCTAssertTrue(coinLine(app, 3).contains("sent, not seen yet"), coinLine(app, 3))
        XCTAssertTrue(coinLine(app, 6).contains("sent, not seen yet"), coinLine(app, 6))
        XCTAssertTrue(coinLine(app, 1).contains("unspent"), coinLine(app, 1))
        try shot("wallet-pending")
        var rows = transfersSent(app)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].contains("finalized") && rows[0].contains("height 1001") && rows[0].contains("hash \(hash)"), rows.first ?? "")
        XCTAssertTrue(rows[0].contains("coins 3 6") && rows[0].contains("change 200000"), rows[0])
        record("send.txt", "details\t\(rows[0])")
        try shot("details-transfers-sent")

        // The height that holds it arrives: the coins spent, the change a new coin.
        fixtureSync(app)
        XCTAssertTrue(coinLine(app, 3).contains("spent") && !coinLine(app, 3).contains("unspent"), coinLine(app, 3))
        XCTAssertTrue(coinLine(app, 6).contains("spent") && !coinLine(app, 6).contains("unspent"), coinLine(app, 6))
        let change = coinLine(app, 7)
        XCTAssertTrue(change.contains("200,000"), change)
        record("send.txt", "arrived\t\(coinLine(app, 3))\t\(change)")
        try shot("wallet-spent-change")
        rows = transfersSent(app)
        XCTAssertTrue(rows[0].contains("settled spent"), rows[0])

        // A new launch: the record and the coins as they were.
        app.terminate()
        let again = launchTransferFixture(reset: false)
        rows = transfersSent(again)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].contains("hash \(hash)"), rows.first ?? "")
        XCTAssertTrue(coinLine(again, 3).contains("spent") && !coinLine(again, 3).contains("unspent"))
        record("send.txt", "relaunch\t\(rows[0])")

        // Full Sync drops what was synced on this device, the records with it; the fixture's chain is read again.
        openStatus(again)
        let full = again.buttons["sync-full"]
        full.tap()
        XCTAssertTrue(full.waitForNonExistence(timeout: 5), "the popover closed")
        Thread.sleep(forTimeInterval: 2)
        rows = transfersSent(again)
        XCTAssertEqual(rows.count, 0, "Full Sync drops the records")
        XCTAssertTrue(coinLine(again, 3).contains("unspent"), coinLine(again, 3))
        record("send.txt", "full sync\tno transfer sent")

        // Logout deletes them with the rest; the fixture opened again holds none.
        logout(again)
        again.terminate()
        let third = launchTransferFixture(reset: false)
        rows = transfersSent(third)
        XCTAssertEqual(rows.count, 0)
        XCTAssertTrue(el(third, "transfers-none").exists)
        XCTAssertTrue(coinLine(third, 3).contains("unspent"))
        record("send.txt", "after logout\tno transfer sent")
    }

    func testSendRefused() throws {
        let submitted = submissions()
        let app = launchTransferFixture()
        try configureSending(app, node: "/taken-then-invalid")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let outcome = try sendNow(app, shots: ["submit"], prefix: "refused-")
        XCTAssertTrue(outcome.hasPrefix("The node refused the transaction: the node reports the transaction as invalid. No coin is marked spent."), outcome)
        try shot("refused-at-submission")
        XCTAssertEqual(submissions() - submitted, 1)
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 3).contains("unspent"), coinLine(app, 3))
        XCTAssertTrue(coinLine(app, 6).contains("unspent"), coinLine(app, 6))
        var rows = transfersSent(app)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].contains("refused") && rows[0].contains("reason the node reports the transaction as invalid"), rows.first ?? "")
        try shot("details-refused")

        // Refused by the node's verdict: nothing submitted, no record.
        try configureSending(app, node: "/refuse")
        reviewTransfer(app, amount: "300000")
        let verdict = try sendNow(app, prefix: "verdict-")
        XCTAssertTrue(verdict.hasPrefix("The node would refuse the transaction (invalid: Payment). Nothing was submitted"), verdict)
        XCTAssertTrue(stepLine(app, "verdict").contains(": failed"), stepLine(app, "verdict"))
        try shot("refused-by-verdict")
        XCTAssertEqual(submissions() - submitted, 1, "nothing more submitted")
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 1).contains("unspent"), coinLine(app, 1))
        rows = transfersSent(app)
        XCTAssertEqual(rows.count, 1, "no record for a transfer never submitted")
    }

    /// The syncs for the paths all fail, but a message held during them makes what the transfer uses synced once applied
    /// (`-UmbraUITestPathsHeldMessage`): the check after it finds nothing missing, and the transfer goes on (spec 00105,
    /// Decision 8: the last check is made with the held messages applied). Android's, ported.
    func testSendPathsSyncedByAHeldMessage() throws {
        let submitted = submissions()
        let app = launchTransferFixture(extra: ["-UmbraUITestPathsWait", "-UmbraUITestPathsSyncFails", "-UmbraUITestPathsHeldMessage"])
        try configureSending(app, node: "/accept")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let outcome = try sendNow(app, prefix: "paths-held-")
        XCTAssertTrue(outcome.hasPrefix("Accepted: finalized in block 1,001."), outcome)
        XCTAssertTrue(stepLine(app, "paths").contains("3 syncs for the paths of the coins and Dust the transfer uses"), stepLine(app, "paths"))
        XCTAssertTrue(stepLine(app, "build").contains(": done"), stepLine(app, "build"))
        XCTAssertEqual(submissions() - submitted, 1)
        record("send.txt", "paths held message\t\(stepLine(app, "paths"))\t\(outcome)")
    }

    /// Step Paths passes on its third sync; a message applied before step Build makes the paths wait again
    /// (`-UmbraUITestPathsWaitAgain`): Build's draft has no sync left of the bound (3 for the draft, step Paths' counted),
    /// and refuses (spec 00105, Decision 8: up to 3 syncs a draft). Android's, ported.
    func testSendPathsBoundCountsStepPathsSyncs() throws {
        let submitted = submissions()
        let app = launchTransferFixture(extra: ["-UmbraUITestPathsWait", "-UmbraUITestPathsSyncs", "3", "-UmbraUITestPathsWaitAgain"])
        try configureSending(app, node: "/accept")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let outcome = try sendNow(app, prefix: "paths-bound-")
        let paths = stepLine(app, "paths")
        XCTAssertTrue(paths.contains("3 syncs for the paths of the coins and Dust the transfer uses"), paths)
        XCTAssertTrue(outcome.hasPrefix("The transfer could not be built: "), outcome)
        XCTAssertTrue(outcome.contains("Dust chain 0: its Night record has no generation path at the sync's height (after 3 syncs for the paths)"), outcome)
        XCTAssertTrue(outcome.hasSuffix("Nothing was submitted."), outcome)
        XCTAssertEqual(submissions() - submitted, 0, "nothing submitted")
        app.buttons["send-close"].tap()
        XCTAssertEqual(transfersSent(app), [], "no record for a transfer never built")
        record("send.txt", "paths bound\t\(paths)\t\(outcome)")
    }

    func testSendNodeDoesNotAnswer() throws {
        let submitted = submissions()
        let app = launchTransferFixture()
        try configureSending(app, node: "/silent")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        var outcome = try sendNow(app, prefix: "silent-")
        XCTAssertTrue(outcome.hasPrefix("The root could not be checked against the node: the node at \(nodeStandIn)/silent did not answer in 5 s."),
                      outcome)
        try shot("node-silent")
        app.buttons["send-close"].tap()

        // A port where nothing listens.
        let closed = ProcessInfo.processInfo.environment["CLOSED_PORT"] ?? "1"
        setAddress(app, "address-node", "ws://127.0.0.1:\(closed)")
        save(app, expect: "Saved and synced.")
        reviewTransfer(app, amount: "1500000")
        outcome = try sendNow(app, prefix: "unreachable-")
        XCTAssertTrue(outcome.hasPrefix("The root could not be checked against the node: the node at ws://127.0.0.1:\(closed) is unreachable."),
                      outcome)
        try shot("node-unreachable")
        app.buttons["send-close"].tap()

        // A node that reads and validates, and never answers the submission.
        try configureSending(app, node: "/silent-submit")
        reviewTransfer(app, amount: "1500000")
        outcome = try sendNow(app, prefix: "silent-submit-")
        XCTAssertTrue(outcome.hasPrefix("The node did not answer the submission: the node at \(nodeStandIn)/silent-submit did not answer in 5 s."),
                      outcome)
        try shot("node-silent-at-submission")
        XCTAssertEqual(submissions() - submitted, 1, "the one submission received, and never answered")
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 3).contains("unspent"), coinLine(app, 3))
        let rows = transfersSent(app)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].contains("no answer"), rows.first ?? "")
        try shot("details-no-answer")
    }

    func testSendProofFails() throws {
        let submitted = submissions()
        let app = launchTransferFixture(extra: ["-UmbraUITestProverRoom", "400"])
        try configureSending(app, node: "/accept")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let outcome = try sendNow(app, prefix: "proof-fails-")
        XCTAssertTrue(outcome.hasPrefix("The proof failed: iOS leaves this app 400 MiB of memory and a proof needs about 570 MiB: nothing was proved."),
                      outcome)
        XCTAssertTrue(stepLine(app, "prove").contains(": failed"), stepLine(app, "prove"))
        try shot("proof-fails")
        XCTAssertEqual(submissions() - submitted, 0)
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 3).contains("unspent"), coinLine(app, 3))
        XCTAssertEqual(transfersSent(app).count, 0)
    }

    func testSendNeedsTheMaterial() throws {
        let app = launchTransferFixture()
        try configureSending(app, node: "/accept", material: "missing")
        reviewTransfer(app, amount: "1500000")
        let download = app.buttons["send-material-download"]
        centre(app, download)
        download.tap()
        let failed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The download stopped'")).firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 60), "the download's failure")
        XCTAssertTrue(failed.label.contains("dust/10/spend.prover"), failed.label)
        XCTAssertFalse(app.buttons["send-now"].isEnabled)
        record("send.txt", "material missing\t\(failed.label)\t\(el(app, "send-material").label)")
        try shot("material-missing")
        app.buttons["send-close"].tap()
        setAddress(app, "address-material", "\(materialStandIn)/good/")
        save(app, expect: "Saved and synced.")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        XCTAssertTrue(app.buttons["send-now"].isEnabled)
    }

    func testSendCancelDuringProof() throws {
        let submitted = submissions()
        let app = launchTransferFixture()
        try configureSending(app, node: "/accept")
        // One thread, so the proofs last long enough to be cancelled while they run.
        openProver(app)
        let stepper = app.steppers["prover-threads"]
        centre(app, stepper)
        for _ in 0..<16 where !stepper.label.contains("Threads: 1") { app.buttons["prover-threads-Decrement"].tap() }
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let sendButton = app.buttons["send-now"]
        centre(app, sendButton)
        sendButton.tap()
        let prove = el(app, "transfer-step-prove")
        XCTAssertTrue(poll(60) { prove.exists && prove.label.contains(": running") }, "the proofs running")
        Thread.sleep(forTimeInterval: 2)
        let cancel = app.buttons["transfer-cancel"]
        centre(app, cancel)
        cancel.tap()
        let cancelling = el(app, "transfer-cancelling")
        XCTAssertTrue(cancelling.waitForExistence(timeout: 5))
        XCTAssertTrue(cancelling.label.hasPrefix("Cancelling: a proof cannot be stopped, so it is still ending."), cancelling.label)
        record("send.txt", "cancelling\t\(cancelling.label)")
        try shot("cancel-during-proof")
        let outcome = el(app, "transfer-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 300))
        XCTAssertTrue(outcome.label.hasPrefix("Cancelled: the proof's result was discarded when it ended. Nothing was submitted"), outcome.label)
        try shot("cancelled")
        XCTAssertEqual(submissions() - submitted, 0, "nothing submitted")
        record("send.txt", "cancelled\t\(outcome.label)")
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 3).contains("unspent"), coinLine(app, 3))

        // The next transfer works. A cancelled proof's time is not kept: the review still has no time for the proofs.
        reviewTransfer(app, amount: "1500000")
        let estimate = el(app, "send-estimate")
        centre(app, estimate)
        XCTAssertTrue(estimate.label.contains("not measured on this device yet"), estimate.label)
        let next = try sendNow(app, prefix: "after-cancel-")
        XCTAssertTrue(next.hasPrefix("Accepted: finalized in block 1,001."), next)
        XCTAssertEqual(submissions() - submitted, 1)
        app.buttons["send-close"].tap()

        // Now a proof was made here: the review times the next transfer's from it (one coin, no change: 3 proofs).
        reviewTransfer(app, amount: "300000")
        centre(app, estimate)
        XCTAssertTrue(estimate.label.hasPrefix("Sending proves 3 proofs on this device: about "), estimate.label)
        XCTAssertTrue(estimate.label.contains("for 5 proofs with 1 thread"), estimate.label)
        record("send.txt", "estimate after a proof\t\(estimate.label)")
        try shot("review-estimate")
    }

    func testOpeningSendSyncs() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false)
        restore(app, Self.publicPhrase)
        let manifestsByHeight = "^/shielded/[0-9]+/manifest"
        let manifests = received(match: manifestsByHeight), latest = received("/shielded/manifest")

        // The sync, its manifest of the height held 4 s so the sheet can be read while it runs.
        control("mark", body: "opening Send: a sync, the shielded manifest of its height held 4 s")
        control("hold", body: #"{"match":"^/shielded/[0-9]+/manifest","ms":4000,"times":1}"#)
        app.openSend()
        let syncing = el(app, "send-sync")
        XCTAssertTrue(syncing.waitForExistence(timeout: 20), "the sync opening Send started")
        XCTAssertTrue(el(app, "send-sync").label.hasPrefix("Syncing"), syncing.label)
        try shot("send-sync-running")
        XCTAssertTrue(syncing.waitForNonExistence(timeout: Self.syncTimeout), "the sync ended")
        XCTAssertFalse(el(app, "send-sync-failed").exists, el(app, "send-sync-failed").label)
        XCTAssertEqual(received(match: manifestsByHeight) - manifests, 1, "the manifest of the sync's height, once")
        XCTAssertEqual(received("/shielded/manifest") - latest, 0, "no latest manifest")
        // No shielded token to offer. Unshielded tokens are read from the first sync, so the phrase's NIGHT, when it holds
        // some, is offered: as the first choice, which a shielded token would come before.
        let address = app.textFields["send-address"]
        XCTAssertTrue(app.staticTexts["This wallet holds no shielded or unshielded token to send."].exists
                      || address.placeholderValue == "mn_addr_preprod1…", "no shielded token offered: \(address.placeholderValue ?? "no form")")
        record("send.txt", "opening Send\ta sync: 1 manifest of its height, 0 latest")
        app.buttons["send-close"].tap()

        // A sync that fails: said on the sheet with its reason.
        control("mark", body: "opening Send: every shielded request fails")
        control("fail", body: #"{"prefix":"/shielded/"}"#)
        defer { control("clear") }
        app.openSend()
        let failed = el(app, "send-sync-failed")
        XCTAssertTrue(failed.waitForExistence(timeout: Self.syncTimeout), "the failure said on the sheet")
        XCTAssertTrue(failed.label.hasPrefix("The sync on opening Send failed: "), failed.label)
        XCTAssertTrue(failed.label.hasSuffix("Review uses what the last sync read; Send now syncs again first when that is more than 3 minutes old."),
                      failed.label)
        record("send.txt", "opening Send, failing\t\(failed.label)")
        try shot("send-sync-failed")
        app.buttons["send-close"].tap()
    }

    func testSendExpiredRoot() throws {
        let submitted = submissions(), validated = validations()
        let app = launchTransferFixture()
        try configureSending(app, node: "/expired-root")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let outcome = try sendNow(app, prefix: "expired-")
        XCTAssertTrue(outcome.hasPrefix("Accepted: finalized in block 1,001."), outcome)
        let note = el(app, "transfer-note-0")
        bring(app, note)
        XCTAssertTrue(note.label.contains("invalid: Custom 241") && note.label.contains("It is built and proved again from a new sync."), note.label)
        XCTAssertTrue(stepLine(app, "sync").contains("a new sync, for new paths"), stepLine(app, "sync"))
        record("send.txt", "expired\t\(note.label)")
        try shot("expired-root-built-again")
        XCTAssertEqual(validations() - validated, 2, "a verdict for each build")
        XCTAssertEqual(submissions() - submitted, 1)
    }

    // MARK: - spec 00105

    /// D4: the node fails the lookup of the block that holds the transaction, in words that read like a refusal: the
    /// outcome is not known, the record says so (no answer), the coins stay marked.
    func testSendBlockLookupFails() throws {
        let submitted = submissions()
        let app = launchTransferFixture()
        try configureSending(app, node: "/header-error")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let outcome = try sendNow(app, prefix: "header-error-")
        XCTAssertTrue(outcome.hasPrefix("The node took the transaction; whether the chain holds it is not known: the node did not give the block "),
                      outcome)
        XCTAssertTrue(outcome.contains("chain_getHeader: the node reports the transaction as invalid"), outcome)
        try shot("block-lookup-fails")
        XCTAssertEqual(submissions() - submitted, 1)
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 3).contains("sent, not seen yet"), coinLine(app, 3))
        XCTAssertTrue(coinLine(app, 6).contains("sent, not seen yet"), coinLine(app, 6))
        let rows = transfersSent(app)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].contains("; no answer; "), rows.first ?? "")
        record("send.txt", "block lookup fails\t\(rows.first ?? "")")
    }

    /// D5: Cancel while the submission waits for the wallet's turn (held 10 s, as a sync holding the wallet would):
    /// nothing submitted, the outcome cancelled, no coin marked, no record.
    func testSendCancelWhileWaitingForTheWallet() throws {
        let submitted = submissions()
        let app = launchTransferFixture(extra: ["-UmbraUITestWalletTurnPause", "10"])
        try configureSending(app, node: "/accept")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let sendButton = app.buttons["send-now"]
        centre(app, sendButton)
        sendButton.tap()
        let verdict = el(app, "transfer-step-verdict")
        XCTAssertTrue(poll(300) { verdict.exists && verdict.label.contains(": done") }, "the verdict, then the wait for the wallet")
        let cancel = app.buttons["transfer-cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "Cancel while the wallet's turn is waited for")
        cancel.tap()
        let outcome = el(app, "transfer-outcome")
        XCTAssertTrue(outcome.waitForExistence(timeout: 60))
        XCTAssertTrue(outcome.label.hasPrefix("Cancelled"), outcome.label)
        try shot("cancel-at-the-wallets-turn")
        XCTAssertEqual(submissions() - submitted, 0, "nothing submitted")
        record("send.txt", "cancelled at the wallet's turn\t\(outcome.label)")
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 3).contains("unspent"), coinLine(app, 3))
        XCTAssertEqual(transfersSent(app).count, 0, "no record")
    }

    /// D6: each of a transfer's writes refused in turn, one launch each (`-UmbraUITestRefuseWrite`): the record before
    /// the submission (nothing submitted, no record); the marks at the node's first status (accepted, the failure said,
    /// the coins kept from another transfer while the app runs); the record's "submitted" (accepted, the failure said,
    /// the marks kept over a relaunch).
    func testSendWritesRefused() throws {
        let submitted = submissions()
        var app = launchTransferFixture(extra: ["-UmbraUITestRefuseWrite", "record"])
        try configureSending(app, node: "/accept")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        var outcome = try sendNow(app, prefix: "refuse-record-")
        XCTAssertTrue(outcome.hasPrefix("The transfer's record could not be kept: the store refused the write"), outcome)
        XCTAssertTrue(outcome.hasSuffix("Nothing was submitted, and no coin is marked spent."), outcome)
        XCTAssertTrue(stepLine(app, "submit").contains(": failed"), stepLine(app, "submit"))
        try shot("record-refused")
        XCTAssertEqual(submissions() - submitted, 0, "nothing submitted")
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 3).contains("unspent"), coinLine(app, 3))
        XCTAssertEqual(transfersSent(app).count, 0, "no record")
        record("send.txt", "record refused\t\(outcome)")

        // The marks' write refused: they hold in memory while the app runs.
        app.terminate()
        app = launchTransferFixture(reset: false, extra: ["-UmbraUITestRefuseWrite", "marks"])
        reviewTransfer(app, amount: "1500000")
        outcome = try sendNow(app, prefix: "refuse-marks-")
        XCTAssertTrue(outcome.hasPrefix("Accepted: finalized in block 1,001."), outcome)
        XCTAssertTrue(outcome.contains("The marks on what it spends could not be saved (the store refused the write"), outcome)
        try shot("marks-refused")
        XCTAssertEqual(submissions() - submitted, 1)
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 3).contains("sent, not seen yet"), coinLine(app, 3))
        XCTAssertTrue(coinLine(app, 6).contains("sent, not seen yet"), coinLine(app, 6))
        // Not offered again while the app runs: the same amount is more than the form can send now.
        app.openSend()
        type(app, "send-address", Self.fixtureRecipient)
        type(app, "send-amount", "1500000")
        app.buttons["send-review"].tap()
        let problem = el(app, "send-problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 5), "the coins not offered")
        XCTAssertTrue(problem.label.hasPrefix("The wallet can send "), problem.label)
        record("send.txt", "marks refused, sending again\t\(problem.label)")
        app.buttons["send-close"].tap()
        var rows = transfersSent(app)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].contains("; finalized; "), rows.first ?? "")
        record("send.txt", "marks refused\t\(outcome)")

        // The record's "submitted" refused: the marks were written, and hold over a relaunch. (The last launch's marks
        // were never written: its coins are free again, and coin 1 pays this one.)
        app.terminate()
        app = launchTransferFixture(reset: false, extra: ["-UmbraUITestRefuseWrite", "status"])
        reviewTransfer(app, amount: "300000")
        outcome = try sendNow(app, prefix: "refuse-status-")
        XCTAssertTrue(outcome.hasPrefix("Accepted: finalized in block 1,001."), outcome)
        XCTAssertTrue(outcome.contains("Its record could not be updated to submitted (the store refused the write"), outcome)
        try shot("status-refused")
        XCTAssertEqual(submissions() - submitted, 2)
        app.buttons["send-close"].tap()
        XCTAssertTrue(coinLine(app, 1).contains("sent, not seen yet"), coinLine(app, 1))
        record("send.txt", "status refused\t\(outcome)")
        app.terminate()
        app = launchTransferFixture(reset: false)
        // Marked still, or spent by the launch's sync where the height that holds it arrives (which spends marked coins
        // only): not offered.
        let line = coinLine(app, 1)
        XCTAssertTrue(line.contains("sent, not seen yet") || line.hasSuffix(", spent"), line)
        rows = transfersSent(app)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.contains("; finalized; ") }, rows.joined(separator: " | "))
    }

    /// D6, Android's `KillDuringSubmissionUITests` ported: the app ended while the stand-in node holds the transaction in
    /// a block and gives no finality (`/no-final`); launched again, the transfer is there as submitted, with no height,
    /// its coins sent and the other unspent, submitted once.
    func testKillDuringSubmission() throws {
        let submitted = submissions()
        let app = launchTransferFixture()
        try configureSending(app, node: "/no-final")
        reviewTransfer(app, amount: "1500000")
        materialFromTheReview(app)
        let sendButton = app.buttons["send-now"]
        centre(app, sendButton)
        sendButton.tap()
        let submit = el(app, "transfer-step-submit")
        XCTAssertTrue(poll(300) { submit.exists && submit.label.contains(": running") && submit.label.contains("in block") },
                      "the submission in a block, waiting for finality")
        XCTAssertEqual(submissions() - submitted, 1)
        record("send.txt", "killed during\t\(submit.label)")
        app.terminate()

        let again = launchTransferFixture(reset: false)
        let rows = transfersSent(again)
        XCTAssertEqual(rows.count, 1)
        let row = rows.first ?? ""
        XCTAssertTrue(row.contains("; submitted; "), row)
        XCTAssertTrue(row.contains("height none"), row)
        XCTAssertTrue(row.contains("coins 3 6"), row)
        XCTAssertTrue(row.contains("change 200000"), row)
        XCTAssertTrue(coinLine(again, 3).contains("sent, not seen yet"), coinLine(again, 3))
        XCTAssertTrue(coinLine(again, 6).contains("sent, not seen yet"), coinLine(again, 6))
        XCTAssertTrue(coinLine(again, 1).contains("unspent"), coinLine(again, 1))
        XCTAssertEqual(submissions() - submitted, 1, "submitted once")
        record("send.txt", "launched again\t\(row)")
        try shot("killed-during-submission-relaunched")
    }

    /// E3: the review of 1,234,567.123456789012345678 twETH shows every digit, the amount on as many lines as it takes;
    /// the fixture wallet's twETH coin holds one base unit more, so the change is one base unit.
    func testReviewShowsEveryDecimal() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture", "-UmbraUITestFixtureEth", "1234567123456789012345679"]
        app.launch()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        app.openSend()
        let review = app.buttons["send-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        app.buttons["send-token"].tap()
        let eth = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'twETH'")).firstMatch
        XCTAssertTrue(eth.waitForExistence(timeout: 5))
        eth.tap()
        type(app, "send-address", Self.otherAddress)
        type(app, "send-amount", "1234567.123456789012345678")
        review.tap()
        let amount = el(app, "review-amount")
        XCTAssertTrue(amount.waitForExistence(timeout: 15), "the review")
        XCTAssertTrue(amount.label.contains("1,234,567.123456789012345678"), amount.label)
        XCTAssertTrue(el(app, "review-coins").label.contains("1 coin of 1,234,567.123456789012345679"), el(app, "review-coins").label)
        XCTAssertTrue(el(app, "review-change").label.contains("0.000000000000000001"), el(app, "review-change").label)
        // Wrapped at its full size: more than one line of the 34-point figure.
        XCTAssertGreaterThan(amount.frame.height, 60, "\(amount.frame)")
        record("send.txt", "review of 18 decimals\t\(amount.label); \(el(app, "review-change").label); amount \(amount.frame)")
        try shot("review-every-decimal")
    }
}
