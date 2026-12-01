// The reports a wallet keeps (`Wallet.keep`): the last 60, and the last full sync's apart from them, so the Details
// screen still shows a full sync that 60 later reports pushed out. The wallet is the BIP-39 test phrase of 32 zero bytes
// of entropy (public), its storage in memory; the reports are made up and no request is sent.
@testable import UmbraWallet
import XCTest

final class ReportsTests: XCTestCase {
    func report(_ kind: String, _ n: Int, history: Bool = false) -> SyncReport {
        SyncReport(startedAt: "report \(n)", kind: kind, scanner: "cpu", phases: history ? [PhaseCost(phase: "history · manifest")] : [],
                   totals: CostTotals(), requests: [], shielded: nil, dust: nil, log: [], error: nil)
    }

    func testTheLastFullSyncIsKeptPastSixtyReports() throws {
        let wallet = try Wallet.open(server: "http://127.0.0.1:1", secret: followPhrase, storage: MemoryStorage())
        XCTAssertNil(wallet.lastFullSync)
        wallet.keep(report("first", 0))
        for n in 1...70 { wallet.keep(report("incremental", n, history: n == 35)) }
        XCTAssertEqual(wallet.reports.count, syncReportsKept)
        XCTAssertEqual(wallet.reports.first?.startedAt, "report 11")
        XCTAssertFalse(wallet.reports.contains { $0.kind == "first" }, "the full sync pushed out of the 60")
        XCTAssertEqual(wallet.lastFullSync?.startedAt, "report 0", "and still kept")
        // The next full sync replaces it; a read of where coins were spent (kind "incremental") never does.
        wallet.keep(report("first", 71))
        wallet.keep(report("incremental", 72, history: true))
        XCTAssertEqual(wallet.lastFullSync?.startedAt, "report 71")
        XCTAssertEqual(wallet.reports.count, syncReportsKept)
    }
}
