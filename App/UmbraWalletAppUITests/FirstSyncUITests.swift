// The first sync on the Wallet screen (plan 00067, task 7.0.8), through the stand-in server (`scripts/stand-in-server.mjs
// --control`, started by `scripts/ui-test.sh`): a first sync held at two of its requests (the commitments file, then the
// ledger parameters, its last) shows "Syncing", a bar whose value is larger at the later hold and the phases under way
// (the shielded and Dust halves run at the same time), then the balances; a first sync whose shielded and unshielded
// requests fail (with nothing shielded synced and no unshielded rows the Wallet screen has nothing to show; a Dust half
// that fails alone leaves the shielded result, plan 00072 task 6.6) shows its reason and Try again, and no bar, and Try
// again syncs once the requests answer; a first sync whose shielded requests fail while the unshielded read passes, with
// Follow on, shows the Wallet screen with the unshielded rows and the failure's reason, kept once the following has
// started, until a sync passes. The wallet is the BIP-39 test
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
        let field = wordsField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(Self.publicPhrase)
        app.buttons["open-wallet"].tap()
    }

    /// A first sync held at the commitments file (12 s), then at the ledger parameters (12 s): "Syncing", the bar and
    /// the phases at each hold, the bar larger at the second, then the balances and no bar.
    func testFirstSyncProgress() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false)
        control("mark", body: "first sync, held at the commitments file and at the ledger parameters")
        control("hold", body: #"{"match":"^/shielded/[0-9]+/file/commitments","ms":12000,"times":1}"#)
        control("hold", body: #"{"prefix":"/chain/parameters","ms":12000,"times":1}"#)
        openPublicPhrase(app)

        let title = app.staticTexts["first-sync-title"]
        let bar = app.progressIndicators["first-sync-bar"]
        let step = app.staticTexts["first-sync-step"]
        XCTAssertTrue(title.waitForExistence(timeout: 60))
        XCTAssertEqual(title.label, "Syncing")
        wait(for: [expectation(for: NSPredicate(format: "label BEGINSWITH 'Reading the commitments file'"), evaluatedWith: step)], timeout: 30)
        let atFiles = percent(bar)
        XCTAssertGreaterThanOrEqual(atFiles, 0)
        XCTAssertLessThan(atFiles, 100)
        XCTAssertFalse(app.staticTexts["dust-balance"].exists, "no balance of nothing while it runs")
        XCTAssertFalse(app.staticTexts["no-coins"].exists)
        try shot("first-sync-files")
        record("first-sync.txt", "held at the commitments file: \(bar.value as? String ?? "") | \(step.label)")

        wait(for: [expectation(for: NSPredicate(format: "label == %@", "Reading the ledger's parameters"), evaluatedWith: step)], timeout: 60)
        let atParameters = percent(bar)
        XCTAssertGreaterThan(atParameters, atFiles, "the bar moved on")
        XCTAssertLessThan(atParameters, 100)
        try shot("first-sync-parameters")
        record("first-sync.txt", "held at the ledger parameters: \(bar.value as? String ?? "") | \(step.label)")

        waitForSynced(app)
        XCTAssertTrue(publicPhraseToken(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["dust-balance"].exists)
        XCTAssertFalse(title.exists)
        XCTAssertFalse(bar.exists)
        try shot("first-sync-done")
    }

    /// A first sync whose shielded requests are all closed without an answer: its reason and Try again, no bar; once they
    /// answer, Try again syncs and the balances show. The unshielded tokens, read from the first sync, count as something
    /// synced (their rows show beside the failure), so their requests fail too.
    func testFirstSyncFailsThenTryAgain() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false)
        control("mark", body: "first sync, the shielded and unshielded routes failing")
        control("fail", body: #"{"prefix":"/shielded/"}"#)
        control("fail", body: #"{"prefix":"/unshielded/"}"#)
        // The stand-in serves the whole suite: the failures end with this test, whatever happens.
        addTeardownBlock { [self] in control("clear") }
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

        control("mark", body: "the shielded routes answer again; Try again")
        control("clear")
        retry.tap()
        waitForSynced(app)
        XCTAssertTrue(publicPhraseToken(app).waitForExistence(timeout: 10))
        XCTAssertFalse(retry.exists)
        XCTAssertFalse(app.staticTexts["first-sync-problem"].exists)
    }

    /// Follow on, as by default: a first sync whose shielded requests are all closed while the unshielded read passes
    /// shows the Wallet screen, with the unshielded rows (or that there is none) and the failure's reason, still shown
    /// once the following has started; once the requests answer, a sync clears it and the balances show.
    func testFirstSyncShieldedFailsWithTheUnshieldedRead() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: true)
        control("mark", body: "first sync, the shielded routes failing, the unshielded read passing, Follow on")
        control("fail", body: #"{"prefix":"/shielded/"}"#)
        // The stand-in serves the whole suite: the failure ends with this test, whatever happens.
        addTeardownBlock { [self] in control("clear") }
        let subscribe = #"{"type":"subscribe","topics":["shielded.generations","dust.generations"]}"#
        let subscribed = frames(subscribe)
        openPublicPhrase(app)

        let read = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'no-outputs' OR identifier BEGINSWITH 'unshielded-token-'")).firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: Self.syncTimeout), "the unshielded rows, or that there is none")
        XCTAssertFalse(app.buttons["first-sync-retry"].exists, "the Wallet screen, not the first sync's failure")
        // The following, started after the sync, opens the socket; the reason is still shown once it has.
        XCTAssertTrue(poll(60) { frames(subscribe) > subscribed }, "the socket opened after the first sync")
        Thread.sleep(forTimeInterval: 3)
        let problem = app.staticTexts["problem"]
        bring(app, problem)
        XCTAssertTrue(problem.exists, "the first sync's failure, beside the unshielded rows")
        XCTAssertFalse(problem.label.isEmpty)
        XCTAssertTrue(el(app, "no-coins").exists, "no shielded coin found yet")
        try shot("first-sync-shielded-failed")
        record("first-sync.txt", "shielded failed, unshielded read: \(problem.label)")

        control("mark", body: "the shielded routes answer again; Incremental Sync")
        control("clear")
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        XCTAssertTrue(publicPhraseToken(app).waitForExistence(timeout: Self.syncTimeout), "the shielded token after the sync")
        XCTAssertTrue(poll(30) { !app.staticTexts["problem"].exists }, "the failure cleared by the sync that passed")
    }
}
