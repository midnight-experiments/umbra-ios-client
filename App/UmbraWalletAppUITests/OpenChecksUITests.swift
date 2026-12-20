// The checks phases 5 and 6 of plan 00067 left open (task 7.0.1), as UI tests on the simulator: Save Changes and Sync
// with a wallet open, each padding policy, keeping synced data off, the start date, Restore Default Settings, the Copy
// buttons, Read where coins
// were spent, a wallet opened from a Zswap seed, the incremental update on a return after a minute (plan 00072: with
// nothing found, no manifest, mask or call), the background entered in the middle of a sync, and a sync that fails while
// following.
//
// They run through the stand-in server (`scripts/stand-in-server.mjs --control`, started by `scripts/ui-test.sh`), whose
// control routes mark its log, hold a request or close every request of a module while a test runs. No test wallet's
// words are typed or pasted here: the wallets are the BIP-39 test phrase of zero entropy, a made-up Zswap seed, a wallet
// created by the test and thrown away, and the fixture wallet. What a test reads on the screens for a comparison with
// `umbra-sync` is written to the folder `CHECKS` names (`scripts/compare-app-requests.mjs` reads it with the stand-in's
// log).

import XCTest

extension UmbraWalletAppUITests {
    /// A Zswap seed made up for these tests (SHA-256 of a sentence): a shielded-only wallet with no coin on Preprod
    /// (read by `umbra-sync` on 2026-12-01). Not a secret.
    static let madeUpSeed = "ddfb8383a3248813cddf26df4158a808fbfd95f94cd5dfdfc6040a3f3c538fb4"
    /// Its shielded address on Preprod, as `umbra-sync` derives it.
    static let madeUpSeedAddress =
        "mn_shield-addr_preprod1gn00fvedf5lzhcds2pj7watkdtlk9xuc8kl9fjzujvartvw40w6rpp08u6m89xxnt0ssgrhrmxvaw6hzqnzaky2tl674k3cjwf4xl4gmklv83"
    /// The padding policies and the line Config shows under each.
    static let paddings: [(name: String, text: String)] = [
        ("full", "Always 32 requests. The server learns nothing from sizes"),
        ("pad8", "8 when 8 or fewer rows are read, 32 otherwise"),
        ("pad4", "4, 16 or 32"),
        ("pow2", "The next power of two, at least 1. The server cannot tell 0 rows from 1"),
        ("none", "No padding, and no call with nothing to read. The server learns the exact counts"),
    ]

    // MARK: - helpers

    /// A call to the stand-in's control routes; returns the answer's text.
    @discardableResult
    func control(_ route: String, method: String = "POST", body: String = "") -> String {
        guard !standIn.isEmpty, let url = URL(string: "\(standIn)/__stand-in/\(route)") else { return "" }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = method
        if !body.isEmpty { request.httpBody = Data(body.utf8) }
        let done = expectation(description: "the stand-in's \(route)")
        let answer = Answer()
        URLSession.shared.dataTask(with: request) { data, _, error in
            answer.text = data.map { String(decoding: $0, as: UTF8.self) } ?? "no answer: \(String(describing: error))"
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 15)
        return answer.text
    }

    /// How many requests the stand-in received so far whose path starts with `prefix`.
    func received(_ prefix: String) -> Int {
        let text = control("count?prefix=\(prefix)", method: "GET")
        let digits = text.split(whereSeparator: { !$0.isNumber })
        return digits.first.flatMap { Int($0) } ?? -1
    }

    /// How many requests the stand-in received so far whose path matches the regular expression `match`.
    func received(match: String) -> Int {
        let text = control("count?match=\(match.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? match)", method: "GET")
        let digits = text.split(whereSeparator: { !$0.isNumber })
        return digits.first.flatMap { Int($0) } ?? -1
    }

    /// How many text frames the stand-in received so far on the topics' sockets whose text is exactly `text`.
    func frames(_ text: String) -> Int {
        let answer = control("count?frame=\(text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text)", method: "GET")
        let digits = answer.split(whereSeparator: { !$0.isNumber })
        return digits.first.flatMap { Int($0) } ?? -1
    }

