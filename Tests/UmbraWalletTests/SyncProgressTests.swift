// The first sync's progress (`SyncProgress`) over recorded lists of phases: the phases of wallet A's first sync in the
// order of plan 00072's task 6.11 (every file as of one height, the scan and the spends, then the manifest of that
// height; names only, the order the meter started them, the server's height and the Dust's generation roots left out as
// they count nothing), and the same sync without its Dust half, as a wallet opened from a Zswap seed runs it. Needs no
// server.
@testable import UmbraWallet
import XCTest

final class SyncProgressTests: XCTestCase {
    /// Wallet A's first sync, phase by phase.
    static let recorded = [
        "shielded · files", "shielded · scan", "shielded · spends", "shielded · manifest", "shielded · masks",
        "shielded · read coins", "shielded · paths", "shielded · save", "dust · files", "dust · scan", "dust · manifest",
        "dust · masks", "dust · read first coins", "dust · walk", "dust · check chains", "dust · generation paths",
        "dust · save", "parameters",
    ]
    /// The same without the Dust half.
    static let recordedWithoutDust = recorded.filter { !$0.hasPrefix("dust · ") }

    /// The first `count` phases of `names`: every one ended but the last, which is under way unless `ended`.
    func phases(_ names: [String], _ count: Int, ended: Bool = false) -> [PhaseCost] {
        names.prefix(count).enumerated().map { i, name in
            var p = PhaseCost(phase: name)
            if i < count - 1 || ended { p.ms = 12.5 }
            return p
        }
    }

    func testTheListIsTheRecordedSyncs() {
        XCTAssertEqual(SyncProgress.phases(dust: true), Self.recorded)
        XCTAssertEqual(SyncProgress.phases(dust: false), Self.recordedWithoutDust)
        XCTAssertEqual(SyncProgress.phases(dust: true).count, 18)
        XCTAssertEqual(SyncProgress.phases(dust: false).count, 9)
    }

    /// Before the first phase: nothing done, "Starting".
    func testStarting() {
        for dust in [true, false] {
            let p = SyncProgress(phases: [], dust: dust)
            XCTAssertEqual(p, SyncProgress.starting(dust: dust))
            XCTAssertEqual(p.fraction, 0)
            XCTAssertEqual(p.step, "Starting")
        }
    }

    /// Each phase under way counts the phases before it as done, and names itself; the share rises at each phase and
    /// reaches 1 when the last one ends.
    func testEachPhaseOfTheRecordedSync() {
        for (names, dust) in [(Self.recorded, true), (Self.recordedWithoutDust, false)] {
            var before = -1.0
            for k in 1...names.count {
                let p = SyncProgress(phases: phases(names, k), dust: dust)
                XCTAssertEqual(p.total, names.count)
                XCTAssertEqual(p.done, k - 1, names[k - 1])
                XCTAssertEqual(p.fraction, Double(k - 1) / Double(names.count), accuracy: 1e-12)
                XCTAssertGreaterThan(p.fraction, before, names[k - 1])
                XCTAssertEqual(p.step, SyncProgress.words(names[k - 1]))
                XCTAssertNotEqual(p.step, names[k - 1], "words, not the meter's key")
                before = p.fraction
            }
            let end = SyncProgress(phases: phases(names, names.count, ended: true), dust: dust)
            XCTAssertEqual(end.done, names.count)
            XCTAssertEqual(end.fraction, 1)
        }
    }

    /// A few of the words, as a person reads them.
    func testWords() {
        XCTAssertEqual(SyncProgress.words("shielded · files"), "Reading the commitments file")
        XCTAssertEqual(SyncProgress.words("shielded · scan"), "Scanning for this wallet's coins")
        XCTAssertEqual(SyncProgress.words("shielded · read coins"), "Reading the coins")
        XCTAssertEqual(SyncProgress.words("dust · files"), "Reading the Dust files")
        XCTAssertEqual(SyncProgress.words("history · masks"), "history · masks", "a phase not known here: its own name")
        XCTAssertEqual(SyncProgress.words("height"), "Asking the server its height")
        for name in Self.recorded + ["height", "shielded · date map", "dust · date map", "dust · generation roots"] {
            let words = SyncProgress.words(name)
            XCTAssertFalse(words.contains("·"), words)
            XCTAssertEqual(words.first?.isUppercase, true, words)
        }
    }

