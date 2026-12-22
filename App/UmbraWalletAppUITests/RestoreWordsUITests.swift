// Restore's field for the words (plan 00067, tasks 7.0.14 and 7.0.21), as a UI test on the simulator: the words hidden
// at each opening of the screen (a secure text field, its value dots) in a box one line high, empty or holding the
// phrase; the eye showing them in a field that starts one line high, grows a line at a time with the words typed, stops
// at its cap (120 points at the default text size, scaled as the text is) and scrolls; the eye hiding them again
// with what was typed kept; Back emptying the field, the box one line again; a paste while hidden staying hidden and
// being the pasted text once shown; a paste while shown; OK from the hidden state opening the wallet with no alert,
// sheet or password offer after it. At every step the eye at the box's top trailing corner with the same frame and
// clear of the field, and OK, Back and Paste directly under the box, moving with it; at the default, a large and the
// largest accessibility text size.
//
// The wallet is the fixture's (`-UmbraUITestFixture`: it sends no request), opened with the BIP-39 test phrase of zero
// entropy (public), the one phrase typed or pasted here; at the large sizes no wallet is opened. What the test reads is
// written to `CHECKS/words.txt`, the screenshots to `SHOTS`.
//
// `testPasteFromTheFieldsMenu` (spec 00105, E1): a paste through the field's own edit menu, hidden and shown, empties
// the pasteboard as the app's Paste button does.

import UIKit
import XCTest

extension UmbraWalletAppUITests {
    /// The box's height at the default text size once the shown field holds more lines than it shows.
    static let wordsCap: CGFloat = 120

    /// The eye at the box's top trailing corner.
    func wordsEye(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["words-eye"]
    }

    /// The box around the field (its border): as high as the field.
    func wordsBox(_ app: XCUIApplication) -> XCUIElement {
        el(app, "words-box")
    }

    /// The field while the words are shown: the element with the field's identifier that is not a secure text field.
    func shownWordsField(_ app: XCUIApplication) -> XCUIElement {
        let notSecure = NSPredicate(format: "identifier == 'mnemonic-field' AND elementType != %lu",
                                    XCUIElement.ElementType.secureTextField.rawValue)
        return app.descendants(matching: .any).matching(notSecure).firstMatch
    }

    /// Paste, under its identifier or its label.
    func pasteWords(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["paste-words"].exists ? app.buttons["paste-words"] : app.buttons["Paste"]
    }

    /// Whether the words are hidden: the secure text field there and the shown field not, or the other way round.
    func wordsHidden(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let hidden = app.secureTextFields["mnemonic-field"].exists
        XCTAssertNotEqual(hidden, shownWordsField(app).exists, "one field at a time", file: file, line: line)
        return hidden
    }

