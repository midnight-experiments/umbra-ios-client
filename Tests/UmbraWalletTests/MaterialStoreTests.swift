// The proving material's store (`MaterialStore`) and the prover with the Rust library's own `prove`, on the Mac.
//
// - `MaterialStoreTests` (no server): the 12 files the Rust library lists, none held in an empty folder, the folder
//   excluded from backups, the material refused with the first file named, a source that is not an address refused.
// - `MaterialStoreLiveTests`, against the stand-in source (`scripts/stand-in-material.mjs` on 127.0.0.1, serving the
//   material; `UMBRA_MATERIAL_STAND_IN` is its address, set by `scripts/test-material.sh`): a full download, checked and
//   recorded, then a second store on the same folder (a second launch) that downloads nothing; a file missing at the
//   source, cut short, shorter, or with another hash, each named and none of it kept, the files before it kept; a file
//   changed on the device after it was downloaded, refused at use, deleted and downloaded again alone.
// - `ProverLiveTests`, with the same stand-in: the material downloaded, then the two synthetic test transactions proved
//   by the Rust library's prover through `Prover`, each proved transaction's hash the SHA-256 of its bytes; with
//   `UMBRA_PROVED_OUT` the proved bytes are written there (`mac-<kind>.proved.bin`) for a verifier outside this
//   package. The test transactions are made-up keys' (public).
//
// The folders are made under the temporary folder and deleted at the end.

import CryptoKit
import Foundation
import PsClient
@testable import UmbraWallet
import XCTest

