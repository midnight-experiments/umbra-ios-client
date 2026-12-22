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

    /// Base units as the screens write them (spec 00105, E3): every decimal for a payment's review, eight for a balance.
    func testEveryDecimalOnTheReviewAndEightForABalance() {
        XCTAssertEqual(formatUnits("1", decimals: 18), "0.000000000000000001")
        XCTAssertEqual(formatUnits("1", decimals: 18, maxFraction: 8), "0.00000000")
        XCTAssertEqual(formatUnits("1000000000", decimals: 18), "0.000000001")
        XCTAssertEqual(formatUnits("9000000000", decimals: 18), "0.000000009")
        XCTAssertEqual(formatUnits("1234567123456789012345678", decimals: 18), "1,234,567.123456789012345678")
        XCTAssertEqual(formatUnits("1234567123456789012345678", decimals: 18, maxFraction: 8), "1,234,567.12345678")
        XCTAssertEqual(formatUnits("1500000", decimals: 6), "1.5")
        XCTAssertEqual(formatUnits("000", decimals: 6), "0")
        XCTAssertEqual(formatUnits("1234567", decimals: 0), "1,234,567")
    }
}
