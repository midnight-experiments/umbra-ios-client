// The JSON writer's numbers against JavaScript's `String(number)` (spec 00105, E4): whole numbers of 2^53 and more, where
// the exact integer is not JavaScript's text, and 2^63 and more, which `Int64` cannot hold.

@testable import UmbraClient
import XCTest

final class JSONWriteTests: XCTestCase {
    func testWholeNumbersAsJavaScriptWritesThem() {
        // Each value with the text `String(value)` gives in JavaScript (Node 24).
        let cases: [(Double, String)] = [
            (9007199254740994, "9007199254740994"),
            (-9007199254740994, "-9007199254740994"),
            (9223372036854774784, "9223372036854775000"),
            (9223372036854775808, "9223372036854776000"),
            (-9223372036854775808, "-9223372036854776000"),
            (18446744073709551616, "18446744073709552000"),
            (1e20, "100000000000000000000"),
            (1e21, "1e+21"),
            (9007199254740991, "9007199254740991"),
            (0, "0"),
            (1.5, "1.5"),
        ]
        for (value, javaScript) in cases {
            XCTAssertEqual(JSONNumber(value).text, javaScript, "\(value)")
            XCTAssertEqual(JSONNumber(value).double, value, "\(value) reads back")
        }
    }
}
