// The scan of the commitments file on the GPU (task 7.0.5 of plan 00067), as UI tests on the simulator, which runs
// Metal on the Mac's GPU: a first sync scanned by Metal, its name and the kernels' preparation in Details, the
// measurement of both scans with the same matches, the CPU chosen in Config and kept for the next launch; and the
// fallbacks on the screen, each a CPU scan with its reason: no Metal device and a known scan with other matches (the
// Debug build's launch argument `-UmbraMetalTest`), and a scan that comes while the app is in the background (the
// stand-in holds the commitments file's read while Home is pressed). The wallet is the BIP-39 test phrase of zero
// entropy (public), through the stand-in; no test wallet's words are typed. What the screens show is written to
// `CHECKS/scan.txt`.

import XCTest

extension UmbraWalletAppUITests {
    /// The line Details shows of the last scan ("Last scan: metal (…).").
    func lastScan(_ app: XCUIApplication) -> String {
        tab(app, "Details")
        let line = app.staticTexts["last-scan"]
        bring(app, line)
        XCTAssertTrue(line.waitForExistence(timeout: 10), "the last scan's line")
        return line.label
    }

    /// How the Metal scan was prepared, or why it is not used, as Details shows it.
    func scanSetup(_ app: XCUIApplication) -> String {
        let line = app.staticTexts["scan-setup"]
        bring(app, line)
        XCTAssertTrue(line.waitForExistence(timeout: 10), "the scan's setup")
        return line.label
    }

    /// Chooses the scan in Config's picker.
    func chooseScanner(_ app: XCUIApplication, _ label: String) {
        tab(app, "Config")
        let picker = app.buttons["scanner-picker"]
        bring(app, picker)
        // In the middle of the screen: at the foot of the list it can be under the Receive and Send bar.
        centre(app, picker)
        picker.tap()
        let item = app.buttons[label]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu's \(label)")
        item.tap()
    }

