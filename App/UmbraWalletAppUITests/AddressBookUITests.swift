// The Send form's address book (plan 00068, task 5.4), as a UI test:
//
// - on the fixture wallet (`-UmbraUITestFixture`: the keys of the public BIP-39 test phrase on Preprod, made-up coins,
//   no request sent), which is offered every entry: the button beside the address, labelled; the list with each
//   entry's name and its address shortened, in the book's order; Close leaving the field as it was (empty, then holding
//   a choice); a choice putting the whole address in the field in place of what it held (text typed, an earlier
//   choice), the list closed; the review reached with a chosen address;
// - on the transfer fixture (`-UmbraUITestTransferFixture`, network `local-test`), which no entry is of: no button.
//
// No server and no node is asked anything. With `TEXT_SIZE` set (a content size category,
// `UICTContentSizeCategoryAccessibilityL`) the app runs at that text size. What the test read goes to
// `CHECKS/address-book.txt`, its screenshots to `SHOTS`.

import XCTest

extension UmbraWalletAppUITests {
    /// The book's entries as the app holds them (`AddressBook` in the package): public Preprod shielded addresses. Wallet
    /// Alice's and Wallet Charlie's are the same, as given.
    static let book: [(id: String, name: String, address: String)] = [
        ("address-book-wallet-alice", "Wallet Alice",
         "mn_shield-addr_preprod12kjg9g5m3semj2gwgepst0ly45j6xmkd8q40kuakx3vz2sag8znwetwl5paffs9dl5hy3ut5gxl7tjdxjwcpncqt6wyz0vfz7ul6hgcxvypya"),
        ("address-book-wallet-bob", "Wallet Bob",
         "mn_shield-addr_preprod1c634r9jz3tzc49twj0sv8378muj5us52sfefr6g3rl08qd7dxjsajqdpkd32885wjvrjlnwqft3k422vcf03sk0tr9469cum4mrxgnsn8y03j"),
        ("address-book-wallet-charlie", "Wallet Charlie",
         "mn_shield-addr_preprod12kjg9g5m3semj2gwgepst0ly45j6xmkd8q40kuakx3vz2sag8znwetwl5paffs9dl5hy3ut5gxl7tjdxjwcpncqt6wyz0vfz7ul6hgcxvypya"),
    ]

    /// An address shortened as the app shows it (`shortAddress`): its first 26 characters, "…", its last 8.
    func short(_ address: String) -> String {
        address.count > 40 ? "\(address.prefix(26))…\(address.suffix(8))" : address
    }

    /// The launch arguments' text size, when `TEXT_SIZE` is set.
    var textSizeArguments: [String] {
        guard let size = ProcessInfo.processInfo.environment["TEXT_SIZE"], !size.isEmpty else { return [] }
        return ["-UIPreferredContentSizeCategoryName", size]
    }

