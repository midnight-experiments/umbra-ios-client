// The two sync sections of Details after a relaunch (plan 00067, task 7.0.13), as a UI test through the stand-in: a full
// sync and an incremental one, then a new launch whose own sync the stand-in holds at its first request; both headers
// read with their durations and times, equal to those before the launch, while that sync still waits. The size of the
// saved reports (`reports.plist` in the wallet's folder) is written to `CHECKS/saved-reports.txt`, the screenshot of
// Details after the launch to `SHOTS`. The wallet is the BIP-39 test phrase of zero entropy (public).

import XCTest

extension UmbraWalletAppUITests {
    func testSyncSectionsAfterARelaunch() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: true, follow: false)
        restore(app, Self.publicPhrase)
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        Thread.sleep(forTimeInterval: 1)
        waitForSynced(app)
        tab(app, "Details")
        let full = syncHeader(app, full: true).label
        let incremental = syncHeader(app, full: false).label
        XCTAssertTrue(full.hasPrefix("Last full sync, ") && full.hasSuffix(" UTC"), full)
        XCTAssertTrue(incremental.hasPrefix("Last incremental sync, ") && incremental.hasSuffix(" UTC"), incremental)
        let saved = try walletsFolder()
        let sizes = files(under: saved).filter { $0.hasSuffix("/reports.plist") }.map { path -> String in
            let bytes = (try? FileManager.default.attributesOfItem(atPath: saved.appendingPathComponent(path).path)[.size] as? Int) ?? -1
            return "\(path) \(bytes) bytes"
        }
        XCTAssertEqual(sizes.count, 1, "one saved file of reports")
        record("saved-reports.txt", "before the launch\t\(full)\t\(incremental)\t\(sizes.joined(separator: " "))")

        // A new launch: its sync waits at the manifest while both headers are read.
        control("mark", body: "relaunch, the launch's sync held")
        control("hold", body: #"{"match":"^/mod-shielded/[0-9]+/manifest","ms":40000,"times":1}"#)
        app.terminate()
        let again = XCUIApplication()
        again.launch()
        XCTAssertTrue(poll(30) { self.control("held", method: "GET").contains(#""waiting":1"#) }, "the launch's sync held")
        tab(again, "Details")
        XCTAssertTrue(again.sectionHeader("last-full").waitForExistence(timeout: 20), "the wallet opened from the Keychain")
        let fullAgain = syncHeader(again, full: true).label
        let incrementalAgain = syncHeader(again, full: false).label
        XCTAssertEqual(fullAgain, full, "the last full sync after the launch")
        XCTAssertTrue(incrementalAgain.hasPrefix(incremental), "the last incremental sync after the launch: \(incrementalAgain)")
        XCTAssertTrue(control("held", method: "GET").contains(#""waiting":1"#), "read before the launch's sync ended")
        record("saved-reports.txt", "after the launch, its sync held\t\(fullAgain)\t\(incrementalAgain)")
        try shot("details-after-relaunch")
        // Open, the last full sync shows its phases as before.
        again.openSection("last-full")
        XCTAssertTrue(again.staticTexts["shielded · scan"].waitForExistence(timeout: 5))
        try shot("details-after-relaunch-full")
        waitForSynced(again)
    }
}
