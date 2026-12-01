// The reports a wallet keeps (`Wallet.keep`): the last 60, and the last full sync's apart from them, so the Details
// screen still shows a full sync that 60 later reports pushed out; and the last full and incremental syncs' saved with
// the wallet's data (`<prefix>/reports.plist`) and read when the wallet is opened again, none when there is no file, one
// that cannot be read, or one of a format this build does not know; dropped by `forget` and `Wallet.deleteStored`. The
// wallet is the BIP-39 test phrase of 32 zero bytes of entropy (public), its storage in memory; the reports are made up
// and no request is sent.
@testable import UmbraWallet
import XCTest

final class ReportsTests: XCTestCase {
    static let server = "http://127.0.0.1:1"

    func report(_ kind: String, _ n: Int, history: Bool = false) -> SyncReport {
        SyncReport(startedAt: "report \(n)", kind: kind, scanner: "cpu", phases: history ? [PhaseCost(phase: "history · manifest")] : [],
                   totals: CostTotals(), requests: [], shielded: nil, dust: nil, log: [], error: nil)
    }

    /// A report with every part filled, as a sync makes one.
    func fullReport(_ kind: String, _ n: Int, error: String? = nil) -> SyncReport {
        var phase = PhaseCost(phase: "shielded · scan")
        phase.requests = 2
        phase.calls = 1
        phase.bytesUp = 482_736
        phase.bytesDown = 45_600
        phase.ms = 1_238.5
        phase.networkMs = 97.25
        phase.note = "76,098 entries by cpu: 5 candidates"
        return SyncReport(
            startedAt: "2026-12-01T20:00:0\(n).123Z", kind: kind, scanner: "metal (Apple M4 Max)", phases: [phase, PhaseCost(phase: "parameters")],
            totals: CostTotals(requests: 24, calls: 5, bytesUp: 2_490_000, bytesDown: 5_610_000, ms: 1_760.25, networkMs: 420.5),
            requests: [RequestLog(phase: "shielded · files", method: "GET", path: "mod-shielded/file/commitments", status: 206, bytesUp: 0, bytesDown: 2_740_000,
                                  ms: 9.5)],
            shielded: ShieldedSummary(height: 3_663_000, blockTime: "2026-12-01T20:00:00Z", entries: 76_098, nullifiers: 59_000, newEntries: 12,
                                      newCandidates: 1, settled: 1, dropped: 0, pending: 0, first: kind == "first"),
            dust: DustSummary(height: 3_663_000, blockTime: "2026-12-01T20:00:00Z", eraFirstHeight: 3_400_000, firstCoins: 2_980, spends: 139_128,
                              leaves: 199_977, newCandidates: 0, newChains: 0, moved: 1, pending: 0, first: kind == "first"),
            log: ["shielded path of position 69310: a line of the log"], error: error)
    }

    func open(_ storage: Storage) throws -> Wallet {
        try Wallet.open(server: Self.server, secret: followPhrase, storage: storage)
    }

    func testTheLastFullSyncIsKeptPastSixtyReports() throws {
        let wallet = try open(MemoryStorage())
        XCTAssertNil(wallet.lastFullSync)
        wallet.keep(report("first", 0))
        for n in 1...70 { wallet.keep(report("incremental", n, history: n == 35), sync: n != 35) }
        XCTAssertEqual(wallet.reports.count, syncReportsKept)
        XCTAssertEqual(wallet.reports.first?.startedAt, "report 11")
        XCTAssertFalse(wallet.reports.contains { $0.kind == "first" }, "the full sync pushed out of the 60")
        XCTAssertEqual(wallet.lastFullSync?.startedAt, "report 0", "and still kept")
        XCTAssertEqual(wallet.lastIncrementalSync?.startedAt, "report 70")
        // The next full sync replaces it; a read of where coins were spent (kind "incremental") replaces neither.
        wallet.keep(report("first", 71))
        wallet.keep(report("incremental", 72, history: true), sync: false)
        XCTAssertEqual(wallet.lastFullSync?.startedAt, "report 71")
        XCTAssertEqual(wallet.lastIncrementalSync?.startedAt, "report 70")
        XCTAssertEqual(wallet.reports.count, syncReportsKept)
    }

    /// Saved when a sync ends, and read by a new wallet object over the same storage: both reports equal, every part.
    func testTheTwoReportsAreSavedAndReadAtTheNextOpen() throws {
        let storage = MemoryStorage()
        let wallet = try open(storage)
        let full = fullReport("first", 1)
        let incremental = fullReport("incremental", 2, error: "NetworkError: The network connection was lost. (-1005)")
        wallet.keep(full)
        wallet.keep(incremental)
        wallet.keep(report("incremental", 3, history: true), sync: false)
        let saved = try XCTUnwrap(try storage.read(wallet.reportsKey))
        print("REPORTS-PLIST \(saved.count) bytes for a full and an incremental report of one phase with a note and one request")

        let again = try open(storage)
        XCTAssertEqual(again.lastFullSync, full)
        XCTAssertEqual(again.lastIncrementalSync, incremental)
        XCTAssertEqual(again.reports.count, 0, "the 60 are not saved")
        // A later incremental sync replaces only its own.
        let later = fullReport("incremental", 4)
        again.keep(later)
        let third = try open(storage)
        XCTAssertEqual(third.lastFullSync, full)
        XCTAssertEqual(third.lastIncrementalSync, later)
    }

    /// No file (a build before this one saved none), a file that cannot be read, and a file of another format: the
    /// wallet opens, with no report.
    func testNoUnreadableOrUnknownReportsOpenAsNone() throws {
        let storage = MemoryStorage()
        let wallet = try open(storage)
        XCTAssertNil(wallet.lastFullSync)
        XCTAssertNil(wallet.lastIncrementalSync)
        let key = wallet.reportsKey

        try storage.write(key, Data("not a property list".utf8))
        let unreadable = try open(storage)
        XCTAssertNil(unreadable.lastFullSync)
        XCTAssertNil(unreadable.lastIncrementalSync)

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var other = SavedReports(full: fullReport("first", 1), incremental: nil)
        other.format = 2
        try storage.write(key, try encoder.encode(other))
        let unknown = try open(storage)
        XCTAssertNil(unknown.lastFullSync, "a format this build does not know")

        // A property list with other keys: an older or a later layout.
        try storage.write(key, try encoder.encode(["format": 1, "reports": 3]))
        XCTAssertNil(try open(storage).lastFullSync)
        // And a sync after it saves over it.
        unreadable.keep(fullReport("first", 5))
        XCTAssertEqual(try open(storage).lastFullSync?.startedAt, "2026-12-01T20:00:05.123Z")
    }

    /// Full Sync's drop (`forget`) and Logout's (`Wallet.deleteStored`) delete the saved reports with the rest.
    func testForgetAndDeleteStoredDropTheSavedReports() throws {
        let storage = MemoryStorage()
        let wallet = try open(storage)
        wallet.keep(fullReport("first", 1))
        wallet.keep(fullReport("incremental", 2))
        XCTAssertNotNil(try storage.read(wallet.reportsKey))
        try wallet.forget()
        XCTAssertNil(try storage.read(wallet.reportsKey), "Full Sync's drop")
        XCTAssertNil(try open(storage).lastFullSync)
        wallet.keep(fullReport("first", 3))
        XCTAssertNotNil(try storage.read(wallet.reportsKey))
        try Wallet.deleteStored(walletId: wallet.keys.walletId(), storage: storage)
        XCTAssertNil(try storage.read(wallet.reportsKey), "Logout's")
        XCTAssertEqual(try storage.keys(prefix: "wallet/"), [])
    }
}