/// A new empty folder under the temporary folder.
func temporaryFolder(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

final class MaterialStoreTests: XCTestCase {
    func testAnEmptyStoreHoldsNoneOfTheTwelveFiles() throws {
        let folder = try temporaryFolder("material-empty")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try MaterialStore(folder: folder)
        XCTAssertEqual(store.files.count, 12)
        XCTAssertEqual(store.totalSize, 29_947_618)
        XCTAssertEqual(store.files.first?.name, "zswap/10/spend.prover")
        XCTAssertEqual(store.files.last?.name, "bls_midnight_2p15")
        XCTAssertFalse(store.complete)
        XCTAssertTrue(store.states().allSatisfy { !$0.held && $0.origin == nil })
        XCTAssertEqual(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertThrowsError(try store.material()) { error in
            XCTAssertEqual(Prover.reason(error), "the proving material lacks zswap/10/spend.prover: download it first")
        }
        XCTAssertEqual(MaterialStore.defaultSource, "https://srs.midnight.network/")
    }

    func testASourceThatIsNotAnHttpAddressIsRefused() async throws {
        let folder = try temporaryFolder("material-source")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try MaterialStore(folder: folder)
        for source in ["", "srs.midnight.network", "file:///tmp/", "ftp://example.org/"] {
            do {
                try await store.download(from: source)
                XCTFail("\(source) was taken")
            } catch {
                XCTAssertTrue(Prover.reason(error).hasPrefix("the proving material's source is not an http or https address"), "\(error)")
            }
        }
    }
}

/// The stand-in source's address, or a skip.
func materialStandIn() throws -> String {
    guard let address = ProcessInfo.processInfo.environment["UMBRA_MATERIAL_STAND_IN"], !address.isEmpty else {
        throw XCTSkip("UMBRA_MATERIAL_STAND_IN is not set: scripts/test-material.sh runs these against the stand-in source")
    }
    return address
}

/// The stand-in's count of file requests answered, by way.
func standInRequests(_ address: String) async throws -> [String: Int] {
    let (data, _) = try await URLSession.shared.data(from: URL(string: "\(address)/__requests")!)
    return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["files"] as? [String: Int] ?? [:]
}

final class MaterialStoreLiveTests: XCTestCase {
    private var folders: [URL] = []

    override func tearDown() {
        for f in folders { try? FileManager.default.removeItem(at: f) }
    }

    private func store() throws -> MaterialStore {
        let folder = try temporaryFolder("material")
        folders.append(folder)
        return try MaterialStore(folder: folder)
    }

    /// The files under the store's folder, relative, sorted.
    private func filesIn(_ store: MaterialStore) -> [String] {
        let base = store.folder.standardizedFileURL.path
        let walker = FileManager.default.enumerator(at: store.folder, includingPropertiesForKeys: [.isRegularFileKey])
        return (walker?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { String($0.standardizedFileURL.path.dropFirst(base.count + 1)) }.sorted()
    }

    func testAFullDownloadThenASecondLaunchDownloadsNothing() async throws {
        let standIn = try materialStandIn()
        let store = try store()
        final class Progress: @unchecked Sendable {
            let lock = NSLock()
            var seen: [(UInt64, UInt64)] = []
        }
        let progress = Progress()
        let downloaded = try await store.download(from: "\(standIn)/good/") { received, total in
            progress.lock.withLock { progress.seen.append((received, total)) }
        }
        XCTAssertEqual(downloaded, store.files.map(\.name))
        XCTAssertTrue(store.complete)
        for s in store.states() {
            XCTAssertTrue(s.held, s.name)
            XCTAssertEqual(s.origin, "\(standIn)/good/\(s.name)")
        }
        // Every file in place, the record beside them, nothing left under a temporary name.
        XCTAssertEqual(filesIn(store), (store.files.map(\.name) + ["origins.json"]).sorted())
        // The progress only grows, and ends at the total.
        let seen = progress.lock.withLock { progress.seen }
        XCTAssertEqual(seen.last?.0, store.totalSize)
        XCTAssertTrue(zip(seen, seen.dropFirst()).allSatisfy { $0.0 <= $1.0 && $1.1 == store.totalSize })
        // The material the prover takes: 12 files, each checked again by the Rust library.
        XCTAssertEqual(try store.material().names(), store.files.map(\.name).sorted())

        // A second launch: a new store on the same folder downloads nothing.
        let before = try await standInRequests(standIn)
        let again = try MaterialStore(folder: store.folder)
        XCTAssertTrue(again.complete)
        let none = try await again.download(from: "\(standIn)/good/")
        XCTAssertEqual(none, [])
        let after = try await standInRequests(standIn)
        XCTAssertEqual(after, before, "no request at the second launch")
    }

    /// Downloads from `way`, expects an error naming `name` with `words`, then checks that `name` is not held, nothing
    /// is under a temporary name, and the files before it are held; then the good source fetches only what is missing.
    private func refused(way: String, name: String, words: String) async throws {
        let standIn = try materialStandIn()
        let store = try store()
        do {
            try await store.download(from: "\(standIn)/\(way)/")
            XCTFail("the download from /\(way)/ was taken")
        } catch {
            let reason = Prover.reason(error)
            XCTAssertTrue(reason.contains(name) && reason.contains(words), reason)
        }
        let states = store.states()
        let at = try XCTUnwrap(states.firstIndex { $0.name == name })
        XCTAssertFalse(states[at].held)
        XCTAssertTrue(states[..<at].allSatisfy(\.held), "the files before it are kept")
        XCTAssertTrue(states[(at + 1)...].allSatisfy { !$0.held }, "nothing after it was fetched")
        XCTAssertFalse(filesIn(store).contains { $0.hasSuffix(".download") })
        XCTAssertFalse(filesIn(store).contains(name), "nothing of it was kept")
        XCTAssertThrowsError(try store.material())
        let fetched = try await store.download(from: "\(standIn)/good/")
        XCTAssertEqual(fetched, states[at...].map(\.name))
        XCTAssertTrue(store.complete)
    }

    func testAFileMissingAtTheSourceIsNamed() async throws {
        try await refused(way: "missing", name: "dust/10/spend.prover", words: "HTTP 404")
    }

    func testAFileCutShortIsNamed() async throws {
        try await refused(way: "cut", name: "zswap/10/output.prover", words: "cut short")
    }

    func testAShorterFileIsNamed() async throws {
        try await refused(way: "short", name: "zswap/10/output.prover", words: "came as 2865091 bytes, not the 5730182")
    }

    func testAFileWithAnotherHashIsNamed() async throws {
        try await refused(way: "other", name: "bls_midnight_2p13", words: "SHA-256 differs")
    }

    func testAFileChangedOnTheDeviceIsRefusedAtUseAndDownloadedAgain() async throws {
        let standIn = try materialStandIn()
        let store = try store()
        try await store.download(from: "\(standIn)/good/")
        let file = store.folder.appendingPathComponent("dust/10/spend.verifier")
        var bytes = try Data(contentsOf: file)
        bytes[10] ^= 0x01
        try bytes.write(to: file)
        XCTAssertThrowsError(try store.material()) { error in
            XCTAssertEqual(Prover.reason(error),
                           "dust/10/spend.verifier on this device is not the file the ledger expects (its SHA-256 differs): it was deleted, download it again")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(store.states().filter { !$0.held }.map(\.name), ["dust/10/spend.verifier"])
        let fetched = try await store.download(from: "\(standIn)/good")
        XCTAssertEqual(fetched, ["dust/10/spend.verifier"])
        XCTAssertEqual(try store.material().names().count, 12)
    }
}

final class ProverLiveTests: XCTestCase {
    func testTheTestTransactionsProvedByTheRustLibrarysProver() async throws {
        let standIn = try materialStandIn()
        let folder = try temporaryFolder("material-prover")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try MaterialStore(folder: folder)
        try await store.download(from: "\(standIn)/good/")
        let material = try store.material()
        let prover = Prover(prove: { unproven, threads in try prove(unproven: unproven, material: material, threads: threads) })
        let out = ProcessInfo.processInfo.environment["UMBRA_PROVED_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        for (kind, label) in TestTransaction.kinds {
            let transaction = try TestTransaction(kind)
            let r = try awaited(await prover.ended(prover.submit(transaction, label: label, threads: 4).id))
            XCTAssertEqual(r.state, .done, r.error ?? "")
            let proved = try XCTUnwrap(r.proved)
            XCTAssertEqual(r.hash, SHA256.hash(data: proved).map { String(format: "%02x", $0) }.joined())
            XCTAssertThrowsError(try transaction.withTransaction { _ in () }, "cleared once proved")
            print("PROVED \(kind): \(proved.count) bytes in \(String(format: "%.2f", r.seconds ?? 0)) s with \(r.threads) threads, "
                + "peak \((r.peakFootprint ?? 0) >> 20) MiB, hash \(r.hash ?? "")")
            if let out { try proved.write(to: out.appendingPathComponent("mac-\(kind).proved.bin")) }
        }
    }
}
