// dApps in the app (spec 00099, Part 4), as UI tests: Config → dApps, the dApp's modal with its address and Close, the
// injected connector and its approvals, against the stand-in dApp page (`scripts/stand-in-dapp.mjs`, started by
// `scripts/ui-test.sh` with `DAPP=1`; its address reaches the tests as `DAPP_STAND_IN`), which writes each answer on a
// line of its own. The page is reached through a redirect (`/go`).
//
// - `testDappConnectsReadsAndIsRefused` (transfer fixture, network `local-test`): the list (an http address of the
//   internet refused, an https one added and deleted); the modal's address after the redirect; the injected entry;
//   connect refused (`Rejected`), then approved after the app went to the background and came back with the approval
//   open; the connection's status, configuration, addresses and balances; a method not implemented; a frame of another
//   origin calling the app's handler itself (refused); a transfer and a submission of bytes the wallet did not build,
//   each refused at its approval; a navigation of the page while an approval is open (the approval goes); Close.
// - `testDappPaysAFeeAndProvesACircuit` (transfer fixture, the stand-in node and material): the fee of the example
//   dApp's counter deploy drafted, after a sync for the Dust chain's paths, which wait (`-UmbraUITestPathsWait`,
//   Decision 8 of spec 00105), approved, proved and sealed (`balanceUnsealedTransaction`); a transfer refused while
//   that fee holds the wallet's only Dust chain; the deploy submitted with no approval, being bytes this connection
//   returned (to the stand-in node); the counter's `increment` checked and proved from the page's key material, the
//   proof's reply reaching the page after the app went to the background during it; a wallet circuit checked from the
//   wallet's own material, the page asked nothing; a verifier key over the limit refused with its size; the fee's record
//   in Details.
// - `testDappFeeCarriedByItsTransaction` (transfer fixture; no node, no material): the example deploy carrying Dust
//   toward its fee (spec 00105, Decision 6, `Fixtures/dapp-carried.json`). Part of it: the approval says what the
//   carried Dust pays and what this wallet pays, adding to the fee; refused. All of it: the approval says this wallet
//   pays none; approved, the deploy is balanced with nothing proved (no material here) and nothing held, so a transfer
//   still finds the wallet's chain; its record holds no chain.
// - `testDappFeeCarriedWholeIsDraftedWithNoSync` (transfer fixture; no node, no material): the Dust chain's paths wait
//   and the sync for them keeps failing (`-UmbraUITestPathsWait`, `-UmbraUITestPathsSyncFails`, Decision 8 of spec
//   00105). The deploy whose carried Dust pays its whole fee takes no chain: drafted with no sync, approved, balanced.
//   The one that carries part of it takes a chain: refused after the syncs, before any approval, told how many chains
//   are not synced.
// - `testDappFeeTheAllowanceOfItsRegistrationPays`, `testDappFeeAboveWhatItsNightGeneratedIsRefused`,
//   `testDappFeeWhoseNightCannotBeReadIsRefused` (transfer fixture; no node, no material): the deploy that registers the
//   wallet's NIGHT with a fee allowance (spec 00105, Decisions 10 and 11, `Fixtures/dapp-allowance.json`), the wallet
//   holding that NIGHT as a topic's frame brings it, with no block time and no flag (`-UmbraUITestNightRow`). The
//   connector reads the row from the fixture's routes before the draft: the allowance pays the whole fee, approved and
//   balanced with nothing proved; the row a second later generated less than the allowance, refused before any
//   approval; the routes failing (`-UmbraUITestNightRowsFail`), refused before any approval in the web wallet's words.
// - `testDappFeeTooSlowToDismissIsRefused` (transfer fixture; no node, no material): the same deploy on a chain whose
//   least time to dismiss is 5 ms (`-UmbraUITestSlowToDismiss`, spec 00105, Decision 13): refused at the draft,
//   `InvalidRequest` in the library's words, before any approval.
// - `testExampleDappInTheWebView` (`DAPP_EXAMPLE`: the example dApp of spec 00102, served apart; the fixture wallet,
//   network `preprod`): it loads in the web view (its WebAssembly, its private state in IndexedDB, its reads of UmbraDB
//   from another origin), lists the app's wallet, connects after an approval held across a trip to the background,
//   attaches to a counter (`DAPP_COUNTER`) and reads it, and calls `increment`: the circuit is checked and proved in the
//   app, then the fee is refused, the fixture's Dust being made up, so nothing is submitted. Config's node is a port
//   where nothing listens. What it read goes to `CHECKS/dapp-example.txt`.