    /// Scrolls the sheet's form up until `element` can be tapped (never down: a swipe down at a sheet's top closes it).
    func lift(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    /// Opens the address book and checks its list: the entries in the book's order, each its name and its address
    /// shortened, and no other.
    func openBook(_ app: XCUIApplication, shot name: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let button = app.buttons["send-address-book"]
        lift(app, button)
        button.tap()
        XCTAssertTrue(app.navigationBars["Address book"].waitForExistence(timeout: 5), "the list's title", file: file, line: line)
        var tops: [CGFloat] = []
        for entry in Self.book {
            let row = app.buttons[entry.id]
            for _ in 0..<4 where !(row.exists && row.isHittable) {
                app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'address-book-wallet-'")).firstMatch.swipeUp()
            }
            XCTAssertTrue(row.waitForExistence(timeout: 5), entry.name, file: file, line: line)
            XCTAssertTrue(row.isHittable, "\(entry.name) can be tapped", file: file, line: line)
            XCTAssertEqual(row.label, entry.name, file: file, line: line)
            XCTAssertEqual(row.value as? String, short(entry.address), file: file, line: line)
            tops.append(row.frame.minY)
        }
        XCTAssertEqual(tops, tops.sorted(), "the book's order", file: file, line: line)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'address-book-wallet-'"))
        XCTAssertEqual(rows.count, Self.book.count, "no other entry", file: file, line: line)
        if let name {
            // The sheet's opening, which grows out of the button, ended.
            Thread.sleep(forTimeInterval: 1.5)
            try shot(name)
        }
    }

    /// Taps an entry of the open list: the list closes and the field holds its whole address.
    func choose(_ app: XCUIApplication, _ index: Int, file: StaticString = #filePath, line: UInt = #line) {
        let entry = Self.book[index]
        let row = app.buttons[entry.id]
        row.tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.navigationBars["Address book"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed, "the list closed", file: file, line: line)
        XCTAssertEqual(field(app, "send-address").value as? String, entry.address, "the whole address of \(entry.name)", file: file, line: line)
    }

    func testAddressBook() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UmbraUITestReset", "-UmbraUITestFixture"] + textSizeArguments
        app.launch()
        XCTAssertTrue(el(app, "token-twUSDC").waitForExistence(timeout: 20))
        waitForSynced(app)

        // The button, beside the address field: on its row, to its right.
        app.openSend()
        let review = app.buttons["send-review"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        let address = field(app, "send-address")
        let button = app.buttons["send-address-book"]
        lift(app, button)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the address book's button")
        XCTAssertTrue(button.isHittable)
        XCTAssertEqual(button.label, "Address book")
        XCTAssertTrue(address.exists)
        XCTAssertGreaterThanOrEqual(button.frame.minX, address.frame.maxX - 1, "right of the field")
        XCTAssertLessThan(abs(button.frame.midY - address.frame.midY), max(button.frame.height, address.frame.height) / 2, "on the field's row")
        record("address-book.txt", "button\t\(button.label)\tfield \(address.frame)\tbutton \(button.frame)")
        try shot("address-book-form")

        // The list: the three entries, the fixture's address not among them. Close leaves the field empty.
        try openBook(app, shot: "address-book-list")
        record("address-book.txt", "list\t" + Self.book.map { "\($0.name) \(short($0.address))" }.joined(separator: "; "))
        app.buttons["address-book-close"].tap()
        let shut = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.navigationBars["Address book"])
        XCTAssertEqual(XCTWaiter.wait(for: [shut], timeout: 5), .completed)
        let empty = address.value as? String ?? ""
        XCTAssertTrue(empty.isEmpty || empty == address.placeholderValue, "the field still empty: \(empty)")

        // A choice replaces what the field held: the text typed, then the first choice.
        type(app, "send-address", "not an address")
        try openBook(app)
        choose(app, 0)
        try openBook(app)
        choose(app, 1)
        try shot("address-book-chosen")

        // Close leaves the field as it was.
        try openBook(app)
        app.buttons["address-book-close"].tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.navigationBars["Address book"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)
        XCTAssertEqual(address.value as? String, Self.book[1].address)

        // The review with the chosen address: one coin of 12.5 twUSDC for 1, its change, to Wallet Bob.
        type(app, "send-amount", "1")
        lift(app, review)
        review.tap()
        XCTAssertTrue(el(app, "review-coins").waitForExistence(timeout: 15), "the review")
        XCTAssertTrue(el(app, "review-coins").label.contains("1 coin of 12.5"))
        XCTAssertTrue(labelled(app, short(Self.book[1].address)).exists, "the review's To")
        record("address-book.txt", "review\tto \(short(Self.book[1].address))\t\(el(app, "review-coins").label)")
        try shot("address-book-review")

        // Back to the form: Wallet Charlie, given with Wallet Alice's address, reviewed too.
        let back = app.buttons["send-back"]
        lift(app, back)
        back.tap()
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        try openBook(app)
        choose(app, 2)
        lift(app, review)
        review.tap()
        XCTAssertTrue(el(app, "review-coins").waitForExistence(timeout: 15), "the review")
        XCTAssertTrue(labelled(app, short(Self.book[2].address)).exists, "the review's To")
        record("address-book.txt", "review\tto \(short(Self.book[2].address))\t\(el(app, "review-coins").label)")

        // The transfer fixture's network, `local-test`: no entry of it, so no button.
        app.terminate()
        let other = XCUIApplication()
        other.launchArguments = ["-UmbraUITestReset", "-UmbraUITestTransferFixture"] + textSizeArguments
        other.launch()
        XCTAssertTrue(el(other, Self.fixtureToken).waitForExistence(timeout: 30), "the transfer fixture's coins")
        other.openSend()
        XCTAssertTrue(other.buttons["send-review"].waitForExistence(timeout: 10))
        XCTAssertTrue(field(other, "send-address").exists)
        XCTAssertFalse(other.buttons["send-address-book"].exists, "no entry of local-test: no button")
        record("address-book.txt", "transfer fixture (local-test)\tno button")
        try shot("address-book-none")
    }
}
