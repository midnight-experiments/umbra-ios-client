// The checks of a secret the user typed (`Keys.swift`), before anything is derived. Needs no server.
import Foundation
@testable import UmbraWallet
import XCTest

final class KeysTests: XCTestCase {
    /// A Zswap seed is 64 ASCII hexadecimal digits, as the Rust library takes: 64 full-width zeros are refused here, not
    /// read by the library as the words of a phrase (spec 00105, C5).
    func testASeedIsSixtyFourASCIIHexadecimalDigits() {
        let ascii = String(repeating: "0", count: 64)
        let fullWidth = String(repeating: "\u{FF10}", count: 64)
        XCTAssertTrue(isZswapSeedHex(ascii))
        XCTAssertTrue(isZswapSeedHex("0x" + String(repeating: "aF", count: 32)))
        XCTAssertTrue(secretOpensWallet(ascii))
        XCTAssertFalse(isZswapSeedHex(fullWidth))
        XCTAssertFalse(secretOpensWallet(fullWidth))
        XCTAssertFalse(isZswapSeedHex("0x" + String(repeating: "\u{FF41}", count: 64)), "full-width a")
    }
}
