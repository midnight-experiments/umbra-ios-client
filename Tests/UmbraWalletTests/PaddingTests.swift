// The web wallet's `test/padding.test.ts`, case for case: how a call is padded under each policy, and how the wallet's
// rows and the dummies are planned into calls (`Pir/Reader.swift`). Needs no server.
import UmbraClient
@testable import UmbraWallet
import XCTest

final class PaddingTests: XCTestCase {
    /// "gives each policy's count for the rows read of a table".
    func testEachPolicysCountForTheRowsReadOfATable() {
        func counts(_ padding: Padding) -> [Int] { [0, 1, 2, 3, 4, 5, 8, 9, 16, 17, 32].map { paddedCount(padding, $0, 32) } }
        XCTAssertEqual(counts(.full), [32, 32, 32, 32, 32, 32, 32, 32, 32, 32, 32])
        XCTAssertEqual(counts(.pad8), [8, 8, 8, 8, 8, 8, 8, 32, 32, 32, 32])
        XCTAssertEqual(counts(.pad4), [4, 4, 4, 4, 4, 16, 16, 16, 16, 32, 32])
        XCTAssertEqual(counts(.pow2), [1, 1, 2, 4, 4, 8, 8, 16, 16, 32, 32])
        XCTAssertEqual(counts(.none), [0, 1, 2, 3, 4, 5, 8, 9, 16, 17, 32])
        // Never more than a call sends to one table (11 with three tables).
        XCTAssertEqual(paddedCount(.pad4, 5, 11), 11)
        XCTAssertEqual(paddedCount(.pow2, 9, 11), 11)
    }

    /// "plans the wallet's rows first, then dummies, and no call only without padding".
    func testWalletsRowsFirstThenDummiesAndNoCallOnlyWithoutPadding() throws {
        let manifest = try parseManifest(.shielded, try String(contentsOf: vectorURL("manifest/shielded-mainnet.json"), encoding: .utf8))
        let reads = [RowRead(table: 0, row: 7), RowRead(table: 0, row: 7), RowRead(table: 0, row: 9), RowRead(table: 0, row: 300)]
        let plan = try XCTUnwrap(try planPadded(manifest, "commitments", reads: reads, padding: .pow2).first)
        XCTAssertEqual(plan.requests.map(\.real), [true, true, true, false])
        XCTAssertEqual(plan.requests.prefix(3).map(\.row), [7, 9, 300])
        XCTAssertEqual(plan.layout.counts, [4])
        XCTAssertEqual(plan.layout.bodyBytes, 4 * 40_228)
        XCTAssertEqual(try planPadded(manifest, "commitments", reads: [], padding: .pow2).map(\.requests.count), [1])
        XCTAssertEqual(try planPadded(manifest, "commitments", reads: [], padding: .pad8).map(\.requests.count), [8])
        XCTAssertEqual(try planPadded(manifest, "commitments", reads: [], padding: .none).count, 0)
        let full = try planPadded(manifest, "commitments", reads: reads, padding: .full)
        XCTAssertEqual(full.count, 1)
        XCTAssertTrue(full[0].layout.full)
        // 33 rows of one table are two calls under every policy.
        let many = (0..<33).map { RowRead(table: 0, row: $0) }
        XCTAssertEqual(try planPadded(manifest, "commitments", reads: many, padding: .pow2).map(\.requests.count), [32, 1])
    }
}