import XCTest

extension UmbraWalletAppUITests {
    var dappStandIn: String { ProcessInfo.processInfo.environment["DAPP_STAND_IN"] ?? "" }

    /// Config → dApps.
    func openDapps(_ app: XCUIApplication) {
        tab(app, "Config")
        let link = app.buttons["dapps"]
        bring(app, link)
        centre(app, link)
        link.tap()
        XCTAssertTrue(app.textFields["dapp-field"].waitForExistence(timeout: 10), "the dApps screen")
    }

    /// Opens the listed `address` in the modal; waits for its page.
    func openDapp(_ app: XCUIApplication, _ address: String) {
        let row = el(app, "dapp-row-\(address)")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the dApp's row")
        row.tap()
        XCTAssertTrue(el(app, "dapp-address").waitForExistence(timeout: 10), "the modal's address bar")
    }

    /// The page's line that starts with `name: `, or "absent".
    func pageLine(_ app: XCUIApplication, _ name: String) -> String {
        let line = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "\(name): ")).firstMatch
        return line.exists ? line.label : "absent"
    }

    /// Waits until the page's line `name` holds an answer; gives it.
    @discardableResult
    func pageAnswer(_ app: XCUIApplication, _ name: String, timeout: TimeInterval = 30) -> String {
        poll(timeout) {
            let line = pageLine(app, name)
            return line != "absent" && line != "\(name): -" && line != "\(name): waiting"
        }
        let line = pageLine(app, name)
        record("dapp.txt", line)
        return line
    }

    /// Taps the page's button `label`, scrolled into view: the page down first (the button above), then up.
    func pageTap(_ app: XCUIApplication, _ label: String) {
        let button = app.webViews.buttons[label]
        XCTAssertTrue(button.waitForExistence(timeout: 20), "the page's button \(label)")
        let web = app.webViews.firstMatch
        for _ in 0..<4 where !button.isHittable { web.swipeDown() }
        for _ in 0..<6 where !button.isHittable { web.swipeUp() }
        XCTAssertTrue(button.isHittable, "the page's button \(label) in view")
        button.tap()
    }

    /// Waits for the approval `title`; gives its lines.
    @discardableResult
    func approval(_ app: XCUIApplication, _ title: String, timeout: TimeInterval = 30) -> [String] {
        let shown = el(app, "approval-title")
        XCTAssertTrue(shown.waitForExistence(timeout: timeout), "the approval \(title)")
        XCTAssertEqual(shown.label, title)
        var lines: [String] = [el(app, "approval-origin").label]
        for i in 0..<8 {
            let line = el(app, "approval-line-\(i)")
            if !line.exists { break }
            lines.append(line.label)
        }
        record("dapp.txt", "approval \(title): " + lines.joined(separator: " | "))
        return lines
    }

    /// Approves or refuses the approval shown; waits for it to go.
    func decide(_ app: XCUIApplication, approve: Bool) {
        app.buttons[approve ? "approval-approve" : "approval-refuse"].tap()
        XCTAssertTrue(el(app, "approval-title").waitForNonExistence(timeout: 10), "the approval goes")
    }

    // MARK: - the tests

    func testDappConnectsReadsAndIsRefused() throws {
        try XCTSkipIf(dappStandIn.isEmpty, "DAPP_STAND_IN is not set: run scripts/ui-test.sh with DAPP=1")
        let go = "\(dappStandIn)/go"
        let origin = dappStandIn
        let app = launchTransferFixture(extra: ["-UmbraUITestDapp", go])

        // The list: the stand-in's address (added at launch), an http address of the internet refused, an https one
        // added, then deleted.
        openDapps(app)
        XCTAssertTrue(el(app, "dapp-row-\(go)").exists)
        type(app, "dapp-field", "http://dapp.example.org")
        app.buttons["dapp-add"].tap()
        let problem = el(app, "dapps-problem")
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        XCTAssertEqual(problem.label, "The address cannot be added: plain http is for a local address only (this device or the local network): use https.")
        type(app, "dapp-field", "https://dapp.example.org")
        app.buttons["dapp-add"].tap()
        let added = el(app, "dapp-row-https://dapp.example.org")
        XCTAssertTrue(added.waitForExistence(timeout: 5))
        XCTAssertFalse(problem.exists)
        added.swipeLeft()
        app.buttons["Delete"].tap()
        XCTAssertTrue(added.waitForNonExistence(timeout: 5))

        // The modal: the page after the redirect, the app's entry in `window.midnight`.
        openDapp(app, go)
        XCTAssertTrue(poll(20) { self.el(app, "dapp-address").label == "\(origin)/page.html" }, el(app, "dapp-address").label)
        XCTAssertTrue(poll(20) { self.pageLine(app, "entry").hasPrefix("entry: UmbraDB PIR Wallet 4.1.0") }, pageLine(app, "entry"))

        // Connect: refused, then approved after a trip to the background with the approval open.
        pageTap(app, "Connect")
        let asked = approval(app, "Connect")
        XCTAssertEqual(asked.first, origin)
        XCTAssertEqual(asked.dropFirst().first, "\(origin) asks to connect to this wallet on local-test.")
        decide(app, approve: false)
        XCTAssertEqual(pageAnswer(app, "connect"), "connect: Rejected: the user refused: connect")
        pageTap(app, "Connect")
        approval(app, "Connect")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        XCTAssertTrue(el(app, "approval-title").waitForExistence(timeout: 10), "the approval is still open after the background")
        decide(app, approve: true)
        XCTAssertEqual(pageAnswer(app, "connect"), "connect: connected")

        pageTap(app, "Status")
        // An object's keys come in no set order across the bridge.
        let status = pageAnswer(app, "status")
        XCTAssertTrue(status.contains(#""status":"connected""#) && status.contains(#""networkId":"local-test""#) && status.count == 55, status)
        pageTap(app, "Read")
        let read = pageAnswer(app, "read")
        XCTAssertTrue(read.hasPrefix("read: local-test; mn_shield-addr_local-test; mn_shield-cpk_local-test; mn_shield-epk_local-test; "
                                     + "mn_addr_local-test; mn_dust_local-test; "), read)
        XCTAssertTrue(read.hasSuffix("dust cap above 0 balance above 0"), read)
        pageTap(app, "Sign data")
        XCTAssertEqual(pageAnswer(app, "signdata"), "signdata: InvalidRequest: signData is not implemented by this wallet yet")

        // A frame of another origin: no entry there, and its own call to the app's handler refused.
        pageTap(app, "Frame")
        let frame = pageAnswer(app, "frame")
        XCTAssertTrue(frame.hasPrefix("frame: entries 0; "), frame)
        XCTAssertTrue(frame.contains(#""code":"InvalidRequest""#) && frame.contains("the wallet answers the page's main frame only"), frame)

        // A transfer, and bytes the wallet did not build, each refused at its approval.
        pageTap(app, "Transfer")
        let transfer = approval(app, "Transfer")
        XCTAssertTrue(transfer.contains { $0.contains("mn_shield-addr_local-test1") }, transfer.joined(separator: " | "))
        decide(app, approve: false)
        XCTAssertEqual(pageAnswer(app, "transfer"), "transfer: Rejected: the user refused: transfer")
        pageTap(app, "Submit other")
        let submit = approval(app, "Submit a transaction")
        XCTAssertEqual(submit.dropFirst().first, "\(origin) asks to submit a transaction of 2 bytes that this wallet did not build for it.")
        decide(app, approve: false)
        XCTAssertEqual(pageAnswer(app, "submit-other"), "submit-other: Rejected: the user refused: submit a transaction")

        // The page moves while an approval is open: the approval goes with its document.
        pageTap(app, "Connect then leave")
        approval(app, "Connect")
        XCTAssertTrue(el(app, "approval-title").waitForNonExistence(timeout: 15), "the approval goes when the page moves")
        XCTAssertTrue(poll(10) { self.el(app, "dapp-address").label == "\(origin)/other.html" }, el(app, "dapp-address").label)
        XCTAssertTrue(app.webViews.staticTexts["other: another page of the stand-in dApp"].waitForExistence(timeout: 10))

        app.buttons["dapp-close"].tap()
        XCTAssertTrue(el(app, "dapp-address").waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.textFields["dapp-field"].exists, "back on the dApps screen")
    }

    func testDappPaysAFeeAndProvesACircuit() throws {
        try XCTSkipIf(dappStandIn.isEmpty, "DAPP_STAND_IN is not set: run scripts/ui-test.sh with DAPP=1")
        let go = "\(dappStandIn)/go"
        let submitted = submissions()
        let app = launchTransferFixture(extra: ["-UmbraUITestDapp", go, "-UmbraUITestPathsWait"])
        try configureSending(app, node: "/accept")
        openProver(app)
        downloadMaterial(app, timeout: 120)
        openDapps(app)
        openDapp(app, go)
        pageTap(app, "Connect")
        approval(app, "Connect")
        decide(app, approve: true)
        XCTAssertEqual(pageAnswer(app, "connect"), "connect: connected")

        // The deploy's fee: what it does and costs, approved, proved, sealed and handed back.
        pageTap(app, "Balance deploy")
        let lines = approval(app, "Balance a transaction")
        XCTAssertEqual(lines.count, 4, lines.joined(separator: " | "))
        XCTAssertEqual(lines[1], "\(dappStandIn) asks this wallet to pay the fee of a transaction it built, and to hand it back unsubmitted.")
        XCTAssertTrue(lines[2].hasPrefix("Deploys the contract ") && lines[2].count == "Deploys the contract .".count + 64, lines[2])
        XCTAssertTrue(lines[3].hasPrefix("The fee is ") && lines[3].hasSuffix(" DUST, paid from this wallet. No other token leaves this wallet or comes back to it."),
                      lines[3])
        decide(app, approve: true)
        let balanced = pageAnswer(app, "balance", timeout: 120)
        let digits = Int(balanced.split(separator: " ").dropFirst(2).first ?? "") ?? 0
        XCTAssertTrue(balanced.hasPrefix("balance: balanced ") && digits > 9082, balanced)

        // The fee holds the wallet's only Dust chain: a transfer cannot pay its own fee until it is free again.
        pageTap(app, "Transfer")
        let transfer = pageAnswer(app, "transfer")
        XCTAssertTrue(transfer.hasPrefix("transfer: InsufficientFunds: no Dust coin of this wallet can pay a fee now"), transfer)

        // The bytes this connection returned go to the node with no approval.
        pageTap(app, "Submit returned")
        XCTAssertEqual(pageAnswer(app, "submit-returned", timeout: 60), "submit-returned: submitted")
        XCTAssertFalse(el(app, "approval-title").exists)
        XCTAssertEqual(submissions() - submitted, 1, "one submission reached the stand-in node")

        // The counter's circuit, from the page's key material: checked, then proved while the app is in the background.
        pageTap(app, "Provider")
        XCTAssertEqual(pageAnswer(app, "provider"), "provider: function function")
        pageTap(app, "Check")
        XCTAssertEqual(pageAnswer(app, "check", timeout: 60), "check: 3 values, 3 undefined; asks 1")
        pageTap(app, "Prove")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 5)
        app.activate()
        XCTAssertEqual(pageAnswer(app, "prove", timeout: 120), "prove: proof 3845 bytes; asks 3")
        // A wallet circuit: the wallet's own material, the page asked nothing.
        pageTap(app, "Wallet check")
        let walletCheck = pageAnswer(app, "wallet-check", timeout: 60)
        XCTAssertTrue(walletCheck.hasSuffix("; asks 0"), walletCheck)
        // A piece over the limits: refused with its size, which alone crossed.
        pageTap(app, "Prove big")
        let big = pageAnswer(app, "prove-big", timeout: 60)
        XCTAssertTrue(big.hasPrefix("prove-big: InvalidRequest: the dApp's verifier key for contract:")
            && big.hasSuffix(" is 2,097,152 bytes, over the wallet's limit of 1,048,576"), big)

        app.buttons["dapp-close"].tap()
        XCTAssertTrue(el(app, "dapp-address").waitForNonExistence(timeout: 10))
        let rows = transfersSent(app)
        record("dapp.txt", "transfers: " + rows.joined(separator: " || "))
        let fee = rows.first { $0.hasPrefix("fee of a dApp's transaction, Dust chain ") }
        XCTAssertNotNil(fee, rows.joined(separator: " || "))
        XCTAssertTrue(fee?.contains("; finalized; ") == true && fee?.contains("for \(dappStandIn)") == true, fee ?? "")
    }

    func testDappFeeCarriedByItsTransaction() throws {
        try XCTSkipIf(dappStandIn.isEmpty, "DAPP_STAND_IN is not set: run scripts/ui-test.sh with DAPP=1")
        let go = "\(dappStandIn)/go"
        let app = launchTransferFixture(extra: ["-UmbraUITestDapp", go])
        openDapps(app)
        openDapp(app, go)
        pageTap(app, "Connect")
        approval(app, "Connect")
        decide(app, approve: true)
        XCTAssertEqual(pageAnswer(app, "connect"), "connect: connected")

        // Part of the fee carried (0.500046029 DUST): the approval says both parts, which add up to the fee; refused.
        pageTap(app, "Balance carried part")
        let part = approval(app, "Balance a transaction")
        XCTAssertEqual(part.count, 4, part.joined(separator: " | "))
        XCTAssertEqual(part.dropFirst().first, "\(dappStandIn) asks this wallet to pay the fee of a transaction it built, and to hand it back unsubmitted.")
        let carriedPart = " DUST: 0.500046029 DUST paid by the Dust the transaction carries, "
        let feeLine = part.last ?? ""
        XCTAssertTrue(feeLine.hasPrefix("The fee is ") && feeLine.contains(carriedPart)
                      && feeLine.hasSuffix(" DUST from this wallet. No other token leaves this wallet or comes back to it."), feeLine)
        let fee = feeLine.dropFirst("The fee is ".count).components(separatedBy: carriedPart).first ?? ""
        let mine = feeLine.components(separatedBy: carriedPart).last?.components(separatedBy: " DUST from this wallet.").first ?? ""
        XCTAssertEqual(Decimal(string: String(fee)).map { $0 - Decimal(string: "0.500046029")! }, Decimal(string: mine), feeLine)
        decide(app, approve: false)
        XCTAssertEqual(pageAnswer(app, "balance-part"), "balance-part: Rejected: the user refused: balance a transaction")

        // All of it carried: this wallet pays none; approved, balanced with nothing proved: this run has no material.
        pageTap(app, "Balance carried whole")
        let whole = approval(app, "Balance a transaction")
        XCTAssertEqual(whole.count, 4, whole.joined(separator: " | "))
        XCTAssertEqual(whole.dropFirst().first, "\(dappStandIn) asks this wallet to complete a transaction it built, and to hand it back unsubmitted.")
        let wholeLine = whole.last ?? ""
        XCTAssertTrue(wholeLine.hasPrefix("The fee is ") && wholeLine.hasSuffix(
            " DUST, paid by the Dust the transaction carries: none from this wallet. No other token leaves this wallet or comes back to it."), wholeLine)
        decide(app, approve: true)
        let balanced = pageAnswer(app, "balance-whole", timeout: 60)
        XCTAssertTrue(balanced.hasPrefix("balance-whole: balanced "), balanced)

        // Nothing held: a transfer's fee still finds the wallet's one Dust chain (its approval comes; refused).
        pageTap(app, "Transfer")
        approval(app, "Transfer")
        decide(app, approve: false)
        XCTAssertEqual(pageAnswer(app, "transfer"), "transfer: Rejected: the user refused: transfer")

        app.buttons["dapp-close"].tap()
        XCTAssertTrue(el(app, "dapp-address").waitForNonExistence(timeout: 10))
        let rows = transfersSent(app)
        record("dapp.txt", "transfers: " + rows.joined(separator: " || "))
        XCTAssertEqual(rows.count, 1, rows.joined(separator: " || "))
        let kept = rows.first ?? ""
        XCTAssertTrue(kept.hasPrefix("fee of a dApp's transaction, Dust no chain; returned; ") && kept.contains("for \(dappStandIn)"), kept)
    }

    func testDappFeeCarriedWholeIsDraftedWithNoSync() throws {
        try XCTSkipIf(dappStandIn.isEmpty, "DAPP_STAND_IN is not set: run scripts/ui-test.sh with DAPP=1")
        let go = "\(dappStandIn)/go"
        let app = launchTransferFixture(extra: ["-UmbraUITestDapp", go, "-UmbraUITestPathsWait", "-UmbraUITestPathsSyncFails"])
        openDapps(app)
        openDapp(app, go)
        pageTap(app, "Connect")
        approval(app, "Connect")
        decide(app, approve: true)
        XCTAssertEqual(pageAnswer(app, "connect"), "connect: connected")

        // All of the fee carried: no chain taken, so no sync for the paths that wait: approved and balanced.
        pageTap(app, "Balance carried whole")
        let whole = approval(app, "Balance a transaction")
        XCTAssertEqual(whole.dropFirst().first, "\(dappStandIn) asks this wallet to complete a transaction it built, and to hand it back unsubmitted.")
        decide(app, approve: true)
        let balanced = pageAnswer(app, "balance-whole", timeout: 60)
        XCTAssertTrue(balanced.hasPrefix("balance-whole: balanced "), balanced)

        // Part of it carried: the fee takes a chain, which the syncs cannot read: refused before any approval.
        pageTap(app, "Balance carried part")
        XCTAssertEqual(pageAnswer(app, "balance-part", timeout: 60),
                       "balance-part: InternalError: this wallet's Dust could not be synced to pay the fee: 1 Dust chain not synced "
                       + "(after 3 syncs for the paths, the last of which failed)")
        XCTAssertFalse(el(app, "approval-title").exists, "no approval")
    }

    /// The route's row of the NIGHT output the page's "Balance allowance" deploy registers (`Fixtures/dapp-allowance.json`:
    /// made-up NIGHT of the transfer fixture's wallet, 1e9 STAR at height 5), created at `blockTime`.
    private func allowanceNight(_ blockTime: String) -> String {
        "{\"intentHash\":\"0x21f971b3ede4c083d3328062d2d50711bc1387cf4dca2a9dfa7afd2df9365140\",\"outputNo\":0,"
            + "\"tokenType\":\"0x\(String(repeating: "0", count: 64))\",\"value\":\"1000000000\",\"height\":\"5\",\"txIndex\":0,"
            + "\"blockTime\":\"\(blockTime)\",\"spentHeight\":null,\"spentTxIndex\":null,\"registeredForDustGeneration\":false}"
    }

    /// The fixture wallet holding the allowance's NIGHT as a frame brings it, its routes giving the row at `blockTime`;
    /// the stand-in page open and connected.
    private func launchAllowance(_ blockTime: String, extra: [String] = []) throws -> XCUIApplication {
        try XCTSkipIf(dappStandIn.isEmpty, "DAPP_STAND_IN is not set: run scripts/ui-test.sh with DAPP=1")
        let go = "\(dappStandIn)/go"
        let app = launchTransferFixture(extra: ["-UmbraUITestDapp", go, "-UmbraUITestNightRow", allowanceNight(blockTime)] + extra)
        openDapps(app)
        openDapp(app, go)
        pageTap(app, "Connect")
        approval(app, "Connect")
        decide(app, approve: true)
        XCTAssertEqual(pageAnswer(app, "connect"), "connect: connected")
        return app
    }

    func testDappFeeTheAllowanceOfItsRegistrationPays() throws {
        let app = try launchAllowance("2026-12-01T23:53:39.750Z")
        pageTap(app, "Balance allowance")
        let lines = approval(app, "Balance a transaction", timeout: 60)
        XCTAssertEqual(lines.dropFirst().first, "\(dappStandIn) asks this wallet to complete a transaction it built, and to hand it back unsubmitted.")
        let fee = lines.last ?? ""
        XCTAssertTrue(fee.hasPrefix("The fee is ") && fee.hasSuffix(
            " DUST, paid by the Dust the transaction carries: none from this wallet. No other token leaves this wallet or comes back to it."), fee)
        decide(app, approve: true)
        let balanced = pageAnswer(app, "balance-allowance", timeout: 60)
        XCTAssertTrue(balanced.hasPrefix("balance-allowance: balanced "), balanced)
    }

    func testDappFeeAboveWhatItsNightGeneratedIsRefused() throws {
        // A second later: 400 s generated, the allowance asks 401 s' worth.
        let app = try launchAllowance("2026-12-01T23:53:40.750Z")
        pageTap(app, "Balance allowance")
        let refused = pageAnswer(app, "balance-allowance", timeout: 60)
        XCTAssertTrue(refused.hasPrefix("balance-allowance: InvalidRequest: this transaction's fee allowance is more than its NIGHT has generated: "),
                      refused)
        XCTAssertFalse(el(app, "approval-title").exists, "no approval")
    }

    func testDappFeeWhoseNightAFrameHeldDuringTheCatchUpBringsPays() throws {
        // The wallet holds none of the NIGHT at first: refused above what it generated, the catch-up's routes bring
        // nothing, and a frame held during that read brings the row, which is read once the frame is applied.
        let app = try launchAllowance("2026-12-01T23:53:39.750Z", extra: ["-UmbraUITestNightRowInHeldFrame"])
        pageTap(app, "Balance allowance")
        let lines = approval(app, "Balance a transaction", timeout: 60)
        let fee = lines.last ?? ""
        XCTAssertTrue(fee.hasPrefix("The fee is ") && fee.hasSuffix(
            " DUST, paid by the Dust the transaction carries: none from this wallet. No other token leaves this wallet or comes back to it."), fee)
        decide(app, approve: true)
        let balanced = pageAnswer(app, "balance-allowance", timeout: 60)
        XCTAssertTrue(balanced.hasPrefix("balance-allowance: balanced "), balanced)
    }

    func testDappFeeWhoseNightCannotBeReadIsRefused() throws {
        let app = try launchAllowance("2026-12-01T23:53:39.750Z", extra: ["-UmbraUITestNightRowsFail"])
        pageTap(app, "Balance allowance")
        let refused = pageAnswer(app, "balance-allowance", timeout: 60)
        XCTAssertTrue(refused.hasPrefix("balance-allowance: InternalError: the creation time of this wallet's NIGHT the transaction registers could "
            + "not be read: ServerError: ") && refused.contains("the transfer fixture's routes fail"), refused)
        XCTAssertFalse(el(app, "approval-title").exists, "no approval")
    }

    func testDappFeeTooSlowToDismissIsRefused() throws {
        let app = try launchAllowance("2026-12-01T23:53:39.750Z", extra: ["-UmbraUITestSlowToDismiss"])
        pageTap(app, "Balance allowance")
        let refused = pageAnswer(app, "balance-allowance", timeout: 60)
        let words = #"^balance-allowance: InvalidRequest: this transaction would take \d+\.\d{3}ms to dismiss, more than the 5\.000ms the ledger allows for its size$"#
        XCTAssertNotNil(refused.range(of: words, options: .regularExpression), refused)
        XCTAssertFalse(el(app, "approval-title").exists, "no approval")
    }

    func testExampleDappInTheWebView() throws {
        let example = ProcessInfo.processInfo.environment["DAPP_EXAMPLE"] ?? ""
        try XCTSkipIf(example.isEmpty, "DAPP_EXAMPLE is not set: the example dApp's address")
        try XCTSkipIf(materialStandIn.isEmpty, "MATERIAL_STAND_IN is not set: run scripts/ui-test.sh with MATERIAL")
        let counter = ProcessInfo.processInfo.environment["DAPP_COUNTER"] ?? ""
        let closed = ProcessInfo.processInfo.environment["CLOSED_PORT"] ?? ""
        try XCTSkipIf(closed.isEmpty, "CLOSED_PORT is not set: run scripts/ui-test.sh")
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture", "-UmbraUITestDapp", example]
        app.launch()
        // A node where nothing listens: nothing can be submitted. The counter's parameters come from the stand-in.
        setAddress(app, "address-node", "ws://127.0.0.1:\(closed)")
        setAddress(app, "address-material", "\(materialStandIn)/good/")
        save(app, expect: "Saved and synced.")
        let started = Date()
        openDapps(app)
        openDapp(app, example)
        let web = app.webViews.firstMatch
        let isolation = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Cross-origin isolated: '")).firstMatch
        XCTAssertTrue(isolation.waitForExistence(timeout: 90), "the example dApp's page")
        record("dapp-example.txt", "address \(el(app, "dapp-address").label); \(isolation.label); loaded in \(Int(Date().timeIntervalSince(started))) s")
        let ours = web.staticTexts["UmbraDB PIR Wallet"]
        XCTAssertTrue(ours.waitForExistence(timeout: 30), "the app's wallet in the page's list")
        // Its Connect: the one whose tap brings the app's approval (the page lists its bundled web wallet's entry too).
        let connects = web.buttons.matching(NSPredicate(format: "label == 'Connect'"))
        var asked: [String] = []
        for i in 0..<connects.count {
            let connect = connects.element(boundBy: i)
            for _ in 0..<6 where !connect.isHittable { web.swipeUp() }
            connect.tap()
            if el(app, "approval-title").waitForExistence(timeout: 10) {
                asked = approval(app, "Connect")
                break
            }
        }
        XCTAssertFalse(asked.isEmpty, "the app's approval for the page's Connect")
        record("dapp-example.txt", "approval: " + asked.joined(separator: " | "))
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        XCTAssertTrue(el(app, "approval-title").waitForExistence(timeout: 10), "the approval is still open after the background")
        decide(app, approve: true)
        let session = web.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'connected to UmbraDB PIR Wallet on preprod'")).firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 60), "the page's session")
        record("dapp-example.txt", "session: \(session.label)")
        let store = web.staticTexts.matching(NSPredicate(format: "label CONTAINS 'private state store (IndexedDB) written and read back'")).firstMatch
        XCTAssertTrue(store.waitForExistence(timeout: 30))
        record("dapp-example.txt", "store: \(store.label)")

        guard !counter.isEmpty else { return }
        let field = web.textFields.matching(NSPredicate(format: "placeholderValue == 'contract address (64 hex digits)'")).firstMatch
        for _ in 0..<10 where !(field.exists && field.isHittable) { web.swipeUp() }
        // The page keeps the last address it was given: typed only when the field holds another, over it (a double tap
        // selects the whole run of hex digits), in pieces, since a web view busy with the page's work can drop keys.
        let shown = { field.value as? String ?? "" }
        if shown() != counter {
            if shown().isEmpty || shown() == field.placeholderValue { field.tap() } else { field.doubleTap() }
            var rest = Substring(counter)
            while !rest.isEmpty {
                field.typeText(String(rest.prefix(8)))
                rest = rest.dropFirst(8)
            }
        }
        XCTAssertTrue(poll(5) { shown() == counter }, "the counter's address typed: \(shown())")
        if app.toolbars.buttons["Done"].exists { app.toolbars.buttons["Done"].tap() }
        // The counter's panel comes first; the token contract's has an Attach of its own.
        let attach = web.buttons.matching(NSPredicate(format: "label == 'Attach'")).element(boundBy: 0)
        for _ in 0..<4 where !attach.isHittable { web.swipeUp() }
        attach.tap()
        let attached = web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "address \(counter)")).firstMatch
        if !attached.waitForExistence(timeout: 60) {
            // What the page said instead goes to the record before the test fails.
            let lines = web.staticTexts.allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }
            record("dapp-example.txt", "page, not attached: " + lines.suffix(40).joined(separator: " | "))
            XCTFail("the counter attached")
            return
        }
        let increment = web.buttons.matching(NSPredicate(format: "label == 'increment'")).element(boundBy: 0)
        for _ in 0..<4 where !increment.isHittable { web.swipeUp() }
        let calling = Date()
        increment.tap()
        // Checked and proved in the app from the page's key material, then the fee refused: nothing is submitted.
        let refused = web.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Dust is made up'")).firstMatch
        XCTAssertTrue(refused.waitForExistence(timeout: 180), "the call's fee refused")
        record("dapp-example.txt", "increment: \(refused.label); \(Int(Date().timeIntervalSince(calling))) s")
        let lines = web.staticTexts.allElementsBoundByIndex.map(\.label).filter { !$0.isEmpty }
        record("dapp-example.txt", "page: " + lines.suffix(40).joined(separator: " | "))
        app.buttons["dapp-close"].tap()
    }
}
