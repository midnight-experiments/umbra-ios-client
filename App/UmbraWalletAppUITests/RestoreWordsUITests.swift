// Restore's field for the words (plan 00067, task 7.0.14), as a UI test on the simulator: the words hidden at each
// opening of the screen (a secure text field, its value dots), the eye showing them and hiding them again with what was
// typed kept, Back emptying the field, a paste while hidden staying hidden and being the pasted text once shown, OK from
// the hidden state opening the wallet with no alert, sheet or password offer after it, and the eye and the buttons under
// the field in the same place in both states, at the default and the largest accessibility text size.
//
// The wallet is the fixture's (`-UmbraUITestFixture`: it sends no request), opened with the BIP-39 test phrase of zero
// entropy (public), the one phrase typed or pasted here; at the largest size no wallet is opened. What the test reads is
// written to `CHECKS/words.txt`, the screenshots to `SHOTS`.

import UIKit
import XCTest

extension UmbraWalletAppUITests {
    /// The eye at the field's trailing edge.
    func wordsEye(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["words-eye"]
    }

    /// Whether the words are hidden: the secure text field there and the text view not, or the other way round.
    func wordsHidden(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let hidden = app.secureTextFields["mnemonic-field"].exists
        XCTAssertNotEqual(hidden, app.textViews["mnemonic-field"].exists, "one field at a time", file: file, line: line)
        return hidden
    }

    /// Taps the eye and checks the state it leaves, and the eye's label for the next tap.
    func tapEye(_ app: XCUIApplication, expectHidden: Bool, file: StaticString = #filePath, line: UInt = #line) {
        wordsEye(app).tap()
        let field = expectHidden ? app.secureTextFields["mnemonic-field"] : app.textViews["mnemonic-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), expectHidden ? "hidden" : "shown", file: file, line: line)
        XCTAssertEqual(wordsHidden(app, file: file, line: line), expectHidden, file: file, line: line)
        XCTAssertEqual(wordsEye(app).label, expectHidden ? "Show the words" : "Hide the words", file: file, line: line)
    }

    /// The hidden field's value: dots, never the words.
    func checkDots(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> String {
        let value = app.secureTextFields["mnemonic-field"].value as? String ?? ""
        XCTAssertFalse(value.isEmpty, "the hidden field holds something", file: file, line: line)
        XCTAssertFalse(value.contains("abandon") || value.contains("art"), "no word in the hidden field's value", file: file, line: line)
        return value
    }

    /// The frames of what must not move when the eye is tapped: the eye, OK, Back and Paste.
    func restoreFrames(_ app: XCUIApplication) -> [String: CGRect] {
        let paste = app.buttons["paste-words"].exists ? app.buttons["paste-words"] : app.buttons["Paste"]
        return ["eye": wordsEye(app).frame, "ok": app.buttons["open-wallet"].frame, "back": app.buttons["back"].frame, "paste": paste.frame]
    }

    /// Anything on the screen that offers to save, fill or suggest a password: an alert or sheet of the app or of the
    /// system, or an element whose label names a password (the keyboard's AutoFill bar among them).
    func passwordOffers(_ app: XCUIApplication) -> [String] {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let named = NSPredicate(format: "label CONTAINS[c] 'password' OR label CONTAINS[c] 'autofill'")
        var found: [String] = []
        found += app.alerts.allElementsBoundByIndex.map { "app alert: \($0.label)" }
        found += app.sheets.allElementsBoundByIndex.map { "app sheet: \($0.label)" }
        found += springboard.alerts.allElementsBoundByIndex.map { "system alert: \($0.label)" }
        found += app.descendants(matching: .any).matching(named).allElementsBoundByIndex.map { "app: \($0.label)" }
        found += springboard.descendants(matching: .any).matching(named).allElementsBoundByIndex.map { "system: \($0.label)" }
        return found
    }

    func testRestoreWordsHidden() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture"]
        app.launch()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        logout(app)

        // Hidden at the opening of the screen; the phrase typed shows as dots.
        app.buttons["restore-wallet"].tap()
        let field = wordsField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(wordsHidden(app), "hidden at the opening")
        XCTAssertEqual(wordsEye(app).label, "Show the words")
        field.tap()
        field.typeText(Self.publicPhrase)
        let dots = checkDots(app)
        record("words.txt", "typed while hidden\t\(dots.count) characters of dots for \(Self.publicPhrase.count) typed; keyboard \(app.keyboards.count > 0 ? "up" : "down")")
        XCTAssertEqual(passwordOffers(app), [], "no password offer while the hidden field is being typed in")
        let hiddenFrames = restoreFrames(app)
        record("words.txt", "frames hidden\t\(hiddenFrames.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "; "))")
        try shot("restore-hidden")

        // The eye shows them, then hides them again: the same text, nothing moved.
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String, Self.publicPhrase)
        record("words.txt", "shown\tthe phrase typed; keyboard \(app.keyboards.count > 0 ? "up" : "down")")
        XCTAssertEqual(restoreFrames(app), hiddenFrames, "the eye and the buttons stay put when the words show")
        try shot("restore-shown")
        tapEye(app, expectHidden: true)
        XCTAssertEqual(checkDots(app), dots)
        XCTAssertEqual(restoreFrames(app), hiddenFrames, "and when they hide again")
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String, Self.publicPhrase, "the text kept through both taps")

