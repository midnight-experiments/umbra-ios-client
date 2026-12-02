// The first sync's progress (`SyncProgress`) over recorded lists of phases: the phases of wallet A's first sync in the
// order of plan 00072 (the files by their tails, the scan, then the manifest; names only, the order the meter started
// them, the first sync's genesis manifest and the files brought to the manifest's counts left out as they keep another
// phase's place), and the same sync without its Dust half, as a wallet opened from a Zswap seed runs it. Needs no
// server.
@testable import UmbraWallet
import XCTest

final class SyncProgressTests: XCTestCase {
    /// Wallet A's first sync, phase by phase.
    static let recorded = [
        "shielded · files", "shielded · scan", "shielded · manifest", "shielded · masks", "shielded · read coins",
        "shielded · spends", "shielded · paths", "shielded · save", "dust · files", "dust · scan", "dust · manifest",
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
        for name in Self.recorded + ["shielded · date map", "dust · date map", "shielded · genesis", "dust · genesis", "shielded · files to the manifest",
                                     "dust · files to the manifest"] {
            let words = SyncProgress.words(name)
            XCTAssertFalse(words.contains("·"), words)
            XCTAssertEqual(words.first?.isUppercase, true, words)
        }
    }

    /// The genesis manifest and the date map, read before the files at a first sync with a start date, take the files'
    /// place: not done yet.
    func testTheGenesisAndTheDateMapTakeTheFilesPlace() {
        var withMap = [PhaseCost(phase: "shielded · genesis")]
        XCTAssertEqual(SyncProgress(phases: withMap, dust: true).done, 0)
        XCTAssertEqual(SyncProgress(phases: withMap, dust: true).step, "Asking the server which chain it serves")
        withMap[0].ms = 3
        withMap.append(PhaseCost(phase: "shielded · date map"))
        let p = SyncProgress(phases: withMap, dust: true)
        XCTAssertEqual(p.done, 0)
        XCTAssertEqual(p.step, "Finding where the start date begins")
        withMap[1].ms = 3
        withMap.append(PhaseCost(phase: "shielded · files"))
        XCTAssertEqual(SyncProgress(phases: withMap, dust: true).done, 0)
    }

    /// After the manifest, the files brought to its counts and the scan of what they brought (earlier places): the share
    /// does not go back, and the words say what runs.
    func testTheBarOnlyMovesForward() {
        var list = phases(Self.recorded, 3, ended: true)
        let afterManifest = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(afterManifest.done, 3)
        list.append(PhaseCost(phase: "shielded · files to the manifest"))
        XCTAssertEqual(SyncProgress(phases: list, dust: true).step, "Reading the files to the server's height")
        list[list.count - 1].ms = 2
        list.append(PhaseCost(phase: "shielded · scan"))
        let raw = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(raw.done, 1)
        let shown = raw.notBehind(afterManifest)
        XCTAssertEqual(shown.done, 3)
        XCTAssertEqual(shown.step, "Scanning for this wallet's coins")
        // A later place moves it on.
        list[list.count - 1].ms = 2
        list.append(PhaseCost(phase: "shielded · masks"))
        XCTAssertEqual(SyncProgress(phases: list, dust: true).notBehind(shown).done, 3)
        XCTAssertEqual(SyncProgress(phases: list, dust: true).done, 3)
        list[list.count - 1].ms = 2
        list.append(PhaseCost(phase: "shielded · read coins"))
        XCTAssertEqual(SyncProgress(phases: list, dust: true).notBehind(shown).done, 4)
        // Nothing earlier, or another sync's total: as it is.
        XCTAssertEqual(raw.notBehind(nil), raw)
        XCTAssertEqual(raw.notBehind(SyncProgress(done: 5, total: 9, step: "")), raw)
    }

    /// A phase that is not in the list (another request's) keeps the place of the last known phase before it.
    func testAPhaseNotInTheList() {
        var list = phases(Self.recorded, 5, ended: true)
        list.append(PhaseCost(phase: "something new"))
        let p = SyncProgress(phases: list, dust: true)
        XCTAssertEqual(p.done, 4)
        XCTAssertEqual(p.step, "something new")
        XCTAssertEqual(SyncProgress(phases: [PhaseCost(phase: "history · manifest")], dust: true).done, 0)
    }
}