    /// A file's route, as of a height or the latest (the server's height): what an update with nothing found sends.
    static let fileRoutes = "^/(shielded|dust)/([0-9]+/)?file/"
    /// A manifest's route, of a height or the latest.
    static let manifestRoutes = "^/(shielded|dust)/([0-9]+/)?manifest"

    /// Appends a line to `CHECKS/<file>`, when `CHECKS` is set.
    func record(_ file: String, _ line: String) {
        guard let folder = ProcessInfo.processInfo.environment["CHECKS"] else { return }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(file)
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    /// Scrolls until `element` is on the screen and can be tapped: up first, then down.
    func bring(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() }
        for _ in 0..<14 where !(element.exists && element.isHittable) { app.swipeDown() }
    }

    /// Checks `condition` every second until it holds or `timeout` seconds pass; returns whether it held.
    @discardableResult
    func poll(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 1)
        }
        return condition()
    }

    /// The first element of any kind whose label is `label`.
    func labelled(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Sets a switch of Config: a tap at the switch itself, at the row's right edge (a tap at the row's middle lands on
    /// its label). The switch is brought to the middle of the screen first: at the top or the foot it can be under a
    /// bar and still count as hittable, and the tap would land on the bar.
    func setSwitch(_ app: XCUIApplication, _ id: String, _ on: Bool) {
        let s = app.switches[id]
        // Found wherever Config was left scrolled (`centre` only scrolls down to find it), then centred.
        bring(app, s)
        centre(app, s)
        XCTAssertTrue(s.waitForExistence(timeout: 5), id)
        if (s.value as? String == "1") != on {
            s.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        wait(for: [expectation(for: NSPredicate(format: "value == %@", on ? "1" : "0"), evaluatedWith: s)], timeout: 5)
    }

    /// Chooses a padding policy in Config's picker, scrolled to the middle of the screen first (at the foot of the list
    /// a tap reaches the tab bar's glass instead).
    func choosePadding(_ app: XCUIApplication, _ name: String) {
        let picker = app.buttons["padding-picker"]
        bring(app, picker)
        centre(app, picker)
        picker.tap()
        let item = app.buttons[name]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu's \(name)")
        item.tap()
        let text = Self.paddings.first { $0.name == name }!.text
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 5), "Config shows \(text)")
    }

    /// Save Changes (and Sync, with a wallet open) on Config, and waits for its notice.
    func save(_ app: XCUIApplication, expect notice: String) {
        let button = app.buttons["save-config"]
        bring(app, button)
        if notice == "Saved and synced." {
            // With a wallet open, This wallet's rows follow the buttons, so the button can be brought to the middle of
            // the screen: the notice's row, under Restore Default Settings, is drawn only in view; and `bring` can leave
            // the button scrolled away (it swipes down once the button stops counting as hittable), where this finds it.
            centre(app, button)
        }
        let shown = app.staticTexts["config-notice"]
        button.tap()
        if notice == "Saved and synced." {
            // The notice of an earlier Save goes while this one runs: wait for it to go, then for the new one.
            _ = shown.waitForNonExistence(timeout: 20)
        }
        XCTAssertTrue(shown.waitForExistence(timeout: Self.syncTimeout), "the notice \(notice)")
        XCTAssertEqual(shown.label, notice)
    }

    /// Points Config at the stand-in, then sets keeping synced data, following and the start date, and saves; with no
    /// wallet open.
    func configureStandIn(_ app: XCUIApplication, persist: Bool, follow: Bool, startDate: Bool = false) throws {
        try useStandIn(app)
        tab(app, "Config")
        setSwitch(app, "persist-switch", persist)
        setSwitch(app, "follow-switch", follow)
        setSwitch(app, "start-date-switch", startDate)
        save(app, expect: "Saved.")
        tab(app, "Wallet")
    }

    /// Restore with `secret` typed (a public phrase or a made-up seed only), then waits for the first sync.
    func restore(_ app: XCUIApplication, _ secret: String) {
        app.buttons["restore-wallet"].tap()
        let field = wordsField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(secret)
        app.buttons["open-wallet"].tap()
        waitForSynced(app)
    }

    /// The header of the last full or the last incremental sync on Details, scrolled into view: its label is "Last full
    /// sync, 1.37 s" and the time, with "failed: …" after a failure, or the name alone before the first of its kind.
    func syncHeader(_ app: XCUIApplication, full: Bool) -> XCUIElement {
        let header = app.sectionHeader(full ? "last-full" : "last-incremental")
        app.reveal(header)
        return header
    }

    /// The text under the last full or the last incremental sync on Details, its section opened (the other one folded,
    /// whose text is the same but for its figures): its requests, bytes, PIR calls and padding.
    func syncFooter(_ app: XCUIApplication, full: Bool) -> String {
        app.closeSection(full ? "last-incremental" : "last-full")
        app.openSection(full ? "last-full" : "last-incremental")
        let footer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The files and masks are the same for every wallet'")).firstMatch
        bring(app, footer)
        XCTAssertTrue(footer.exists, "the sync's footer")
        return footer.label
    }

    /// The token row of the public phrase's one coin, spent.
    func publicPhraseToken(_ app: XCUIApplication) -> XCUIElement {
        el(app, "token-12a7a6df…")
    }

    /// The height the status at the top names, from its label "Height 3,654,830, …".
    func statusHeight(_ app: XCUIApplication) -> Int {
        let label = app.buttons["sync-status"].label
        let digits = label.dropFirst("Height ".count).prefix { $0.isNumber || $0 == "," }.filter(\.isNumber)
        return Int(String(digits)) ?? 0
    }

    // MARK: - Config: Save Changes and Sync, padding, keeping synced data, the start date, Restore Default Settings

    /// With a wallet open and keeping synced data off: each padding policy chosen in Config, Save Changes and Sync, and the
    /// sync's requests in Details (written to `CHECKS/padding.txt`; the stand-in's log, marked before each, has their
    /// bytes for the comparison with `umbra-sync --padding`). Each is a first sync, as nothing is kept; and a new launch
    /// opens the wallet from the Keychain and syncs from nothing again.
    func testSaveAndSyncEachPadding() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false)
        control("mark", body: "padding pow2 (the restore)")
        restore(app, Self.publicPhrase)
        for (name, _) in Self.paddings {
            control("mark", body: "padding \(name)")
            tab(app, "Config")
            choosePadding(app, name)
            save(app, expect: "Saved and synced.")
            tab(app, "Details")
            // Read before the footer is scrolled to: a list keeps only the rows in view. Every sync is a full one, as
            // nothing is kept and nothing follows.
            let title = syncHeader(app, full: true).label
            XCTAssertTrue(title.hasPrefix("Last full sync, "), title)
            XCTAssertEqual(syncHeader(app, full: false).label, "Last incremental sync", "no incremental sync")
            let footer = syncFooter(app, full: true)
            XCTAssertTrue(footer.contains("(\(name))"), footer)
            record("padding.txt", "\(name)\t\(title)\t\(footer)")
        }
        // Nothing kept: the next launch opens the wallet from the Keychain, with no words, and reads everything again.
        control("mark", body: "launch again, nothing kept")
        app.terminate()
        let again = XCUIApplication()
        again.launch()
        waitForSynced(again)
        tab(again, "Details")
        let title = syncHeader(again, full: true).label
        XCTAssertTrue(title.hasPrefix("Last full sync, "), title)
        record("padding.txt", "launch again\t\(title)\t\(syncFooter(again, full: true))")
    }

    /// A start date: the first sync reads the date map of each module and starts its files there; with the date off
    /// again, Save Changes and Sync reads every file from its start.
    func testStartDate() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false, startDate: true)
        control("mark", body: "start date on")
        restore(app, Self.publicPhrase)
        tab(app, "Details")
        app.openSection("last-full")
        for phase in ["shielded · date map", "dust · date map"] {
            let row = app.staticTexts[phase]
            bring(app, row)
            XCTAssertTrue(row.exists, "the phase \(phase)")
            row.tap()
            let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' days; start at '")).firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 5))
            record("start-date.txt", "\(phase)\t\(note.label)")
            row.tap()
        }
        record("start-date.txt", "with the date\t\(syncFooter(app, full: true))")
        // The date off: every file from its start.
        control("mark", body: "start date off")
        tab(app, "Config")
        setSwitch(app, "start-date-switch", false)
        save(app, expect: "Saved and synced.")
        tab(app, "Details")
        app.revealSection("last-full")
        XCTAssertFalse(app.staticTexts["shielded · date map"].exists)
        record("start-date.txt", "without the date\t\(syncFooter(app, full: true))")
    }

    /// Restore Default Settings: what was saved goes back to the defaults, and they are kept for the next launch.
    func testDefaults() throws {
        let app = launch(fixture: false)
        tab(app, "Config")
        let server = app.textFields["address-server"]
        XCTAssertTrue(server.waitForExistence(timeout: 10))
        server.clearText()
        server.tap()
        server.typeText("http://127.0.0.1:1\n")
        // The delay before a private read: 2 blocks.
        let stepper = app.steppers.firstMatch
        bring(app, stepper)
        stepper.buttons.element(boundBy: 1).tap()
        stepper.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(labelled(app, "Read what is found after 2 blocks").waitForExistence(timeout: 5))
        choosePadding(app, "full")
        setSwitch(app, "persist-switch", false)
        setSwitch(app, "follow-switch", false)
        setSwitch(app, "start-date-switch", true)
        save(app, expect: "Saved.")

        // Kept: a new launch shows what was saved.
        app.terminate()
        let again = XCUIApplication()
        again.launch()
        tab(again, "Config")
        XCTAssertTrue(again.textFields["address-server"].waitForExistence(timeout: 10))
        XCTAssertEqual(again.textFields["address-server"].value as? String, "http://127.0.0.1:1")
        bring(again, again.switches["persist-switch"])
        XCTAssertEqual(again.switches["persist-switch"].value as? String, "0")
        XCTAssertTrue(again.staticTexts[Self.paddings[0].text].exists)

        // Restore Default Settings.
        let defaults = again.buttons["defaults"]
        bring(again, defaults)
        XCTAssertEqual(defaults.label, "Restore Default Settings")
        defaults.tap()
        let notice = again.staticTexts["config-notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertEqual(notice.label, "Default settings restored; an open wallet takes them at Save Changes and Sync.")
        func checkDefaults(_ a: XCUIApplication) {
            bring(a, a.textFields["address-server"])
            XCTAssertEqual(a.textFields["address-server"].value as? String, Self.publicServer)
            XCTAssertEqual(a.textFields["address-node"].value as? String, Self.publicNode)
            // Each switch brought into view before it is read: with the proving material's field above them, the start
            // date's switch can be above the screen once the others are in view.
            bring(a, a.switches["start-date-switch"])
            XCTAssertEqual(a.switches["start-date-switch"].value as? String, "0")
            bring(a, a.switches["persist-switch"])
            XCTAssertEqual(a.switches["persist-switch"].value as? String, "1")
            XCTAssertEqual(a.switches["follow-switch"].value as? String, "1")
            XCTAssertTrue(labelled(a, "Read what is found at once (0)").exists)
            XCTAssertTrue(a.staticTexts[Self.paddings[3].text].exists, "pow2")
        }
        checkDefaults(again)
        // And kept.
        again.terminate()
        let third = XCUIApplication()
        third.launch()
        tab(third, "Config")
        XCTAssertTrue(third.textFields["address-server"].waitForExistence(timeout: 10))
        checkDefaults(third)
    }

    // MARK: - the Wallet screen

    /// Read where coins were spent: the public phrase's coin is spent at a height the sync does not read; the button
    /// reads it (the height `umbra-sync --history` reads) and goes.
    func testReadWhereCoinsWereSpent() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: true, follow: false)
        restore(app, Self.publicPhrase)
        let token = publicPhraseToken(app)
        XCTAssertTrue(token.waitForExistence(timeout: 10))
        token.tap()
        let coin = el(app, "coin-69310")
        XCTAssertTrue(coin.waitForExistence(timeout: 5))
        coin.tap()
        XCTAssertTrue(app.staticTexts["height not read yet"].waitForExistence(timeout: 5))
        let read = app.buttons["Read where coins were spent"]
        bring(app, read)
        XCTAssertTrue(read.exists)
        control("mark", body: "read where coins were spent")
        read.tap()
        let height = app.staticTexts["height 3,424,230"]
        bring(app, height)
        XCTAssertTrue(height.waitForExistence(timeout: 60), "the spend's height")
        XCTAssertFalse(app.buttons["Read where coins were spent"].exists)
        // In Details, among the earlier syncs, by its own name: neither a full sync nor an incremental one.
        tab(app, "Details")
        XCTAssertEqual(syncHeader(app, full: false).label, "Last incremental sync")
        let earlier = earlierSyncs(app)
        XCTAssertTrue(earlier.hasPrefix("read of where coins were spent, "), earlier)
        record("read-spends.txt", earlier)
    }

    /// A wallet opened from a Zswap seed: it syncs its shielded half, says it has no Dust key, has the shielded address
    /// alone (the one `umbra-sync` derives), and follows new heights with no sync of its own (only the first, the open's).
    func testZswapSeedWallet() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        restore(app, Self.madeUpSeed)
        XCTAssertEqual(app.staticTexts["no-coins"].label, "No shielded coin found.")
        let noDust = app.staticTexts["no-dust"]
        XCTAssertTrue(noDust.exists)
        XCTAssertTrue(noDust.label.hasPrefix("This wallet has no Dust key"), noDust.label)
        try shot("seed-wallet")
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["address-shielded"].label, Self.madeUpSeedAddress)
        XCTAssertFalse(app.staticTexts["address-unshielded"].exists)
        XCTAssertFalse(app.staticTexts["address-dust"].exists)
        app.buttons["Done"].tap()
        // Following: the shielded topic only; a few heights, and no sync but the open's.
        tab(app, "Details")
        let state = app.sectionHeader("socket")
        app.revealSection("socket")
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Connected'"), evaluatedWith: state)], timeout: 60)
        let start = statusHeight(app)
        XCTAssertTrue(poll(90) { statusHeight(app) >= start + 2 }, "two heights followed")
        let full = syncHeader(app, full: true).label, header = syncHeader(app, full: false).label
        XCTAssertFalse(full.contains("failed: "), full)
        XCTAssertEqual(header, "Last incremental sync", "no sync of the follower's own")
        record("seed.txt", "\(full)\t\(header)\t\(syncFooter(app, full: true))")
    }

    /// Receive's three Copy buttons: what each puts on the pasteboard is the address shown (pasted back on the Restore
    /// screen, whose Paste button the app answers without a prompt).
    func testCopyButtons() throws {
        for which in ["shielded", "unshielded", "dust"] {
            let app = launch(fixture: true)
            XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
            app.openReceive()
            let address = app.staticTexts["address-\(which)"]
            bring(app, address)
            XCTAssertTrue(address.waitForExistence(timeout: 5))
            let shown = address.label
            let copy = app.buttons["copy-\(which)"]
            bring(app, copy)
            copy.tap()
            XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 5))
            app.buttons["Done"].tap()
            logout(app)
            XCTAssertTrue(app.buttons["restore-wallet"].waitForExistence(timeout: 10))
            app.buttons["restore-wallet"].tap()
            let paste = app.buttons["paste-words"].exists ? app.buttons["paste-words"] : app.buttons["Paste"]
            XCTAssertTrue(paste.waitForExistence(timeout: 5))
            paste.tap()
            app.buttons["words-eye"].tap()
            let field = wordsField(app)
            wait(for: [expectation(for: NSPredicate(format: "value == %@", shown), evaluatedWith: field)], timeout: 5)
            record("copy.txt", "\(which)\tpasted back equal to the address shown")
            app.buttons["back"].tap()
            app.terminate()
        }
    }

    /// A new wallet's Copy: the 24 words pasted back on the Restore screen open the same wallet (its shielded address
    /// equal). The wallet is made by the test and thrown away.
    func testNewWordsCopy() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        app.buttons["create-wallet"].tap()
        let words = app.staticTexts["new-words"]
        XCTAssertTrue(words.waitForExistence(timeout: 30))
        let shown = words.label
        app.buttons["copy-words"].tap()
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 5))
        waitForSynced(app)
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5))
        let address = app.staticTexts["address-shielded"].label
        app.buttons["Done"].tap()
        app.buttons["hide-words"].tap()
        logout(app)
        XCTAssertTrue(app.buttons["restore-wallet"].waitForExistence(timeout: 10))
        app.buttons["restore-wallet"].tap()
        let paste = app.buttons["paste-words"].exists ? app.buttons["paste-words"] : app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        app.buttons["words-eye"].tap()
        let field = wordsField(app)
        wait(for: [expectation(for: NSPredicate(format: "value == %@", shown), evaluatedWith: field)], timeout: 5)
        app.buttons["open-wallet"].tap()
        waitForSynced(app)
        app.openReceive()
        XCTAssertTrue(app.staticTexts["address-shielded"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["address-shielded"].label, address)
        app.buttons["Done"].tap()
        record("copy.txt", "new words\tpasted back, the same wallet opened")
    }

    // MARK: - the background and the return

    /// Not following: back within a minute, nothing read; back after more than a minute, an incremental update: the
    /// server's height, every file's missing bytes as of it and the scan, and as the public phrase's scan finds nothing, no
    /// manifest, mask or call (every request a file's, or a read of the unshielded changes since the height held: the
    /// unshielded part, read from the first sync, is kept current by no topic here), and no sync: Details' last update is
    /// of the return.
    func testUpdateOnReturnAfterAMinute() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: true, follow: false)
        restore(app, Self.publicPhrase)
        let files = { self.received(match: Self.fileRoutes) }
        let unshieldedChanges = { self.received(match: "^/unshielded/changes\\?") }
        let all = received("/"), filesBefore = files(), changesBefore = unshieldedChanges()
        control("mark", body: "home, back after 15 s")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 15)
        app.activate()
        Thread.sleep(forTimeInterval: 8)
        XCTAssertEqual(received("/"), all, "nothing read within a minute")
        control("mark", body: "home, back after 70 s")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 70)
        app.activate()
        XCTAssertTrue(poll(60) { files() > filesBefore }, "the files' tails on the return")
        Thread.sleep(forTimeInterval: 5)
        let changesRead = unshieldedChanges() - changesBefore
        XCTAssertGreaterThan(changesRead, 0, "the unshielded changes read with the update")
        XCTAssertEqual(received("/") - all, files() - filesBefore + changesRead,
                       "nothing found: every request on the return a file's or the unshielded changes', no manifest, mask, call or outputs")
        tab(app, "Details")
        let header = syncHeader(app, full: false)
        XCTAssertEqual(header.label, "Last incremental sync", "no sync on the return")
        let check = app.sectionHeader("last-update")
        app.revealSection("last-update")
        XCTAssertTrue(check.label.contains("update, "), check.label)
        record("return.txt", "after 70 s\t\(files() - filesBefore) file requests, \(changesRead) unshielded changes, \(received("/") - all) in all\t\(check.label)")
    }

    /// The background entered while Incremental Sync waits for an answer the stand-in holds (the Dust manifest, 20 s),
    /// with and without following: the app returns after the hold ended, and the wallet ends synced, unchanged, and
    /// following again when it followed.
    func testBackgroundDuringSync() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        restore(app, Self.publicPhrase)
        let token = publicPhraseToken(app)
        XCTAssertTrue(token.waitForExistence(timeout: 10))
        XCTAssertTrue(token.label.contains("0 coins, 1 spent"), token.label)
        let following = NSPredicate(format: "label ENDSWITH 'following new heights'")
        wait(for: [expectation(for: following, evaluatedWith: app.buttons["sync-status"])], timeout: 60)

        // Following: Incremental Sync, held in its Dust half (the follower starts no sync of its own).
        control("mark", body: "hold while following")
        control("hold", body: #"{"match":"^/dust/[0-9]+/manifest","ms":20000,"times":1}"#)
        let held = { self.control("held", method: "GET").contains(#""waiting":1"#) }
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        XCTAssertTrue(poll(60, held), "a request held")
        control("mark", body: "home during the held sync")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 25)
        control("mark", body: "back")
        app.activate()
        wait(for: [expectation(for: following, evaluatedWith: app.buttons["sync-status"])], timeout: 120)
        XCTAssertTrue(publicPhraseToken(app).label.contains("0 coins, 1 spent"))
        tab(app, "Details")
        let state = app.sectionHeader("socket")
        app.revealSection("socket")
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'Connected'"), evaluatedWith: state)], timeout: 60)
        record("background.txt", "following\t\(syncHeader(app, full: false).label)\t\(earlierSyncs(app))")

        // Not following: Incremental Sync, held the same way.
        tab(app, "Config")
        setSwitch(app, "follow-switch", false)
        save(app, expect: "Saved and synced.")
        tab(app, "Wallet")
        control("mark", body: "hold, not following")
        control("hold", body: #"{"match":"^/dust/[0-9]+/manifest","ms":20000,"times":1}"#)
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        XCTAssertTrue(poll(60, held), "a request held")
        control("mark", body: "home during the held sync, not following")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 25)
        control("mark", body: "back, not following")
        app.activate()
        waitForSynced(app)
        XCTAssertTrue(publicPhraseToken(app).label.contains("0 coins, 1 spent"))
        tab(app, "Details")
        record("background.txt", "not following\t\(syncHeader(app, full: false).label)\t\(earlierSyncs(app))")
    }

    /// The earlier syncs' rows on Details (the last 4), joined: their kinds and times; and the button to all of them.
    func earlierSyncs(_ app: XCUIApplication) -> String {
        app.openSection("earlier")
        let all = app.buttons["earlier-all"]
        if all.exists { bring(app, all) }
        let rows = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' UTC' AND (label CONTAINS ' sync, ' OR label BEGINSWITH 'read of where')"))
        return (rows.allElementsBoundByIndex.map(\.label) + (all.exists ? [all.label] : [])).joined(separator: " | ")
    }

    /// While following, the Dust routes close every connection: Incremental Sync fails, the wallet keeps what it showed
    /// and keeps following (the follower starts no sync of its own); once they answer again, the next Incremental Sync
    /// passes and the files go on with the heights.
    func testSyncFailsWhileFollowing() throws {
        let app = launch(fixture: false)
        try useStandIn(app)
        restore(app, Self.publicPhrase)
        let status = app.buttons["sync-status"]
        let following = NSPredicate(format: "label ENDSWITH 'following new heights'")
        wait(for: [expectation(for: following, evaluatedWith: status)], timeout: 60)
        tab(app, "Details")
        control("mark", body: "Dust routes failing")
        control("fail", body: #"{"prefix":"/dust/"}"#)
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        // The failure shows in the header of the last incremental sync.
        let header = syncHeader(app, full: false)
        wait(for: [expectation(for: NSPredicate(format: "label CONTAINS 'failed: '"), evaluatedWith: header)], timeout: 90)
        let reason = header.label
        let heightAtFailure = statusHeight(app)
        // The wallet keeps what it showed, and keeps following.
        let state = app.sectionHeader("socket")
        app.revealSection("socket")
        XCTAssertTrue(state.label.contains("Connected"), state.label)
        tab(app, "Wallet")
        XCTAssertTrue(publicPhraseToken(app).label.contains("0 coins, 1 spent"))
        tab(app, "Details")
        control("mark", body: "Dust routes answer again")
        control("clear")
        openStatus(app)
        app.buttons["sync-incremental"].tap()
        app.revealSection("last-incremental")
        wait(for: [expectation(for: NSPredicate(format: "NOT (label CONTAINS 'failed: ')"), evaluatedWith: header)], timeout: 90)
        XCTAssertTrue(poll(60) { statusHeight(app) > heightAtFailure }, "the files moved on")
        record("fail-following.txt", "\(reason)\t\(header.label)\t\(earlierSyncs(app))")
    }
}

/// The answer of a control call, written by URLSession's queue and read after the wait.
private final class Answer: @unchecked Sendable {
    var text = ""
}
