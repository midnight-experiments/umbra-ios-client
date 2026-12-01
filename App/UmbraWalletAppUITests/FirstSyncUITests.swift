// The first sync on the Wallet screen (plan 00067, task 7.0.8), through the stand-in server (`scripts/stand-in-server.mjs
// --control`, started by `scripts/ui-test.sh`): a first sync held at two of its requests shows "Syncing", a bar whose
// value is larger at the later hold and the phase under way, then the balances; a first sync whose Dust requests fail
// shows its reason and Try again, and no bar, and Try again syncs once the requests answer. The wallet is the BIP-39 test
// phrase of zero entropy (public). What each read is written to `CHECKS/first-sync.txt`, the screenshots to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    /// The bar's value as a whole percent, from its accessibility value ("38 percent: …").
    func percent(_ bar: XCUIElement) -> Int {
        let text = bar.value as? String ?? ""
        return Int(String(text.prefix { $0.isNumber })) ?? -1
    }

    /// Restore with the public phrase typed, and OK, without waiting for the sync.
    func openPublicPhrase(_ app: XCUIApplication) {
        app.buttons["restore-wallet"].tap()
        let field = app.textViews["mnemonic-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(Self.publicPhrase)
        app.buttons["open-wallet"].tap()
    }

    /// A first sync held at the commitments file (12 s), then at the Dust's first-coins file (12 s): "Syncing", the bar
    /// and the phase at each hold, the bar larger at the second, then the balances and no bar.
    func testFirstSyncProgress() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false)
        control("mark", body: "first sync, held at the commitments file and at the Dust's first coins")
        control("hold", body: #"{"prefix":"/mod-shielded/file/commitments","ms":12000,"times":1}"#)
        control("hold", body: #"{"prefix":"/mod-dust/file/first-coins","ms":12000,"times":1}"#)
        openPublicPhrase(app)

        let title = app.staticTexts["first-sync-title"]
        let bar = app.progressIndicators["first-sync-bar"]
        let step = app.staticTexts["first-sync-step"]
        XCTAssertTrue(title.waitForExistence(timeout: 60))
        XCTAssertEqual(title.label, "Syncing")
        wait(for: [expectation(for: NSPredicate(format: "label == 'Reading the commitments file'"), evaluatedWith: step)], timeout: 30)
        let atFiles = percent(bar)
        XCTAssertGreaterThan(atFiles, 0, "the manifest is done")
        XCTAssertLessThan(atFiles, 100)
        XCTAssertFalse(app.staticTexts["dust-balance"].exists, "no balance of nothing while it runs")
        XCTAssertFalse(app.staticTexts["no-coins"].exists)
        try shot("first-sync-files")
        record("first-sync.txt", "held at the commitments file: \(bar.value as? String ?? "") | \(step.label)")

        wait(for: [expectation(for: NSPredicate(format: "label == 'Reading the Dust files'"), evaluatedWith: step)], timeout: 60)
        let atDust = percent(bar)
        XCTAssertGreaterThan(atDust, atFiles, "the bar moved on")
        XCTAssertLessThan(atDust, 100)
        try shot("first-sync-dust")
        record("first-sync.txt", "held at the Dust's first coins: \(bar.value as? String ?? "") | \(step.label)")

        waitForSynced(app)
        XCTAssertTrue(publicPhraseToken(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["dust-balance"].exists)
        XCTAssertFalse(title.exists)
        XCTAssertFalse(bar.exists)
        try shot("first-sync-done")
    }

    /// A first sync whose Dust requests are all closed without an answer: its reason and Try again, no bar; once they
    /// answer, Try again syncs and the balances show.
    func testFirstSyncFailsThenTryAgain() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false)
        control("mark", body: "first sync, the Dust routes failing")
        control("fail", body: #"{"prefix":"/mod-dust/"}"#)
        openPublicPhrase(app)

        let retry = app.buttons["first-sync-retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: Self.syncTimeout))
        XCTAssertEqual(app.staticTexts["first-sync-failed"].label, "The first sync failed")
        let reason = app.staticTexts["first-sync-problem"]
        XCTAssertTrue(reason.exists)
        XCTAssertFalse(reason.label.isEmpty)
        XCTAssertFalse(app.progressIndicators["first-sync-bar"].exists, "no bar stays")
        XCTAssertFalse(app.staticTexts["first-sync-title"].exists)
        XCTAssertFalse(app.staticTexts["dust-balance"].exists)
        try shot("first-sync-failed")
        record("first-sync.txt", "failed: \(reason.label)")

        control("mark", body: "the Dust routes answer again; Try again")
        control("clear")
        retry.tap()
        waitForSynced(app)
        XCTAssertTrue(publicPhraseToken(app).waitForExistence(timeout: 10))
        XCTAssertFalse(retry.exists)
        XCTAssertFalse(app.staticTexts["first-sync-problem"].exists)
    }
}
