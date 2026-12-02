// The status's popover (plan 00067, task 7.0.12; plan 00072, task 6.9), as UI tests on the simulator: its eight rows read
// against the fixture wallet (Last sync, KB up, KB down, WebSocket enabled, Files, Files' last height, Incoming, Last
// update), Incremental Sync, Full Sync (a full sync, and
// the wallet still open) and Details; the popover at the largest accessibility text size, every row and button inside
// the screen; through the stand-in, during a sync held at its first request (both sync buttons disabled, the step under
// way in the first row) and with a problem (every Dust request closed: its message), on the Wallet, Details and Config
// screens at the default and the largest text size; and a Full Sync of a live wallet that keeps its key (a new launch
// opens it from the Keychain) and follows again. The text size is the launch argument `-UIPreferredContentSizeCategoryName`,
// so the simulator's own setting is not changed. What the tests read is written to `CHECKS/status.txt`, the screenshots
// to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    /// The largest accessibility text size.
    static let largestText = "UICTContentSizeCategoryAccessibilityXXXL"

    /// A row's value in the status's popover: `status-last-sync`, `status-up`, `status-down`, `status-socket`,
    /// `status-files`, `status-height`, `status-incoming`, `status-update`.
    func statusValue(_ app: XCUIApplication, _ id: String) -> String {
        el(app, id).value as? String ?? ""
    }

    /// Opens the status's popover on the screen shown.
    func openStatus(_ app: XCUIApplication) {
        app.buttons["sync-status"].tap()
        XCTAssertTrue(app.buttons["sync-incremental"].waitForExistence(timeout: 5), "the status's popover")
    }

    /// Closes the status's popover by a tap outside it, at the screen's left edge.
    func closeStatus(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.55)).tap()
        XCTAssertTrue(app.buttons["sync-incremental"].waitForNonExistence(timeout: 5), "the popover closed")
    }

    /// The popover on each of the three screens, a screenshot of each as it opens (`<name>-wallet`, `-details`,
    /// `-config`), then `check`, then a screenshot as `check` left it (`…-end`: scrolled to its end, when it scrolls).
    func statusOnEachScreen(_ app: XCUIApplication, _ name: String, check: () -> Void = {}) throws {
        for screen in ["Wallet", "Details", "Config"] {
            tab(app, screen)
            openStatus(app)
            try shot("\(name)-\(screen.lowercased())")
            check()
            try shot("\(name)-\(screen.lowercased())-end")
            closeStatus(app)
        }
    }

    /// Every row and button of the popover is inside it, scrolled to when it scrolls, none wider than it; the popover is
    /// inside the screen and no wider than an iPhone 13's screen (390 points) less 20 points a side.
    func statusFits(_ app: XCUIApplication, _ what: String) {
        let screen = app.windows.firstMatch.frame
        let list = app.scrollViews.containing(.button, identifier: "sync-incremental").firstMatch
        XCTAssertTrue(list.exists, "the popover's list \(what)")
        XCTAssertTrue(screen.contains(list.frame), "the popover inside the screen \(what): \(list.frame)")
        XCTAssertLessThanOrEqual(list.frame.width, 350, "the popover's width \(what)")
        var rows: [String] = []
        for id in ["status-last-sync", "status-up", "status-down", "status-socket", "status-files", "status-height", "status-incoming", "status-update",
                   "sync-incremental", "sync-full", "status-details"] {
            let e = el(app, id)
            // A row being drawn again has no frame for a moment (a null rectangle, which `contains` takes as inside).
            let placed = { e.exists && !e.frame.isNull && !e.frame.isInfinite && !e.frame.isEmpty }
            let inside = { placed() && list.frame.insetBy(dx: -0.5, dy: -0.5).contains(e.frame) }
            // Drags of just the distance that brings the element inside: up by what overflows the list's foot, down by
            // what lies above its top (a swipe moves a row this tall past the list). A row not placed lies below the
            // rows checked before it: up by half the list.
            // A `while`: a `for … where` would ask the element 10 times even once it is inside, which slows the checks
            // past the sync held for them.
            var drags = 0
            while drags < 10, !inside() {
                drags += 1
                let top = list.frame.minY + 24, bottom = list.frame.maxY - 24
                let needed = !placed() ? -(bottom - top) / 2
                    : e.frame.maxY > list.frame.maxY ? -(e.frame.maxY - list.frame.maxY + 12) : list.frame.minY - e.frame.minY + 12
                // At least 48 points: a shorter drag is not taken as a scroll.
                let shift = needed < 0 ? min(needed, -48) : max(needed, 48)
                let from = shift < 0 ? bottom : top
                let to = max(top, min(bottom, from + shift))
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: list.frame.midX, dy: from))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: list.frame.midX, dy: to)))
            }
            XCTAssertTrue(e.exists, "\(id) \(what)")
            XCTAssertTrue(inside(), "\(id) inside the popover \(what): \(e.frame) in \(list.frame)")
            let f = e.frame
            rows.append(!(f.isNull || f.isInfinite) ? "\(id) \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height))" : "\(id) not placed")
        }
        record("status.txt", "fits \(what)\tpopover \(list.frame)\t\(rows.joined(separator: "; "))")
    }

    /// The fixture wallet: the eight rows, then Incremental Sync, Full Sync and Details.
    func testStatusPopover() throws {
        let app = launch(fixture: true)
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        openStatus(app)
        let last = statusValue(app, "status-last-sync")
        XCTAssertNotNil(last.range(of: #"^\d\d:\d\d:\d\d\x{00A0}UTC, 1\.37\x{00A0}s$"#, options: .regularExpression), last)
        XCTAssertEqual(statusValue(app, "status-up"), "482.7")
        XCTAssertEqual(statusValue(app, "status-down"), "3,218.7")
        XCTAssertEqual(statusValue(app, "status-socket"), "No")
        XCTAssertEqual(statusValue(app, "status-files"), "Read by syncs only")
        XCTAssertEqual(statusValue(app, "status-height"), "3,652,800")
        XCTAssertEqual(statusValue(app, "status-incoming"), "None")
        XCTAssertEqual(statusValue(app, "status-update"), "None yet")
        XCTAssertTrue(app.staticTexts["Deletes what is synced on this device, keeps the key, and reads everything again"].exists)
        XCTAssertTrue(app.buttons["sync-incremental"].isEnabled)
        XCTAssertTrue(app.buttons["sync-full"].isEnabled)
        record("status.txt", "fixture\t\(last)\t\(statusValue(app, "status-up"))\t\(statusValue(app, "status-down"))\t"
            + "\(statusValue(app, "status-socket"))\t\(statusValue(app, "status-height"))")
        try shot("status-fixture")

        // Incremental Sync: the popover closes, and an incremental sync shows in Details.
        app.buttons["sync-incremental"].tap()
        XCTAssertTrue(app.buttons["sync-incremental"].waitForNonExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        waitForSynced(app)
        tab(app, "Details")
        XCTAssertTrue(syncHeader(app, full: false).label.hasPrefix("Last incremental sync, 1.37 s"))
        let fullBefore = syncHeader(app, full: true).label

        // Full Sync: a full sync, newer than the first; the first among the earlier syncs; the wallet still open.
        Thread.sleep(forTimeInterval: 1.5)
        openStatus(app)
        app.buttons["sync-full"].tap()
        Thread.sleep(forTimeInterval: 1)
        waitForSynced(app)
        let fullAfter = syncHeader(app, full: true).label
        XCTAssertTrue(fullAfter.hasPrefix("Last full sync, 1.37 s"), fullAfter)
        XCTAssertNotEqual(fullAfter, fullBefore, "a new full sync")
        let earlier = earlierSyncs(app)
        XCTAssertTrue(earlier.contains("first sync, "), earlier)
        record("status.txt", "full sync\t\(fullBefore) → \(fullAfter)\t\(earlier)")
        XCTAssertTrue(el(app, "token-twUSDC").exists || app.tabBars.buttons["Receive"].exists, "the wallet still open")

        // Details: the popover closes on the Details screen.
        tab(app, "Wallet")
        openStatus(app)
        app.buttons["status-details"].tap()
        // Details keeps where it was scrolled (to the earlier syncs, above): its first header brought into view.
        app.revealSection("last-full")
        XCTAssertTrue(app.sectionHeader("last-full").waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Details"].isSelected)
        XCTAssertFalse(app.buttons["sync-incremental"].exists)
    }

    /// At rest, following (the fixture's made-up following), at the default and the largest text size, on each screen:
    /// "Yes, connected", the following's height, every row and button inside the screen.
    func testStatusPopoverAtRest() throws {
        for size in [nil, Self.largestText] {
            let app = XCUIApplication()
            app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture", "-UmbraUITestFixtureFollowing"]
                + (size.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
            app.launch()
            XCTAssertTrue(app.staticTexts["pending-when"].waitForExistence(timeout: 20))
            let name = size == nil ? "status-rest" : "status-rest-large"
            try statusOnEachScreen(app, name) {
                record("status.txt", "\(name)\t\(statusValue(app, "status-last-sync")) | \(statusValue(app, "status-socket"))")
                XCTAssertEqual(statusValue(app, "status-socket"), "Yes, connected")
                XCTAssertEqual(statusValue(app, "status-files"), "In step with the WebSocket")
                XCTAssertEqual(statusValue(app, "status-height"), "3,652,802")
                XCTAssertEqual(statusValue(app, "status-incoming"), "1 coin")
                statusFits(app, name)
            }
            app.terminate()
        }
    }

    /// Through the stand-in, not following: a sync held at its manifest (both sync buttons disabled, the steps under way)
    /// and a sync whose Dust requests are closed (its message), on each screen, at the default and the largest text size.
    func testStatusPopoverDuringASyncAndAProblem() throws {
        // Set up at the default size (Config's fields are reached without scrolling); the largest size is a new launch,
        // which opens the same wallet from the Keychain with the same configuration.
        var app = launch(fixture: false)
        try configureStandIn(app, persist: true, follow: false)
        restore(app, Self.publicPhrase)
        for size in [nil, Self.largestText] {
            if let size {
                app.terminate()
                app = XCUIApplication()
                app.launchArguments = ["-UIPreferredContentSizeCategoryName", size]
                app.launch()
                waitForSynced(app)
            }
            let suffix = size == nil ? "" : "-large"

            // During a sync, held at its manifest (after the files' tails and the scan): 58 s (under the request's 60 s
            // timeout), or about 120 s at the largest size, where the checks scroll through eight rows: a request times out
            // after 60 s and is sent again (twice at most), so the first two are held 61 s each and the third is answered.
            control("mark", body: "status: a sync held\(suffix)")
            control("hold", body: size == nil ? #"{"match":"^/mod-shielded/[0-9]+/manifest","ms":58000,"times":1}"#
                : #"{"match":"^/mod-shielded/[0-9]+/manifest","ms":61000,"times":2}"#)
            tab(app, "Wallet")
            openStatus(app)
            app.buttons["sync-incremental"].tap()
            XCTAssertTrue(poll(20) { self.control("held", method: "GET").contains(#""waiting":1"#) }, "the manifest held")
            try statusOnEachScreen(app, "status-syncing\(suffix)") {
                XCTAssertFalse(app.buttons["sync-incremental"].isEnabled, "disabled while a sync runs")
                XCTAssertFalse(app.buttons["sync-full"].isEnabled, "disabled while a sync runs")
                XCTAssertEqual(statusValue(app, "status-last-sync"), "Asking the server what it holds")
                record("status.txt", "syncing\(suffix)\t\(statusValue(app, "status-last-sync"))")
                statusFits(app, "syncing\(suffix)")
            }
            waitForSynced(app)

            // A problem: every Dust request closed.
            control("mark", body: "status: a problem\(suffix)")
            control("fail", body: #"{"prefix":"/mod-dust/"}"#)
            tab(app, "Wallet")
            openStatus(app)
            app.buttons["sync-incremental"].tap()
            let problem = app.staticTexts["status-problem"]
            XCTAssertTrue(poll(60) {
                app.buttons["sync-status"].label.hasSuffix("a problem")
            }, "the sync failed")
            try statusOnEachScreen(app, "status-problem\(suffix)") {
                XCTAssertTrue(problem.exists)
                XCTAssertTrue(app.buttons["sync-incremental"].isEnabled)
                record("status.txt", "problem\(suffix)\t\(problem.label)")
                statusFits(app, "problem\(suffix)")
            }
            control("clear")
        }
    }

    /// Full Sync of a live wallet through the stand-in, following: a full sync (the files read again from their start),
    /// following again after it, and the key kept: a new launch opens the wallet from the Keychain.
    func testFullSyncKeepsTheKey() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        restore(app, Self.publicPhrase)
        let following = NSPredicate(format: "label ENDSWITH 'following new heights'")
        wait(for: [expectation(for: following, evaluatedWith: app.buttons["sync-status"])], timeout: 60)
        tab(app, "Details")
        let before = syncHeader(app, full: true).label
        control("mark", body: "Full Sync")
        let files = received("/mod-shielded/file/commitments")
        Thread.sleep(forTimeInterval: 1.5)
        openStatus(app)
        XCTAssertEqual(statusValue(app, "status-socket"), "Yes, connected")
        app.buttons["sync-full"].tap()
        Thread.sleep(forTimeInterval: 1)
        waitForSynced(app)
        wait(for: [expectation(for: following, evaluatedWith: app.buttons["sync-status"])], timeout: 60)
        let after = syncHeader(app, full: true).label
        XCTAssertNotEqual(after, before, "a new full sync")
        XCTAssertGreaterThan(received("/mod-shielded/file/commitments"), files, "the commitments file read again")
        record("status.txt", "full sync, live\t\(before) → \(after)\t\(try walletStores().joined(separator: " "))")
        // The key kept: a new launch opens the wallet from the Keychain, with no words typed.
        app.terminate()
        let again = XCUIApplication()
        again.launch()
        waitForSynced(again)
        XCTAssertTrue(publicPhraseToken(again).waitForExistence(timeout: 10))
    }
}
