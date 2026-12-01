// The web wallet's `test/shielded.test.ts`, case for case: the scan of the fixture chain's commitments file with each
// wallet's key, and each match settled with its read record (`Sync/ShieldedCrypto.swift`). The web wallet takes a
// wallet's scan secret from the vector; here the keys are made from the vector's Zswap seed (`stream`), whose scan
// secret is the vector's `secret` (phase 1's tests check that). The scan runs through the Rust library on one thread
// and through `CoreScanner` on several, with the same result. Needs no server.
import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

final class ShieldedTests: XCTestCase {
    /// "scans the fixture chain's commitments file with each wallet's secret".
    func testScansTheFixtureChainsCommitmentsFileWithEachWalletsSecret() async throws {
        let chain = try vectorJSON("commitments-file/fixture-chain.json")
        let file = try hexBytes(chain["heights"]?.array?.last?["file"])
        let scan = try vectorJSON("commitments-file/scan.json")
        var byName: [String: WalletKeys] = [:]
        for wallet in try XCTUnwrap(scan["wallets"]?.array) {
            let name = wallet["name"]!.string!
            let keys = try WalletKeys.fromZswapSeed(seed: Data(try hexBytes(wallet["stream"])))
            byName[name] = keys
            let matches = ints(wallet["matches"])
            XCTAssertEqual(try RustLibrary.scan(Data(file), keys).map(Int.init), matches, "wallet \(name), one thread")
            let threaded = try await CoreScanner(threads: 3).scan(file[...], keys: keys, progress: nil)
            XCTAssertEqual(threaded, matches, "wallet \(name), three threads")
            // Pad 0 of each entry's point is the vector's (nil for the entry of zeros).
            for (i, pad) in try XCTUnwrap(wallet["pads"]?.array).enumerated() {
                let pads = try RustLibrary.pads(Array(file[(36 * i)..<(36 * i + 32)]), keys)
                if pad.isNull {
                    XCTAssertNil(pads, "wallet \(name), entry \(i)")
                } else {
                    XCTAssertEqual(pads.map { Bytes.hex($0[0..<32]) }, pad.string, "wallet \(name), entry \(i)")
                }
            }
        }
        // A forged entry matches the scan and is a candidate like the wallet's own; only the record settles them.
        let candidates = try XCTUnwrap(scan["candidates"])
        let a = try XCTUnwrap(byName[candidates["wallet"]!.string!])
        XCTAssertEqual(try RustLibrary.scan(Data(try hexBytes(candidates["file"])), a).map(Int.init), ints(candidates["matches"]))
    }

    /// "settles each match with its read record, and drops the other wallet's outputs".
    func testSettlesEachMatchWithItsReadRecordAndDropsTheOtherWalletsOutputs() throws {
        let vector = try vectorJSON("read-record/decrypt.json")
        var settled = 0
        for wallet in try XCTUnwrap(vector["wallets"]?.array) {
            let keys = try WalletKeys.fromZswapSeed(seed: Data(try hexBytes(wallet["stream"])))
            XCTAssertEqual(keys.coinPublicKeyHex, wallet["coinPublicKey"]?.string)
            for output in try XCTUnwrap(wallet["outputs"]?.array) {
                let position = output["position"]!.int!
                switch try settleOutput(entry: try hexBytes(output["entry"]), record: try hexBytes(output["record"]), keys: keys) {
                case let .failure(refusal):
                    XCTFail("position \(position): \(refusal.reason)")
                case let .success(result):
                    XCTAssertEqual(Bytes.hex(result.commitment), output["commitment"]?.string, "position \(position)")
                    let coin = output["coin"]!
                    XCTAssertEqual(Bytes.hex(result.coin.nonce), coin["nonce"]?.string, "position \(position)")
                    XCTAssertEqual(Bytes.hex(result.coin.type), coin["type"]?.string, "position \(position)")
                    XCTAssertEqual(result.coin.value.description, coin["value"].map(jsString), "position \(position)")
                    settled += 1
                }
            }
            for other in try XCTUnwrap(wallet["others"]?.array) {
                if case .success = try settleOutput(entry: try hexBytes(other["entry"]), record: try hexBytes(other["record"]), keys: keys) {
                    XCTFail("position \(other["position"]!.int!): another wallet's output settled")
                }
            }
        }
        XCTAssertGreaterThan(settled, 5)
    }
}

/// The JSON value of a vector field that is an array of integers.
func ints(_ value: JSONValue?) -> [Int] { value?.array?.compactMap(\.int) ?? [] }
