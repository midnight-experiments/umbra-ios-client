// The prover in the app (plan 00068, phase 3): Details' Prover section downloads the proving material from a stand-in
// source (`scripts/stand-in-material.mjs` on 127.0.0.1, started by `scripts/ui-test.sh` with `MATERIAL`; its address
// reaches the tests as `MATERIAL_STAND_IN`), then proves the two synthetic test transactions with the ledger's prover
// and shows each one's time, threads and peak memory. The proved bytes stay in the app's Documents folder
// (`prover-tests/`), where `scripts/app-proofs.sh fetch` reads them for a verifier outside the app. A second test proves
// with one thread and sends the app to the background during the Zswap transfer's proofs; a third, only with
// `MATERIAL_PUBLIC=1`, downloads the material once from the default source, Midnight's data provider.
//
// No wallet is opened: the test transactions are made-up keys' and need none. What each test read on the screen is
// written to `CHECKS/prover.txt`, its screenshots to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    var materialStandIn: String {
        ProcessInfo.processInfo.environment["MATERIAL_STAND_IN"] ?? ""
    }

    /// Puts `source` in Config's proving material field and saves (no wallet open: Save only saves).
    func setMaterialSource(_ app: XCUIApplication, _ source: String) {
        tab(app, "Config")
        let field = app.textFields["address-material"]
        bring(app, field)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.clearText()
        field.typeText(source + "\n")
        XCTAssertEqual(field.value as? String, source)
        save(app, expect: "Saved.")
    }

    /// Opens Details' Prover section (folded at the start).
    func openProver(_ app: XCUIApplication) {
        tab(app, "Details")
        let header = app.buttons["prover-header"]
        bring(app, header)
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        if header.value as? String != "open" { header.tap() }
        XCTAssertEqual(header.value as? String, "open")
    }

    /// The material's line: "N of 12 files …".
    func materialLine(_ app: XCUIApplication) -> XCUIElement {
        app.staticTexts["prover-material"]
    }

    /// Download, then waits until the 12 files are held.
    func downloadMaterial(_ app: XCUIApplication, timeout: TimeInterval) {
        let line = materialLine(app)
        bring(app, line)
        XCTAssertTrue(line.label.hasPrefix("0 of 12"), line.label)
        let download = app.buttons["prover-download"]
        centre(app, download)
        download.tap()
        XCTAssertTrue(poll(timeout) { line.label.hasPrefix("12 of 12 files") }, "the material: \(line.label)")
        let note = app.staticTexts["prover-download-note"]
        bring(app, note)
        XCTAssertTrue(note.label.hasPrefix("Downloaded 12 files (29.95 MB) in "), note.label)
        record("prover.txt", "material: \(line.label); \(note.label)")
    }

    /// Proves the test transactions and waits for both to end; gives the two requests' lines (Zswap, Dust).
    /// `afterTap` runs as soon as the button is tapped, while the first proof starts.
    func proveTests(_ app: XCUIApplication, afterTap: (() -> Void)? = nil) -> [String] {
        let prove = app.buttons["prover-prove-tests"]
        // In the middle of the screen: at the list's foot it can be under the tab bar, where a tap does not reach it.
        centre(app, prove)
        XCTAssertTrue(prove.isEnabled)
        prove.tap()
        afterTap?()
        let zswap = el(app, "prover-request-0"), dust = el(app, "prover-request-1")
        centre(app, zswap)
        XCTAssertTrue(zswap.waitForExistence(timeout: 10))
        XCTAssertTrue(poll(300) { zswap.label.contains(": done;") && dust.label.contains(": done;") }, "\(zswap.label) | \(dust.label)")
        return [zswap.label, dust.label]
    }

    /// Material from the stand-in, then the two test transactions proved with the default threads: each done, with its
    /// time, threads, peak memory and hash on the screen.
    func testProveTheTestTransactions() throws {
        try XCTSkipIf(materialStandIn.isEmpty, "MATERIAL_STAND_IN is not set: run scripts/ui-test.sh with MATERIAL")
        let app = launch(fixture: false)
        setMaterialSource(app, "\(materialStandIn)/good/")
        openProver(app)
        // Nothing is proved without the material.
        XCTAssertFalse(app.buttons["prover-prove-tests"].isEnabled)
        downloadMaterial(app, timeout: 120)
        let lines = proveTests(app)
        for (line, kind) in zip(lines, ["the test Zswap transfer (3 proofs)", "the test Dust spend (1 proof)"]) {
            XCTAssertTrue(line.hasPrefix("\(kind): done; "), line)
            XCTAssertNotNil(line.range(of: #"; \d+ threads?; \d+\.\d\d s; peak \d+ MiB; room (none|\d+ MiB); hash [0-9a-f]{64}$"#, options: .regularExpression), line)
            record("prover.txt", "proved: \(line)")
        }
        try shot("prover-tests-done")
        // Once both ended, the button proves again.
        XCTAssertTrue(app.buttons["prover-prove-tests"].isEnabled)
    }

    /// One thread, and the app sent to the background as the proofs start, for 20 s (the two take about 13 s with one
    /// thread on this Mac): iOS gives the proof time to end (`beginBackgroundTask`), so both are done when the app
    /// returns. The times Home was pressed and the app came back go to `CHECKS/prover.txt`; the app's `proofs.jsonl`
    /// has when each proof ended (`scripts/app-proofs.sh fetch`), which shows whether it ended in the background.
    func testAProofGoesOnInTheBackground() throws {
        try XCTSkipIf(materialStandIn.isEmpty, "MATERIAL_STAND_IN is not set: run scripts/ui-test.sh with MATERIAL")
        let app = launch(fixture: false)
        setMaterialSource(app, "\(materialStandIn)/good/")
        openProver(app)
        downloadMaterial(app, timeout: 120)
        let stepper = app.steppers["prover-threads"]
        centre(app, stepper)
        let decrement = app.buttons["prover-threads-Decrement"]
        for _ in 0..<16 where !stepper.label.contains("Threads: 1") { decrement.tap() }
        XCTAssertTrue(stepper.label.contains("Threads: 1"), stepper.label)
        let iso = ISO8601DateFormatter()
        var home = "", back = ""
        let lines = proveTests(app) {
            XCUIDevice.shared.press(.home)
            home = iso.string(from: Date())
            Thread.sleep(forTimeInterval: 20)
            app.activate()
            back = iso.string(from: Date())
        }
        XCTAssertTrue(lines[0].contains("; 1 thread; "), lines[0])
        record("prover.txt", "in the background from \(home) to \(back), one thread: \(lines[0]) | \(lines[1])")
        try shot("prover-background-done")
    }

    /// Only with `MATERIAL_PUBLIC=1`: the material downloaded once from the default source (Midnight's data provider,
    /// https://srs.midnight.network/), checked, then the test transactions proved with it.
    func testMaterialFromTheDataProvider() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["MATERIAL_PUBLIC"] != "1",
                      "MATERIAL_PUBLIC=1 downloads 29.9 MB from the data provider: once, on purpose")
        let app = launch(fixture: false)
        openProver(app)
        let from = app.staticTexts["From https://srs.midnight.network/, set in Config."]
        bring(app, from)
        XCTAssertTrue(from.exists, "the default source")
        downloadMaterial(app, timeout: 600)
        let origin = labelled(app, "https://srs.midnight.network")
        XCTAssertTrue(origin.exists, "downloaded from the data provider")
        let lines = proveTests(app)
        record("prover.txt", "from the data provider: \(lines[0]) | \(lines[1])")
        try shot("prover-data-provider-done")
    }
}