    /// Taps the eye and checks the state it leaves, and the eye's label for the next tap.
    func tapEye(_ app: XCUIApplication, expectHidden: Bool, file: StaticString = #filePath, line: UInt = #line) {
        wordsEye(app).tap()
        let field = expectHidden ? app.secureTextFields["mnemonic-field"] : shownWordsField(app)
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

    /// Launches the app with no wallet at a text size and opens Restore wallet.
    func openRestore(size: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UIPreferredContentSizeCategoryName", size]
        app.launch()
        XCTAssertTrue(app.buttons["restore-wallet"].waitForExistence(timeout: 20))
        app.buttons["restore-wallet"].tap()
        XCTAssertTrue(wordsField(app).waitForExistence(timeout: 5))
        return app
    }

    /// An element's frame once it has stopped moving (a row of the list follows the box's height).
    func settledFrame(_ element: XCUIElement) -> CGRect {
        var last = element.frame
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval: 0.25)
            let now = element.frame
            if now == last { return now }
            last = now
        }
        return last
    }

    /// Whether two frames share more than a sliver.
    func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width > 0.5 && i.height > 0.5
    }

    /// The first step's layout at one text size, which every later step is held to: the eye's size, and how far under
    /// the box OK, Back and Paste each are.
    struct RestoreLayout {
        var eye: CGSize
        var under: [String: CGFloat]
    }

    /// Reads the box, the field, the eye and the buttons once the box has stopped moving, and checks: the eye at the
    /// box's top trailing corner, its size the first step's; the field inside the box and ending before the eye starts
    /// (no word under it); OK, Back and Paste under the box, each as far under it as at the first step, none of them
    /// over the eye, the row's tallest directly under it (a shorter button sits at the row's middle). Writes what it
    /// read and returns the box's height.
    @discardableResult
    func checkRestoreLayout(_ app: XCUIApplication, _ step: String, _ reference: inout RestoreLayout?,
                            file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
        let box = settledFrame(wordsBox(app))
        let field = wordsField(app).frame
        let eye = wordsEye(app).frame
        let buttons = ["ok": app.buttons["open-wallet"].frame, "back": app.buttons["back"].frame, "paste": pasteWords(app).frame]
        XCTAssertEqual(eye.minY, box.minY, accuracy: 0.5, "\(step): the eye at the box's top", file: file, line: line)
        XCTAssertEqual(eye.maxX, box.maxX, accuracy: 0.5, "\(step): the eye at the box's trailing edge", file: file, line: line)
        XCTAssertTrue(field.minX >= box.minX - 0.5 && field.minY >= box.minY - 0.5 && field.maxY <= box.maxY + 0.5,
                      "\(step): the field \(field) inside the box \(box)", file: file, line: line)
        XCTAssertLessThanOrEqual(field.maxX, eye.minX + 0.5, "\(step): the field ends before the eye starts", file: file, line: line)
        var under: [String: CGFloat] = [:]
        for (name, frame) in buttons {
            under[name] = frame.minY - box.maxY
            XCTAssertGreaterThanOrEqual(frame.minY, box.maxY - 0.5, "\(step): \(name) under the box", file: file, line: line)
            XCTAssertFalse(overlap(frame, eye), "\(step): \(name) clear of the eye", file: file, line: line)
        }
        XCTAssertLessThanOrEqual(under.values.min() ?? .infinity, 30, "\(step): the buttons directly under the box", file: file, line: line)
        if let r = reference {
            XCTAssertEqual(eye.width, r.eye.width, accuracy: 0.5, "\(step): the eye's frame unchanged", file: file, line: line)
            XCTAssertEqual(eye.height, r.eye.height, accuracy: 0.5, "\(step): the eye's frame unchanged", file: file, line: line)
            for (name, gap) in under {
                XCTAssertEqual(gap, r.under[name] ?? .nan, accuracy: 0.5, "\(step): \(name) moved with the box", file: file, line: line)
            }
        } else {
            reference = RestoreLayout(eye: eye.size, under: under)
        }
        let gaps = under.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        record("words.txt", "\(step)\tbox \(box.height) high \(box); eye \(eye); field \(field); under the box: \(gaps)")
        return box.height
    }

    func testRestoreWordsHidden() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture"]
        app.launch()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        logout(app)

        // Hidden at the opening of the screen, the box one line high; the phrase typed shows as dots, the box still one
        // line high.
        app.buttons["restore-wallet"].tap()
        let field = wordsField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(wordsHidden(app), "hidden at the opening")
        XCTAssertEqual(wordsEye(app).label, "Show the words")
        var layout: RestoreLayout?
        let oneLine = checkRestoreLayout(app, "hidden, empty", &layout)
        field.tap()
        field.typeText(Self.publicPhrase)
        let dots = checkDots(app)
        record("words.txt", "typed while hidden\t\(dots.count) characters of dots for \(Self.publicPhrase.count) typed; keyboard \(app.keyboards.count > 0 ? "up" : "down")")
        XCTAssertEqual(passwordOffers(app), [], "no password offer while the hidden field is being typed in")
        XCTAssertEqual(checkRestoreLayout(app, "hidden, the phrase typed", &layout), oneLine, accuracy: 0.5,
                       "one line while hidden, holding the phrase")
        try shot("restore-hidden")

        // The eye shows them: the same text, the box taller and at its cap; then hides them again: one line.
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String, Self.publicPhrase)
        record("words.txt", "shown\tthe phrase typed; keyboard \(app.keyboards.count > 0 ? "up" : "down")")
        let capped = checkRestoreLayout(app, "shown, the phrase", &layout)
        XCTAssertGreaterThan(capped, oneLine + 0.5, "taller with the phrase")
        XCTAssertLessThanOrEqual(capped, Self.wordsCap + 0.5, "never above the cap")
        try shot("restore-shown")
        tapEye(app, expectHidden: true)
        XCTAssertEqual(checkDots(app), dots)
        XCTAssertEqual(checkRestoreLayout(app, "hidden again, the phrase", &layout), oneLine, accuracy: 0.5)
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String, Self.publicPhrase, "the text kept through both taps")
        XCTAssertEqual(checkRestoreLayout(app, "shown again, the phrase", &layout), capped, accuracy: 0.5)

        // Read, not asserted: what typing does in the hidden field once it holds words and takes the keyboard again
        // (iOS empties a secure text field at the first key typed after it starts editing again).
        tapEye(app, expectHidden: true)
        wordsField(app).tap()
        wordsField(app).typeText(" x")
        tapEye(app, expectHidden: false)
        let after = wordsField(app).value as? String ?? ""
        record("words.txt", "typed \" x\" in the hidden field again\t\(after == Self.publicPhrase + " x" ? "kept: the phrase and \" x\"" : "the field holds \(after.count) characters, the phrase \(after.hasPrefix(Self.publicPhrase) ? "kept" : "gone")")")

        // Back from the shown state empties the field; the screen opens again hidden and empty, one line high, and one
        // line high shown.
        app.buttons["back"].tap()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 5))
        app.buttons["restore-wallet"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(wordsHidden(app), "hidden again at the next opening")
        XCTAssertEqual(checkRestoreLayout(app, "hidden, empty after Back", &layout), oneLine, accuracy: 0.5)
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String ?? "", "", "Back emptied the field")
        XCTAssertEqual(checkRestoreLayout(app, "shown, empty", &layout), oneLine, accuracy: 0.5, "one line shown when empty")

        // The words typed one at a time while shown: the box grows a line at a time, never shrinks, stops at its cap.
        let words = Self.publicPhrase.split(separator: " ").map(String.init)
        shownWordsField(app).tap()
        var heights: [CGFloat] = [oneLine]
        for (i, word) in words.enumerated() {
            shownWordsField(app).typeText(i == 0 ? word : " " + word)
            let height = settledFrame(wordsBox(app)).height
            if abs(height - heights.last!) > 0.5 {
                XCTAssertEqual(checkRestoreLayout(app, "shown, \(i + 1) words typed", &layout), height, accuracy: 0.5)
            }
            heights.append(height)
        }
        XCTAssertEqual(wordsField(app).value as? String, Self.publicPhrase, "the phrase typed while shown")
        XCTAssertEqual(passwordOffers(app), [], "no password offer while the shown field is being typed in")
        let rises = zip(heights, heights.dropFirst()).map { $1 - $0 }
        let lines = rises.filter { $0 > 0.5 }
        record("words.txt", "heights, a word at a time while shown\t\(heights.map { "\($0)" }.joined(separator: " ")); rises \(lines)")
        XCTAssertTrue(rises.allSatisfy { $0 > -0.5 }, "the box never shrinks while words are typed")
        XCTAssertGreaterThanOrEqual(lines.count, 3, "a line at a time")
        let fullLines = Array(lines.dropLast())
        let line = fullLines.reduce(0, +) / CGFloat(max(fullLines.count, 1))
        for rise in fullLines { XCTAssertEqual(rise, line, accuracy: 1, "each rise one line") }
        XCTAssertLessThanOrEqual(lines.last ?? 0, line + 1, "the last rise no more than a line, to the cap")
        XCTAssertLessThanOrEqual(heights.max() ?? 0, Self.wordsCap + 0.5, "never above the cap")
        XCTAssertEqual(heights.last ?? 0, Self.wordsCap, accuracy: 0.5, "the cap reached, the rest scrolls")
        XCTAssertEqual(capped, Self.wordsCap, accuracy: 0.5, "the phrase at the cap")
        // The box's room around the field, above and below: what of the cap does not scale with the text.
        let padding = capped - wordsField(app).frame.height
        XCTAssertEqual(checkRestoreLayout(app, "shown, the phrase typed", &layout), capped, accuracy: 0.5)
        tapEye(app, expectHidden: true)
        XCTAssertEqual(checkRestoreLayout(app, "hidden, the phrase typed while shown", &layout), oneLine, accuracy: 0.5)

        // Back from the hidden state; the screen opens again empty. A paste while shown fills the field, the box at its
        // cap; the pasteboard is emptied.
        app.buttons["back"].tap()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 5))
        app.buttons["restore-wallet"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(wordsHidden(app))
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String ?? "", "", "Back emptied the field")
        XCTAssertEqual(checkRestoreLayout(app, "shown, empty after Back", &layout), oneLine, accuracy: 0.5, "one line again after Back")
        UIPasteboard.general.string = Self.publicPhrase
        XCTAssertTrue(pasteWords(app).waitForExistence(timeout: 5))
        pasteWords(app).tap()
        XCTAssertTrue(poll(5) { (shownWordsField(app).value as? String) == Self.publicPhrase }, "the paste reached the shown field")
        XCTAssertFalse(UIPasteboard.general.hasStrings, "the app emptied the pasteboard")
        XCTAssertEqual(checkRestoreLayout(app, "shown, the phrase pasted", &layout), capped, accuracy: 0.5)
        record("words.txt", "pasted while shown\tthe phrase, the box at its cap, the pasteboard empty")

        // Back again, and the screen opens hidden and empty.
        app.buttons["back"].tap()
        XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 5))
        app.buttons["restore-wallet"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(wordsHidden(app))
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String ?? "", "", "Back emptied the field")
        tapEye(app, expectHidden: true)

        // A paste while hidden stays hidden, one line high, and is the pasted text once shown; the pasteboard is
        // emptied.
        UIPasteboard.general.string = Self.publicPhrase
        let paste = pasteWords(app)
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertTrue(poll(5) { (app.secureTextFields["mnemonic-field"].value as? String ?? "").count > 0 }, "the paste reached the field")
        XCTAssertTrue(wordsHidden(app), "still hidden after the paste")
        _ = checkDots(app)
        XCTAssertFalse(UIPasteboard.general.hasStrings, "the app emptied the pasteboard")
        XCTAssertEqual(checkRestoreLayout(app, "hidden, the phrase pasted", &layout), oneLine, accuracy: 0.5)
        tapEye(app, expectHidden: false)
        XCTAssertEqual(wordsField(app).value as? String, Self.publicPhrase, "the pasted text, once shown")
        XCTAssertEqual(checkRestoreLayout(app, "shown, the phrase pasted while hidden", &layout), capped, accuracy: 0.5)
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

        // A large and the largest accessibility text size, no wallet opened: one line hidden and shown empty, a line
        // more once the words wrap, the cap with the phrase and no higher with more; the eye and the
        // buttons held to the box as at the default size. The app is launched again in place of Back, which can lie
        // partly off the screen at the largest size (issue 00074).
        for (name, size) in [("large", "UICTContentSizeCategoryAccessibilityL"), ("largest", Self.largestText)] {
            var large = openRestore(size: size)
            XCTAssertTrue(wordsHidden(large))
            var largeLayout: RestoreLayout?
            let largeLine = checkRestoreLayout(large, "\(name) size, hidden, empty", &largeLayout)

            // Shown and empty: one line; words typed until the first rise, which is one line's height.
            tapEye(large, expectHidden: false)
            XCTAssertEqual(checkRestoreLayout(large, "\(name) size, shown, empty", &largeLayout), largeLine, accuracy: 0.5,
                           "one line shown when empty at the \(name) size")
            shownWordsField(large).tap()
            var rise: CGFloat = 0
            for i in 0..<6 where rise == 0 {
                shownWordsField(large).typeText(i == 0 ? "abandon" : " abandon")
                let height = settledFrame(wordsBox(large)).height
                if height > largeLine + 0.5 { rise = height - largeLine }
            }
            XCTAssertGreaterThan(rise, 0, "a line more once the words wrap at the \(name) size")
            record("words.txt", "\(name) size, one line\t\(rise) points")
            large.terminate()

            // Hidden, the phrase typed: one line.
            large = openRestore(size: size)
            let largeField = wordsField(large)
            XCTAssertTrue(wordsHidden(large))
            largeField.tap()
            largeField.typeText(Self.publicPhrase)
            _ = checkDots(large)
            XCTAssertTrue(wordsEye(large).isHittable, "the eye can be tapped at the \(name) size")
            XCTAssertEqual(checkRestoreLayout(large, "\(name) size, hidden, the phrase", &largeLayout), largeLine, accuracy: 0.5,
                           "one line while hidden at the \(name) size")
            let screen = large.frame
            let outside = ["eye": wordsEye(large).frame, "ok": large.buttons["open-wallet"].frame, "back": large.buttons["back"].frame,
                           "paste": pasteWords(large).frame].filter { !screen.contains($0.value) }.keys.sorted()
            record("words.txt", "\(name) size\tscreen \(screen.width) wide; outside the screen: \(outside.joined(separator: ", "))")
            try shot("restore-hidden-\(name)")

            // Shown: at the cap; more words typed scroll inside, the box no higher.
            tapEye(large, expectHidden: false)
            XCTAssertEqual(wordsField(large).value as? String, Self.publicPhrase)
            let largeCap = checkRestoreLayout(large, "\(name) size, shown, the phrase", &largeLayout)
            // The cap scales as the text does: its height over the default size's is a line's height over the default line's.
            let scaled = padding + (Self.wordsCap - padding) * rise / line
            record("words.txt", "\(name) size, the cap\t\(largeCap) points; scaled as the line \(scaled)")
            XCTAssertGreaterThan(largeCap, largeLine + 2 * rise - 1, "taller than three lines at the \(name) size")
            XCTAssertEqual(largeCap, scaled, accuracy: scaled * 0.03, "the cap scaled as the line at the \(name) size")
            try shot("restore-shown-\(name)")
            shownWordsField(large).tap()
            shownWordsField(large).typeText(" abandon abandon")
            XCTAssertEqual(checkRestoreLayout(large, "\(name) size, shown, more words", &largeLayout), largeCap, accuracy: 0.5,
                           "no higher than the cap at the \(name) size")
            large.terminate()
        }
    }

    /// E1: Paste from the field's own edit menu, while hidden and while shown: the words reach the field and the
    /// pasteboard holds no text after.
    func testPasteFromTheFieldsMenu() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture"]
        app.launch()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        logout(app)
        for shown in [false, true] {
            app.buttons["restore-wallet"].tap()
            XCTAssertTrue(app.secureTextFields["mnemonic-field"].waitForExistence(timeout: 5))
            if shown { tapEye(app, expectHidden: false) }
            let field = shown ? shownWordsField(app) : app.secureTextFields["mnemonic-field"]
            UIPasteboard.general.string = Self.publicPhrase
            XCTAssertTrue(UIPasteboard.general.hasStrings)
            field.tap()
            field.press(forDuration: 1.2)
            let paste = app.menuItems["Paste"]
            XCTAssertTrue(paste.waitForExistence(timeout: 5), "the field's menu offers Paste")
            paste.tap()
            XCTAssertTrue(poll(5) { (field.value as? String ?? "").count >= Self.publicPhrase.count }, "the paste reached the field")
            if shown { XCTAssertEqual(field.value as? String, Self.publicPhrase) }
            XCTAssertFalse(UIPasteboard.general.hasStrings, "the field's paste emptied the pasteboard (\(shown ? "shown" : "hidden"))")
            record("words.txt", "pasted from the field's menu, \(shown ? "shown" : "hidden")\tthe pasteboard \(UIPasteboard.general.hasStrings ? "still holds text" : "empty")")
            try shot("restore-menu-paste-\(shown ? "shown" : "hidden")")
            app.buttons["back"].tap()
            XCTAssertTrue(app.buttons["create-wallet"].waitForExistence(timeout: 5))
        }
    }
}
