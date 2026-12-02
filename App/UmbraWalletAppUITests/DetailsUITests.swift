// The Details screen folded (plan 00067, task 7.0.11), as a UI test on the fixture wallet: every section folded at
// launch, the last full sync and the last incremental one at the top, each section opened and closed by a tap on its
// header and left as it was while the app runs, the earlier syncs' last 4 and the button to the sheet of all of them
// with their count; folded again at a new launch and after a wallet is opened. What it reads is written to
// `CHECKS/details.txt`, the screenshots to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    /// The sections of Details, top to bottom, as the fixture wallet shows them (it has ledger parameters); the transfers
    /// sent and the prover (plan 00068) are last.
    static let detailsSections = ["last-full", "last-incremental", "last-update", "socket", "sizes", "scan", "parameters", "transfers", "prover"]

    /// Incremental syncs from the status's popover, one after the other (the fixture's takes 0.3 s).
    func syncAgain(_ app: XCUIApplication, times: Int) {
        for _ in 0..<times {
            openStatus(app)
            app.buttons["sync-incremental"].tap()
            Thread.sleep(forTimeInterval: 1)
            waitForSynced(app)
        }
    }

    func testDetailsFolded() throws {
        let app = launch(fixture: true)
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        tab(app, "Details")
        let headers = Self.detailsSections.map { app.sectionHeader($0) }
        XCTAssertTrue(headers[0].waitForExistence(timeout: 5))
        // Every section folded, in order, the two syncs at the top. A list draws its rows only as they come into view:
        // with the last update's section the last ones lie below the screen's foot until scrolled to. The order is
        // compared between headers drawn at the same time; then back to the top.
        var labels: [String] = []
        for (key, header) in zip(Self.detailsSections, headers) {
            if !header.exists { app.reveal(header) }
            XCTAssertTrue(header.exists, key)
            XCTAssertEqual(header.value as? String, "Folded", key)
            labels.append(header.label)
        }
        app.reveal(headers[0])
        for (above, below) in zip(headers, headers.dropFirst()) where above.exists && below.exists {
            XCTAssertLessThan(above.frame.minY, below.frame.minY, "\(above.identifier) above \(below.identifier)")
        }
        app.reveal(headers.last!)
        for (above, below) in zip(headers, headers.dropFirst()) where above.exists && below.exists {
            XCTAssertLessThan(above.frame.minY, below.frame.minY, "\(above.identifier) above \(below.identifier)")
        }
        app.reveal(headers[0])
        XCTAssertFalse(app.staticTexts["shielded · scan"].exists, "no phase while folded")
        XCTAssertFalse(app.buttons["measure-scan"].exists)
        XCTAssertFalse(app.buttons["section-earlier"].exists, "one report: no earlier sync")
        XCTAssertTrue(headers[0].label.hasPrefix("Last full sync, 1.37 s"), headers[0].label)
        XCTAssertTrue(headers[1].label.hasPrefix("Last incremental sync"), headers[1].label)
        record("details.txt", "folded at launch\t\(labels.joined(separator: " | "))")
        try shot("details-folded")

        // Each opened, its content there, then closed.
        app.openSection("last-full")
        XCTAssertTrue(app.staticTexts["shielded · scan"].waitForExistence(timeout: 5))
        XCTAssertTrue(el(app, "requests-full").exists)
        try shot("details-full-open")
        app.closeSection("last-full")
        XCTAssertFalse(app.staticTexts["shielded · scan"].exists)
        app.openSection("last-incremental")
        XCTAssertTrue(app.staticTexts["none-incremental"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["none-incremental"].label, "None yet")
        app.closeSection("last-incremental")
        app.openSection("last-update")
        XCTAssertTrue(app.staticTexts["none-update"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["none-update"].label, "None yet")
        app.closeSection("last-update")
        app.openSection("socket")
        XCTAssertTrue(app.buttons["socket-resync"].waitForExistence(timeout: 5), "the fixture does not follow")
        app.closeSection("socket")
        app.openSection("sizes")
        XCTAssertTrue(app.staticTexts["Held on this device"].waitForExistence(timeout: 5))
        app.closeSection("sizes")
        app.openSection("scan")
        XCTAssertTrue(app.buttons["measure-scan"].waitForExistence(timeout: 5))
        app.closeSection("scan")
        app.openSection("parameters")
        XCTAssertTrue(app.staticTexts["A shielded path's root stays accepted"].waitForExistence(timeout: 5))
        try shot("details-parameters-open")
        app.closeSection("parameters")
        app.openSection("transfers")
        XCTAssertTrue(el(app, "transfers-none").waitForExistence(timeout: 5), "the fixture sent nothing")
        app.closeSection("transfers")
        app.openSection("prover")
        // Its content runs past the screen's foot: brought into view before it is looked for.
        let download = app.buttons["prover-download"]
        app.reveal(download)
        XCTAssertTrue(download.exists)
        app.closeSection("prover")
        XCTAssertFalse(download.exists)

        // Six incremental syncs: the last at the top, five earlier (the full one stays at the top).
        syncAgain(app, times: 6)
        tab(app, "Details")
        let incremental = app.sectionHeader("last-incremental")
        app.revealSection("last-incremental")
        XCTAssertTrue(incremental.label.hasPrefix("Last incremental sync, 1.37 s"), incremental.label)
        XCTAssertTrue(app.sectionHeader("last-full").label.hasPrefix("Last full sync, 1.37 s"))
        app.openSection("earlier")
        let rows = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'incremental sync, ' AND label ENDSWITH ' UTC'"))
        let all = app.buttons["earlier-all"]
        app.reveal(all)
        XCTAssertEqual(rows.count, 4, "the last 4")
        XCTAssertEqual(all.label, "See all 5 syncs")
        record("details.txt", "earlier\t\(rows.count) rows\t\(all.label)")
        try shot("details-earlier")
        all.tap()
        let count = app.staticTexts["syncs-count"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.hasPrefix("5 earlier syncs, newest first"), count.label)
        let sheet = app.collectionViews.containing(.staticText, identifier: "syncs-count").firstMatch
        XCTAssertEqual(sheet.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'incremental sync, '")).count, 5)
        record("details.txt", "sheet\t\(count.label)")
        try shot("details-syncs-sheet")
        app.buttons["Done"].tap()
        XCTAssertTrue(count.waitForNonExistence(timeout: 5))

        // Left as they were while the app runs: Earlier syncs open after a visit to another screen.
        tab(app, "Wallet")
        tab(app, "Details")
        app.revealSection("earlier")
        XCTAssertEqual(app.sectionHeader("earlier").value as? String, "Open")

        // Folded again after a wallet is opened (Logout, then the fixture again) and at a new launch.
        logout(app)
        app.buttons["restore-wallet"].tap()
        let field = app.textViews["mnemonic-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(Self.publicPhrase)
        app.buttons["open-wallet"].tap()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        tab(app, "Details")
        XCTAssertTrue(headers[0].waitForExistence(timeout: 5))
        for (key, header) in zip(Self.detailsSections, headers) {
            if !header.exists { app.reveal(header) }
            XCTAssertEqual(header.value as? String, "Folded", "\(key) after an open")
        }
        app.terminate()
        let again = launch(fixture: true)
        XCTAssertTrue(el(again, "token-twUSDC").waitForExistence(timeout: 20))
        tab(again, "Details")
        let first = again.sectionHeader("last-full")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        for key in Self.detailsSections {
            let header = again.sectionHeader(key)
            if !header.exists { again.reveal(header) }
            XCTAssertEqual(header.value as? String, "Folded", "\(key) at a new launch")
        }
    }
}