        // Read, not asserted: what typing does in the hidden field once it holds words and takes the keyboard again (iOS
        // empties a secure text field at the first key typed after it starts editing again).
        tapEye(app, expectHidden: true)
        wordsField(app).tap()
        wordsField(app).typeText(" x")
        tapEye(app, expectHidden: false)
        let after = wordsField(app).value as? String ?? ""
        record("words.txt", "typed \" x\" in the hidden field again\t\(after == Self.publicPhrase + " x" ? "kept: the phrase and \" x\"" : "the field holds \(after.count) characters, the phrase \(after.hasPrefix(Self.publicPhrase) ? "kept" : "gone")")")

        // Back from the shown state empties the field; the screen opens again hidden, and empty.
        app.buttons["back"].tap()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 5))
        app.buttons["restore-wallet"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(wordsHidden(app), "hidden again at the next opening")
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String ?? "", "", "Back emptied the field")
        tapEye(app, expectHidden: true)

        // A paste while hidden stays hidden, and is the pasted text once shown; the pasteboard is emptied.
        UIPasteboard.general.string = Self.publicPhrase
        let paste = app.buttons["paste-words"].exists ? app.buttons["paste-words"] : app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertTrue(poll(5) { (app.secureTextFields["mnemonic-field"].value as? String ?? "").count > 0 }, "the paste reached the field")
        XCTAssertTrue(wordsHidden(app), "still hidden after the paste")
        _ = checkDots(app)
        XCTAssertFalse(UIPasteboard.general.hasStrings, "the app emptied the pasteboard")
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String, Self.publicPhrase, "the pasted text, once shown")
        record("words.txt", "pasted while hidden\tstill hidden, the pasted phrase once shown, the pasteboard empty")
        tapEye(app, expectHidden: true)

        // OK from the hidden state opens the wallet; nothing offers to save the words.
        app.buttons["open-wallet"].tap()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20), "the wallet opened from the hidden field")
        XCTAssertFalse(wordsField(app).exists)
        Thread.sleep(forTimeInterval: 4)
        let offers = passwordOffers(app)
        record("words.txt", "after OK\t\(offers.isEmpty ? "no alert, sheet or password offer" : offers.joined(separator: " | "))")
        XCTAssertEqual(offers, [], "no offer to save the words after OK")
        try shot("restore-after-ok")
        app.terminate()

        // A large and the largest accessibility text size, no wallet opened: the eye and the buttons in place in both
        // states, the field's height the same.
        for (name, size) in [("large", "UICTContentSizeCategoryAccessibilityL"), ("largest", Self.largestText)] {
            let large = XCUIApplication()
            large.launchArguments = ["-UmbraUITestReset", "-UIPreferredContentSizeCategoryName", size]
            large.launch()
            XCTAssertTrue(large.buttons["restore-wallet"].waitForExistence(timeout: 20))
            large.buttons["restore-wallet"].tap()
            let largeField = wordsField(large)
            XCTAssertTrue(largeField.waitForExistence(timeout: 5))
            XCTAssertTrue(wordsHidden(large))
            largeField.tap()
            largeField.typeText(Self.publicPhrase)
            _ = checkDots(large)
            let largeHidden = restoreFrames(large)
            XCTAssertTrue(wordsEye(large).isHittable, "the eye can be tapped at the \(name) size")
            let screen = large.frame
            record("words.txt", "\(name) size, hidden\tframes \(largeHidden.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "; ")); field \(largeField.frame); screen \(screen.width) wide; outside the screen: \(largeHidden.filter { !screen.contains($0.value) }.keys.sorted().joined(separator: ", "))")
            try shot("restore-hidden-\(name)")
            tapEye(large, expectHidden: false)
            XCTAssertEqual(wordsField(large).value as? String, Self.publicPhrase)
            XCTAssertEqual(restoreFrames(large), largeHidden, "the eye and the buttons stay put at the \(name) size")
            record("words.txt", "\(name) size, shown\tfield \(wordsField(large).frame)")
            try shot("restore-shown-\(name)")
            large.terminate()
        }
    }
}