    /// Metal scans the first sync; Details names it, says how its kernels were prepared, and measures both scans with
    /// the same matches; the CPU chosen in Config scans the next sync and is kept for the next launch.
    func testMetalScanAndTheChoiceInConfig() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false)
        restore(app, Self.publicPhrase)
        let metal = lastScan(app)
        XCTAssertTrue(metal.hasPrefix("Last scan: metal ("), metal)
        let setup = scanSetup(app)
        XCTAssertTrue(setup.hasPrefix("Metal on ") && setup.contains("the known scan passed"), setup)
        let header = lastSyncHeader(app)
        bring(app, header)
        record("scan.txt", "metal first sync\t\(header.label)\t\(metal)\t\(setup)")
        try shot("scan-details-metal")

        // The measurement: the GPU alone at three sizes, the CPU's threads at the first; the same matches at 75,000.
        let measure = app.buttons["measure-scan"]
        bring(app, measure)
        measure.tap()
        // The rows come together, at the measurement's end, under the button.
        let rows = (0..<4).map { el(app, "scan-measure-\($0)") }
        XCTAssertTrue(rows[0].waitForExistence(timeout: Self.syncTimeout), "the measurements")
        bring(app, rows[3])
        XCTAssertTrue(rows[3].exists, "four measurements")
        let labels = rows.map(\.label)
        record("scan.txt", "measured\t\(labels.joined(separator: " | "))")
        XCTAssertTrue(labels[0].hasPrefix("metal (") && labels[0].contains("75,000 entries"), labels[0])
        XCTAssertTrue(labels[1].hasPrefix("cpu (") && labels[1].contains("75,000 entries"), labels[1])
        func matches(_ label: String) -> String { String(label.split(separator: "·").last ?? "") }
        XCTAssertEqual(matches(labels[0]), matches(labels[1]), "the same matches at 75,000 entries")
        try shot("scan-details-measured")

        // The CPU chosen in Config: the next sync is the CPU's.
        chooseScanner(app, "CPU")
        XCTAssertEqual(app.staticTexts["scanner-text"].label, "The CPU's cores only.")
        try shot("scan-config-cpu")
        save(app, expect: "Saved and synced.")
        let cpu = lastScan(app)
        XCTAssertTrue(cpu.hasPrefix("Last scan: cpu (") && !cpu.contains("Metal not used"), cpu)
        // The header is at the list's top, out of the tree while the scan's section is in view.
        let cpuHeader = lastSyncHeader(app)
        bring(app, cpuHeader)
        record("scan.txt", "cpu chosen\t\(cpuHeader.label)\t\(cpu)")

        // Kept for the next launch: the wallet opens from the Keychain and scans on the CPU.
        app.terminate()
        let again = XCUIApplication()
        again.launch()
        waitForSynced(again)
        XCTAssertTrue(lastScan(again).hasPrefix("Last scan: cpu ("))
        tab(again, "Config")
        let text = again.staticTexts["scanner-text"]
        bring(again, text)
        XCTAssertEqual(text.label, "The CPU's cores only.")
        // Back to Metal.
        chooseScanner(again, "Metal")
        save(again, expect: "Saved and synced.")
        XCTAssertTrue(lastScan(again).hasPrefix("Last scan: metal ("))
    }

    /// No Metal device, then a known scan with other matches: each first sync is the CPU's, with the reason on the
    /// screen; the wallet's coin is found either way.
    func testMetalFallbacksOnTheScreen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraMetalTest", "no-device"]
        app.launch()
        try configureStandIn(app, persist: false, follow: false)
        restore(app, Self.publicPhrase)
        let noDevice = lastScan(app)
        XCTAssertTrue(noDevice.hasPrefix("Last scan: cpu (") && noDevice.hasSuffix("Metal not used: no Metal device."), noDevice)
        XCTAssertEqual(scanSetup(app), "Metal not used: no Metal device.")
        record("scan.txt", "no device\t\(noDevice)")
        try shot("scan-fallback-no-device")
        tab(app, "Wallet")
        XCTAssertTrue(publicPhraseToken(app).waitForExistence(timeout: 10))

        // The wallet opens from the Keychain at the next launch, nothing kept: its sync scans everything again.
        app.terminate()
        let again = XCUIApplication()
        again.launchArguments = ["-UmbraMetalTest", "check-fails"]
        again.launch()
        waitForSynced(again)
        let checkFails = lastScan(again)
        XCTAssertTrue(checkFails.hasPrefix("Last scan: cpu (") && checkFails.contains("Metal not used: the known scan gave other matches"), checkFails)
        XCTAssertTrue(scanSetup(again).hasPrefix("Metal not used: the known scan gave other matches"))
        record("scan.txt", "check fails\t\(checkFails)")
        try shot("scan-fallback-check-fails")
        tab(again, "Wallet")
        XCTAssertTrue(publicPhraseToken(again).waitForExistence(timeout: 10))
    }

    /// The first sync's read of the commitments file is held 20 s by the stand-in and Home is pressed meanwhile: the scan
    /// comes while the app is in the background and is the CPU's, with the reason; back in the foreground, the next
    /// sync's scan is Metal's.
    func testAScanInTheBackgroundIsTheCPUs() throws {
        let app = launch(fixture: false)
        try configureStandIn(app, persist: false, follow: false)
        control("mark", body: "hold the commitments file, home")
        control("hold", body: #"{"prefix":"/mod-shielded/file/commitments","ms":20000,"times":1}"#)
        app.buttons["restore-wallet"].tap()
        let field = app.textViews["mnemonic-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(Self.publicPhrase)
        app.buttons["open-wallet"].tap()
        let held = { self.control("held", method: "GET").contains(#""waiting":1"#) }
        XCTAssertTrue(poll(60, held), "the commitments file's read held")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 25)
        control("mark", body: "back")
        app.activate()
        waitForSynced(app)
        let background = lastScan(app)
        XCTAssertTrue(background.hasPrefix("Last scan: cpu (") && background.hasSuffix("Metal not used: the app was not in the foreground."), background)
        record("scan.txt", "background\t\(background)")
        try shot("scan-fallback-background")
        tab(app, "Wallet")
        XCTAssertTrue(publicPhraseToken(app).waitForExistence(timeout: 10))
        // In the foreground again: Sync now scans on the GPU.
        app.buttons["sync-status"].tap()
        app.buttons["sync-now"].tap()
        waitForSynced(app)
        let back = lastScan(app)
        XCTAssertTrue(back.hasPrefix("Last scan: metal ("), back)
        record("scan.txt", "foreground again\t\(back)")
    }
}
