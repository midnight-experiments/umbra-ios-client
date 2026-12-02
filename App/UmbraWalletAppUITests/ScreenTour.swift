// A screenshot of the first screen and of each screen of the fixture wallet, with the tab bar under it (three entries
// with no wallet open, five with one), Details folded and with its sections open, and Logout's confirmation, written to
// the folder `SHOTS` names, to look at what was built: clipped,
// overlapping or empty content shows there (`scripts/ui-test.sh tour`). It is skipped unless `SHOTS` is set, so
// a run of the UI tests skips it. The fixture wallet's figures are made up; no request is sent and no secret is near.
// What each screen read is written to `SHOTS/tour.txt` (heights, balances, coin positions).

import XCTest

final class ScreenTour: XCTestCase {
    private var shots: URL? { ProcessInfo.processInfo.environment["SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) } }
    private var notes: [String] = []

    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) throws {
        guard let shots else { return }
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        Thread.sleep(forTimeInterval: 0.6)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: shots.appendingPathComponent("\(name).png"))
    }

    /// The first element of any kind with this identifier (a row's label and the row itself can both carry it).
    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func reveal(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func testTourFixture() throws {
        try XCTSkipIf(shots == nil, "SHOTS is not set: run scripts/ui-test.sh tour")
        let app = XCUIApplication()
        // No wallet open: the first screen, and the tab bar's three entries.
        app.launchArguments = ["-UmbraUITestReset"]
        app.launch()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 20))
        try shot("first-screen")
        notes.append("tab bar, no wallet: \(app.tabBars.buttons.allElementsBoundByIndex.map(\.label).joined(separator: ", "))")
        app.terminate()

        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture"]
        app.launch()
        let status = app.buttons["sync-status"]
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        XCTAssertTrue(any(app, "token-twUSDC").waitForExistence(timeout: 20))
        try shot("wallet")
        notes.append("status: \(status.label)")
        notes.append("tab bar, a wallet open: \(app.tabBars.buttons.allElementsBoundByIndex.map(\.label).joined(separator: ", "))")

        let token = any(app, "token-twUSDC")
        token.tap()
        let coin = any(app, "coin-70001")
        XCTAssertTrue(coin.waitForExistence(timeout: 5))
        coin.tap()
        try shot("token-coins")
        notes.append("\(token.label); \(coin.label)")
        coin.tap()
        token.tap()

        app.staticTexts["dust-balance"].tap()
        XCTAssertTrue(any(app, "chain-1052").waitForExistence(timeout: 5))
        try shot("dust-chains")
        app.staticTexts["dust-balance"].tap()

        status.tap()
        XCTAssertTrue(app.buttons["sync-incremental"].waitForExistence(timeout: 5))
        try shot("status")
        app.buttons["status-details"].tap()
        // Details folded, then the last full sync open, its total and its requests.
        XCTAssertTrue(app.sectionHeader("last-full").waitForExistence(timeout: 5))
        try shot("details")
        notes.append("details: \((["last-full", "last-incremental", "socket", "sizes", "scan", "parameters"].map { app.sectionHeader($0).label }).joined(separator: " | "))")
        app.openSection("last-full")
        try shot("details-full")
        app.swipeUp()
        try shot("details-total")
        any(app, "requests-full").tap()
        app.swipeUp()
        try shot("details-requests")
        app.closeSection("last-full")
        app.openSection("scan")
        app.reveal(app.buttons["measure-scan"])
        app.buttons["measure-scan"].tap()
        XCTAssertTrue(app.staticTexts["75,000 entries"].waitForExistence(timeout: 10))
        app.openSection("parameters")
        app.swipeUp()
        try shot("details-scan-parameters")
        app.closeSection("scan")
        app.closeSection("parameters")

        // Six more syncs: the last incremental one at the top, four of the five earlier syncs listed, and the sheet of all.
        for _ in 0..<6 {
            status.tap()
            XCTAssertTrue(app.buttons["sync-incremental"].waitForExistence(timeout: 5))
            app.buttons["sync-incremental"].tap()
            Thread.sleep(forTimeInterval: 1)
            let synced = NSPredicate(format: "NOT (label CONTAINS 'syncing')")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: synced, object: status)], timeout: 20), .completed)
        }
        app.openSection("earlier")
        app.reveal(app.buttons["earlier-all"])
        try shot("details-earlier")
        notes.append("earlier: \(app.buttons["earlier-all"].label)")
        app.buttons["earlier-all"].tap()
        XCTAssertTrue(app.staticTexts["syncs-count"].waitForExistence(timeout: 5))
        try shot("details-syncs-sheet")
        app.buttons["Done"].tap()

        app.tabBars.buttons["Config"].tap()
        XCTAssertTrue(app.textFields["address-server"].waitForExistence(timeout: 5))
        try shot("config")
        app.swipeUp()
        try shot("config-sync")
        reveal(app, app.buttons["logout"])
        // The list's end: Logout and its text above the tab bar.
        app.swipeUp()
        try shot("config-wallet")
        // Logout's confirmation, cancelled.
        app.buttons["logout"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        try shot("config-logout-confirmation")
        app.alerts.firstMatch.buttons["Cancel"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))

        app.tabBars.buttons["Wallet"].tap()
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5))
        try shot("receive")
        app.buttons["Done"].tap()
        app.openSend()
        XCTAssertTrue(app.buttons["send-review"].waitForExistence(timeout: 5))
        app.buttons["send-review"].tap()
        try shot("send-form")
        app.buttons["Close"].tap()

        // The fixture's made-up following: the banner of a coin seen and not fetched, the status and the WebSocket's card.
        app.terminate()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture", "-UmbraUITestFixtureFollowing"]
        app.launch()
        XCTAssertTrue(app.staticTexts["pending-when"].waitForExistence(timeout: 20))
        try shot("wallet-following")
        notes.append("following: \(app.staticTexts["pending-when"].label); status: \(app.buttons["sync-status"].label)")
        app.buttons["sync-status"].tap()
        XCTAssertTrue(app.buttons["sync-incremental"].waitForExistence(timeout: 5))
        try shot("status-following")
        app.buttons["status-details"].tap()
        app.openSection("socket")
        try shot("details-socket")

        if let shots {
            try (notes.joined(separator: "\n") + "\n").write(to: shots.appendingPathComponent("tour.txt"), atomically: true, encoding: .utf8)
        }
    }
}