    /// The server's height and the date map, read before the files at a first sync with a start date, are named while
    /// they run and count nothing.
    func testTheHeightAndTheDateMapTakeTheFilesPlace() {
        var withMap = [PhaseCost(phase: "height")]
        XCTAssertEqual(SyncProgress(phases: withMap, dust: true).done, 0)
        XCTAssertEqual(SyncProgress(phases: withMap, dust: true).step, "Asking the server its height")
        withMap[0].ms = 3
        withMap.append(PhaseCost(phase: "shielded · date map"))
        let p = SyncProgress(phases: withMap, dust: true)
        XCTAssertEqual(p.done, 0)
        XCTAssertEqual(p.step, "Finding where the start date begins")
        withMap[1].ms = 3
        withMap.append(PhaseCost(phase: "shielded · files"))
        XCTAssertEqual(SyncProgress(phases: withMap, dust: true).done, 0)
    }

    /// A move to a newer target height after the scan: the server's height, the files and the scan again; the scan counts
    /// once, the share stays, and the words say what runs.
    func testTheBarOnlyMovesForward() {
        var list = phases(Self.recorded, 3, ended: true)
        let afterManifest = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(afterManifest.done, 3)
        list.append(PhaseCost(phase: "height"))
        XCTAssertEqual(SyncProgress(phases: list, dust: true).step, "Asking the server its height")
        XCTAssertEqual(SyncProgress(phases: list, dust: true).done, 3)
        list[list.count - 1].ms = 2
        list.append(PhaseCost(phase: "shielded · scan"))
        let raw = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(raw.done, 3, "the scan again counts once")
        XCTAssertEqual(raw.step, "Scanning for this wallet's coins")
        let shown = raw.notBehind(afterManifest)
        XCTAssertEqual(shown.done, 3)
        list[list.count - 1].ms = 2
        list.append(PhaseCost(phase: "shielded · spends"))
        XCTAssertEqual(SyncProgress(phases: list, dust: true).done, 3)
        list[list.count - 1].ms = 2
        list.append(PhaseCost(phase: "shielded · manifest"))
        XCTAssertEqual(SyncProgress(phases: list, dust: true).notBehind(shown).done, 3)
        list[list.count - 1].ms = 2
        list.append(PhaseCost(phase: "shielded · masks"))
        XCTAssertEqual(SyncProgress(phases: list, dust: true).notBehind(shown).done, 4)
        let behind = SyncProgress(done: 2, total: 18, step: "x")
        XCTAssertEqual(behind.notBehind(shown).done, 3, "never behind an earlier share")
        // Nothing earlier, or another sync's total: as it is.
        XCTAssertEqual(raw.notBehind(nil), raw)
        XCTAssertEqual(raw.notBehind(SyncProgress(done: 5, total: 9, step: "")), raw)
    }

    /// A phase that is not in the list (another request's) counts nothing and is named while it runs.
    func testAPhaseNotInTheList() {
        var list = phases(Self.recorded, 5, ended: true)
        list.append(PhaseCost(phase: "something new"))
        let p = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(p.done, 5)
        XCTAssertEqual(p.step, "something new")
        XCTAssertEqual(SyncProgress(phases: [PhaseCost(phase: "history · manifest")], dust: true).done, 0)
    }

    /// The shielded and the Dust syncs at the same time: their phases interleave; the share counts the ended ones, and
    /// the words name each phase under way, the shielded half's first.
    func testBothHalvesAtTheSameTime() {
        var list = [PhaseCost(phase: "shielded · files"), PhaseCost(phase: "dust · files")]
        var p = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(p.done, 0)
        XCTAssertEqual(p.step, "Reading the commitments file; Reading the Dust files")
        list[1].ms = 4
        list.append(PhaseCost(phase: "dust · scan"))
        p = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(p.done, 1)
        XCTAssertEqual(p.step, "Reading the commitments file; Finding this wallet's Dust")
        list[0].ms = 9
        list[2].ms = 1
        list.append(PhaseCost(phase: "dust · manifest"))
        list.append(PhaseCost(phase: "shielded · scan"))
        p = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(p.done, 3)
        XCTAssertEqual(p.step, "Scanning for this wallet's coins; Asking the server what it holds of the Dust")
        // Every phase of both halves ended, in any order: the whole.
        let all = Self.recorded.reversed().map { name -> PhaseCost in
            var c = PhaseCost(phase: name)
            c.ms = 1
            return c
        }
        XCTAssertEqual(SyncProgress(phases: all, dust: true).fraction, 1)
    }
}
