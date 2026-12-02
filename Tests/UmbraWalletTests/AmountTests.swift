// The amount a person types in the Send form (`Send/Amount.swift`): a comma or a dot as its decimal separator, never a
// separator of thousands, and the field's text with a typed comma written as a dot.

@testable import UmbraWallet
import XCTest

final class AmountTests: XCTestCase {
    func testADotOrACommaIsTheDecimalSeparator() {
        XCTAssertEqual(amountUnits("1.5", decimals: 6), "1500000")
        XCTAssertEqual(amountUnits("1,5", decimals: 6), "1500000")
        XCTAssertEqual(amountUnits(" 2,25 ", decimals: 6), "2250000")
        XCTAssertEqual(amountUnits("0,000001", decimals: 6), "1")
        XCTAssertEqual(amountUnits("0.000001", decimals: 6), "1")
        XCTAssertEqual(amountUnits("15", decimals: 6), "15000000")
        XCTAssertEqual(amountUnits("007", decimals: 0), "7")
        XCTAssertEqual(amountUnits("0", decimals: 6), "0")
        XCTAssertEqual(amountUnits("0,0", decimals: 6), "0")
    }

    /// "1,000" is one, as the field shows it ("1.000"): a comma is never dropped as a separator of thousands.
    func testNoSeparatorOfThousands() {
        XCTAssertEqual(amountUnits("1,000", decimals: 6), "1000000")
        XCTAssertNil(amountUnits("1,000.5", decimals: 6))
        XCTAssertNil(amountUnits("1.000,5", decimals: 6))
        XCTAssertNil(amountUnits("1,000,000", decimals: 6))
        XCTAssertNil(amountUnits("1 000", decimals: 6))
    }

    func testWhatIsNoAmount() {
        XCTAssertNil(amountUnits("", decimals: 6))
        XCTAssertNil(amountUnits(",5", decimals: 6))
        XCTAssertNil(amountUnits("1,", decimals: 6))
        XCTAssertNil(amountUnits("1,,5", decimals: 6))
        XCTAssertNil(amountUnits("1.5.0", decimals: 6))
        XCTAssertNil(amountUnits("-1", decimals: 6))
        XCTAssertNil(amountUnits("1e3", decimals: 6))
        XCTAssertNil(amountUnits("1,1234567", decimals: 6))
        XCTAssertNil(amountUnits("5,0", decimals: 0))
        XCTAssertNil(amountUnits("١,٥", decimals: 6))
    }

    func testATypedCommaShowsAsADot() {
        XCTAssertEqual(amountTyped("1,5"), "1.5")
        XCTAssertEqual(amountTyped("1.5"), "1.5")
        XCTAssertEqual(amountTyped("12"), "12")
        XCTAssertEqual(amountTyped(","), ".")
        XCTAssertEqual(amountTyped(""), "")
    }
}
