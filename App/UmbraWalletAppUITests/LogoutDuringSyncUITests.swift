// Logout while a sync runs (plan 00067, task 7.0.16), as UI tests on the simulator through the stand-in server
// (`scripts/stand-in-server.mjs --control`, started by `scripts/ui-test.sh`): Logout is offered while a sync runs, its
// confirmation says the sync stops, and confirmed it closes the wallet within a few seconds with no server waited for;
// nothing of the wallet is left in the app's folder, also once the held request is released and a few seconds pass; a
// new launch opens no wallet (the Keychain holds no key); and the same words open the wallet again with a full sync.
// Once with a file of an Incremental Sync held (the wallet's files of its first sync on disk), once with the server
// down (every request closed without an answer and the topics' socket refused) after a sync, with Incremental Sync
// tapped just before. The wallet is the BIP-39 test phrase of zero entropy (public). What each test read is written to
// `CHECKS/logout-during-sync.txt`, the screenshots to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    /// The requests the app sent the stand-in so far, under any path (its control routes, which the stand-in does not
    /// count, and the topics' socket aside).
    func appRequests() -> Int {
        received("/")
    }

    /// Logout on Config while a request may run: the button offered, its confirmation read and confirmed; returns the
    /// confirmation's text and the seconds from the tap on Logout to the first screen. The stand-in's log is marked once
    /// the first screen shows.
    func logoutNow(_ app: XCUIApplication, shot name: String) throws -> (text: String, seconds: Double) {
        tab(app, "Config")
        let button = app.buttons["logout"]
        // Swipes to the list's end, where Logout sits above its text, clear of the tab bar (short drags to centre it can
        // take longer than a held request while the screens change during a sync).
        bring(app, button)
        app.swipeUp()
        XCTAssertTrue(button.isHittable, "Logout on the screen")
        XCTAssertTrue(button.isEnabled, "Logout offered")
        button.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Logout's confirmation")
        let text = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        try shot(name)
        let started = Date()
        alert.buttons["Logout"].tap()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 30), "the first screen")
        let seconds = Date().timeIntervalSince(started)
        control("mark", body: "Logout confirmed: the first screen")
        return (text, seconds)
    }

    /// Every file of a wallet in the app's folder.
    func walletFiles() -> [String] {
        (try? files(under: walletsFolder())) ?? []
    }

    /// After Logout: nothing of the wallet in the app's folder; a new launch opens no wallet; the same words open the
    /// wallet again with a full sync. `ready` lets the stand-in answer again before the words are typed.
    func afterLogout(_ app: XCUIApplication, ready: () -> Void) throws {
        XCTAssertFalse(app.buttons["sync-status"].exists, "no wallet shown")
        app.terminate()
        let again = XCUIApplication()
        again.launch()
        XCTAssertTrue(again.buttons["create-wallet"].waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(again.buttons["sync-status"].exists, "no wallet opened from the Keychain")
        record("logout-during-sync.txt", "new launch\tthe first screen, no wallet opened")
        ready()
        control("mark", body: "the same words after Logout")
        restore(again, Self.publicPhrase)
        tab(again, "Details")
        let header = syncHeader(again, full: true)
        XCTAssertTrue(header.label.hasPrefix("Last full sync, "), header.label)
        record("logout-during-sync.txt", "opened again\t\(header.label)\t\(walletFiles().count) files")
    }

    /// An Incremental Sync held at the commitments file's read (60 s), the wallet's files of its first sync on disk (not
    /// following, so no update of the follower's takes the hold): Logout, confirmed during the hold, shows the first
    /// screen within 5 s with no file of the wallet left; none either once the held request is released (the stand-in
    /// sends it on, the app no longer asks) and 5 s pass, and no request from the app after Logout.
    func testLogoutDuringAHeldSync() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: true, follow: false)
        restore(app, Self.publicPhrase)
        let before = walletFiles()
        XCTAssertFalse(before.isEmpty, "the wallet's files of its first sync")
        record("logout-during-sync.txt", "held\tfiles before Logout\t\(before.count)")
        control("mark", body: "Incremental Sync held at the commitments file; Logout during it")
        control("hold", body: #"{"match":"^/shielded/[0-9]+/file/commitments","ms":60000,"times":1}"#)
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        XCTAssertTrue(poll(60) { self.control("held", method: "GET").contains(#""waiting":1"#) }, "the commitments file's read held")
        let status = app.buttons["sync-status"]
        XCTAssertTrue(status.label.contains("syncing"), status.label)
        record("logout-during-sync.txt", "held\tstatus\t\(status.label)")

        let (text, seconds) = try logoutNow(app, shot: "logout-during-sync-confirmation")
        let sent = appRequests()
        record("logout-during-sync.txt", "held\tconfirmation\t\(text)")
        record("logout-during-sync.txt", "held\tfirst screen after\t\(String(format: "%.2f", seconds)) s")
        XCTAssertTrue(text.contains("Syncing stops now, with no server waited for."), text)
        XCTAssertLessThan(seconds, 5, "the wallet closed within a few seconds")
        XCTAssertTrue(control("held", method: "GET").contains(#""waiting":1"#), "the request still held at the stand-in")
        try shot("logout-during-sync-first-screen")
        XCTAssertEqual(walletFiles(), [], "nothing of the wallet left")

        XCTAssertTrue(poll(75) { self.control("held", method: "GET").contains(#""waiting":0"#) }, "the held request released")
        Thread.sleep(forTimeInterval: 5)
        let after = walletFiles()
        record("logout-during-sync.txt", "held\tfiles 5 s after the release\t\(after.count)")
        XCTAssertEqual(after, [], "nothing of the wallet written after the release")
        control("mark", body: "5 s after the held request's release")
        XCTAssertEqual(appRequests(), sent, "no request from the app after Logout")
        record("logout-during-sync.txt", "held\trequests after Logout\t\(appRequests() - sent)")
        try afterLogout(app) {}
    }

    /// The server down after a sync: every request closed without an answer and the topics' socket refused, Incremental
    /// Sync tapped, then Logout at once: the first screen within 5 s, no file of the wallet left, none 10 s later (the
    /// follower's tail reads come every 10 s), and no request from the app after it.
    func testLogoutWithTheServerDown() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        restore(app, Self.publicPhrase)
        let before = walletFiles()
        XCTAssertFalse(before.isEmpty, "the wallet's files")
        record("logout-during-sync.txt", "down\tfiles before Logout\t\(before.count)")
        control("mark", body: "the server down: every request closed, the socket refused; Incremental Sync, then Logout")
        control("fail", body: #"{"prefix":"/"}"#)
        control("socket", body: #"{"open":false}"#)
        openStatus(app)
        app.buttons["sync-incremental"].tap()

        let (text, seconds) = try logoutNow(app, shot: "logout-server-down-confirmation")
        let sent = appRequests()
        record("logout-during-sync.txt", "down\tconfirmation\t\(text)")
        record("logout-during-sync.txt", "down\tfirst screen after\t\(String(format: "%.2f", seconds)) s")
        XCTAssertLessThan(seconds, 5, "the wallet closed within a few seconds")
        XCTAssertEqual(walletFiles(), [], "nothing of the wallet left")
        Thread.sleep(forTimeInterval: 10)
        XCTAssertEqual(walletFiles(), [], "nothing of the wallet written after it")
        control("mark", body: "10 s after Logout")
        XCTAssertEqual(appRequests(), sent, "no request from the app after Logout")
        record("logout-during-sync.txt", "down\trequests after Logout\t\(appRequests() - sent)")
        try afterLogout(app) {
            control("clear")
            control("socket", body: #"{"open":true}"#)
        }
    }
}
