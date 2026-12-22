// A sync, an update and a scan cancelled while they run (the app's Logout, plan 00067 task 7.0.16), and the store a
// Logout closes (`ClosableStorage`). The sync and the update run against the stand-in `mod-shielded` of `TopicTests` (no
// Dust half), through a transport that holds the reads a test names until the task is cancelled, as URLSession's request
// ends when its task is: a sync cancelled in the middle of a file's read throws `CancellationError`, leaves the store and
// the wallet as they were, and keeps no report; one cancelled while it waits for a height the server has not reached
// (`409 height-ahead`) ends at once; the CPU scan stops at the end of the piece each thread is on. Needs no server.

import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

/// A transport in front of another that holds every request `holds` names until the task that sent it is cancelled,
/// then throws `URLError.cancelled`, as URLSession does when the task of a request is cancelled.
final class HoldingTransport: HTTPTransport, @unchecked Sendable {
    let inner: HTTPTransport
    private let lock = NSLock()
    private var holdsNow: (HTTPRequest) -> Bool
    private var waitingNow = 0
    private var cancelledNow = 0

    init(_ inner: HTTPTransport, holds: @escaping (HTTPRequest) -> Bool) {
        self.inner = inner
        holdsNow = holds
    }

    /// Requests held now, and held then cancelled so far.
    var waiting: Int { lock.withLock { waitingNow } }
    var cancelled: Int { lock.withLock { cancelledNow } }

    /// Holds nothing from now on.
    func release() { lock.withLock { holdsNow = { _ in false } } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if lock.withLock({ holdsNow(request) }) {
            lock.withLock { waitingNow += 1 }
            defer { lock.withLock { waitingNow -= 1 } }
            do {
                try await Task.sleep(nanoseconds: 120_000_000_000)
            } catch {
                lock.withLock { cancelledNow += 1 }
                throw URLError(.cancelled)
            }
        }
        return try await inner.send(request)
    }
}

final class CancelTests: XCTestCase {
    /// The BIP-39 test phrase's wallet (its scan finds nothing on the stand-in) as a sync at height `h` left it, saved to
    /// `storage`: no Dust half, the files of `h`, scanned, its manifest.
    func wallet(_ module: StandInShielded, at h: Int, transport: HTTPTransport, storage: Storage, heightAheadSeconds: Double = 0.02) throws -> Wallet {
        var options = WalletOptions()
        options.dust = false
        options.sync.expectedGenesis = StandInShielded.genesis
        options.sync.heightAheadSeconds = heightAheadSeconds
        let wallet = try Wallet.withKeys(server: "http://stand-in", keys: try keysFromSecret(followPhrase), options: options, storage: storage,
                                         transport: transport, scanner: CoreScanner(threads: 2))
        let w = wallet.shielded
        w.state.genesis = StandInShielded.genesis
        w.state.manifest = module.manifest(at: h)
        w.commitments = module.file("commitments", at: h)
        w.nullifiers = module.file("nullifiers", at: h)
        w.state.scanned = w.commitmentsHeld
        w.state.filesHeight = h
        wallet.see(h)
        try wallet.saveFiles()
        return wallet
    }

    /// Every key of a store in memory and its bytes.
    func contents(_ storage: MemoryStorage) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for key in try storage.keys(prefix: "") { out[key] = try storage.read(key) }
        return out
    }

    /// Waits until `condition` holds, at most `seconds`.
    func waitUntil(_ seconds: Double = 10, _ condition: @escaping () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end { throw WalletError("waited \(seconds) s") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// A sync cancelled while the nullifiers file's read is held (the commitments file's tail read beside it): it throws
    /// `CancellationError` within a second, the store holds what it held before byte for byte, the wallet's files and
    /// height are as before, and no report is kept or saved. The next update reads from there.
    func testASyncCancelledInTheMiddleOfAFileLeavesTheStoreAndKeepsNoReport() async throws {
        let module = try StandInShielded(height: 5)
        let holding = HoldingTransport(module.transport) { $0.url.path.hasSuffix("/file/nullifiers") && $0.url.path.contains("/5/") }
        let storage = MemoryStorage()
        let wallet = try self.wallet(module, at: 2, transport: holding, storage: storage)
        let before = try contents(storage)
        XCTAssertFalse(before.isEmpty, "the files of height 2 stored")

        let sync = Task { try await wallet.sync() }
        try await waitUntil { holding.waiting == 1 }
        let started = Date()
        sync.cancel()
        let result = await sync.result
        let took = Date().timeIntervalSince(started)
        XCTAssertLessThan(took, 1, "ended at once")
        switch result {
        case let .success(report): XCTFail("a report, not a cancellation: \(report.error ?? "passed")")
        case let .failure(error): XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(holding.cancelled, 1)
        XCTAssertEqual(try contents(storage), before, "the store as it was, byte for byte")
        XCTAssertEqual(wallet.reports, [], "no report kept")
        XCTAssertNil(wallet.lastFullSync)
        XCTAssertNil(wallet.lastIncrementalSync)
        XCTAssertNil(try storage.read(wallet.reportsKey), "no report saved")
        XCTAssertEqual(wallet.shielded.commitments, module.file("commitments", at: 2), "the files in memory as before")
        XCTAssertEqual(wallet.shielded.nullifiers, module.file("nullifiers", at: 2))
        XCTAssertEqual(wallet.shielded.state.filesHeight, 2)

        // Nothing held: an update reads every file's tail from what the wallet held at 2.
        holding.release()
        let from = module.count
        let outcome = await wallet.update(readFiles: true)
        XCTAssertNil(wallet.lastUpdate?.error)
        XCTAssertEqual(outcome.shielded, 6 + 6, "commitment entries 5 to 10 and nullifier entries 4 to 9, as from height 2")
        XCTAssertTrue(module.lines(from: from).contains("shielded/5/file/nullifiers bytes=28- 206"), module.lines(from: from).joined(separator: "\n"))
        XCTAssertEqual(wallet.shielded.state.filesHeight, 5)
    }

    /// An update cancelled while a file's read is held keeps no report (not even in memory) and leaves the store as it
    /// was.
    func testAnUpdateCancelledKeepsNoReport() async throws {
        let module = try StandInShielded(height: 5)
        let holding = HoldingTransport(module.transport) { $0.url.path.hasSuffix("/file/commitments") && $0.url.path.contains("/5/") }
        let storage = MemoryStorage()
        let wallet = try self.wallet(module, at: 2, transport: holding, storage: storage)
        let before = try contents(storage)
        let update = Task { await wallet.update(readFiles: true) }
        try await waitUntil { holding.waiting == 1 }
        update.cancel()
        let outcome = await update.value
        XCTAssertEqual(outcome.shielded, 0)
        XCTAssertFalse(outcome.privateRead)
        XCTAssertNil(wallet.lastUpdate)
        XCTAssertEqual(wallet.reports, [])
        XCTAssertEqual(try contents(storage), before)
        XCTAssertEqual(wallet.shielded.state.filesHeight, 2)
    }

    /// A sync cancelled while its read of the ledger parameters is held, a transfer recorded whose limit has passed: the
    /// sync is not dated, and the transfer's record and its coin's mark are as they were, in memory and in the store; what
    /// the passes before the parameter read saved stays (spec 00105, B5).
    func testASyncCancelledDuringItsParameterReadNeitherDatesNorSettles() async throws {
        let module = try StandInShielded(height: 5)
        let holding = HoldingTransport(ShieldedWithTables(module)) { $0.url.path == "/chain/parameters" }
        let storage = MemoryStorage()
        let wallet = try self.wallet(module, at: 2, transport: holding, storage: storage)
        let zeros = String(repeating: "00", count: 32)
        wallet.shielded.state.coins = [WalletCoin(position: 0, commitment: zeros, nonce: zeros, type: zeros, value: "1",
                                                  nullifier: String(repeating: "ee", count: 32), foundAt: 2, spentEntries: [], spend: nil,
                                                  cleanReads: [], pathHeight: nil, sentIn: nil)]
        try wallet.record(SentTransfer(hash: "aa", at: "2025-01-01T00:00:00.000Z", type: zeros, amount: "1", to: "someone", fee: "0", feeChains: nil,
                                       goodUntil: "2025-01-01T00:10:00.000Z", status: .submitted, positions: [0], change: nil))
        try wallet.markSent("aa", positions: [0], chains: [])

        let sync = Task { try await wallet.sync() }
        try await waitUntil { holding.waiting == 1 }
        sync.cancel()
        let result = await sync.result
        if case let .success(report) = result { XCTFail("a report, not a cancellation: \(report.error ?? "passed")") }
        if case let .failure(error) = result { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(holding.cancelled, 1)
        XCTAssertNil(wallet.syncedAt, "not dated")
        XCTAssertEqual(wallet.transfers.map(\.hash), ["aa"], "the record kept")
        XCTAssertNil(wallet.transfers.first?.settled, "not settled")
        XCTAssertEqual(wallet.shielded.state.coins.first?.sentIn, "aa", "the mark kept")
        let reopened = try Wallet.withKeys(server: "http://stand-in", keys: wallet.keys, storage: storage, transport: module.transport)
        XCTAssertEqual(reopened.transfers.map(\.hash), ["aa"])
        XCTAssertNil(reopened.transfers.first?.settled)
        XCTAssertEqual(reopened.shielded.state.coins.first?.sentIn, "aa")
        XCTAssertEqual(reopened.shielded.state.filesHeight, 5, "the passes' save stays")
        XCTAssertEqual(reopened.shielded.state.manifest?.height, 5)
    }

    /// A sync whose every read is answered `409 height-ahead` waits before it asks again (30 s here, from the first
    /// wait's length); cancelled during that wait, it ends at once with `CancellationError`, the store as it was.
    func testASyncCancelledInA409WaitEndsAtOnce() async throws {
        let module = try StandInShielded(height: 5)
        module.published = 1
        let storage = MemoryStorage()
        let wallet = try self.wallet(module, at: 2, transport: module.transport, storage: storage, heightAheadSeconds: 30)
        let before = try contents(storage)
        let sync = Task { try await wallet.sync() }
        try await waitUntil { module.lines().contains { $0.hasSuffix(" 409") } }
        // In the wait now (the first is 30 s).
        try await Task.sleep(nanoseconds: 200_000_000)
        let started = Date()
        sync.cancel()
        let result = await sync.result
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "ended at once")
        if case let .success(report) = result { XCTFail("a report, not a cancellation: \(report.error ?? "passed")") }
        if case let .failure(error) = result { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(try contents(storage), before)
        XCTAssertEqual(wallet.reports, [])
    }

    /// The CPU scan on one thread, cancelled after its first piece: it ends with `CancellationError` once the piece under
    /// way ends, the other pieces never scanned.
    func testTheCPUScanStopsAtTheNextPiece() async throws {
        let vector = try vectorJSON("commitments-file/fixture-chain.json")
        let file = try hexBytes((vector["heights"]?.array ?? []).last?["file"])
        let pieces = 12
        let count = pieces * CoreScanner.pieceEntries * commitmentEntryBytes
        var entries = [UInt8](repeating: 0, count: count)
        var at = 0
        while at < count {
            let n = Swift.min(file.count, count - at)
            entries.replaceSubrange(at..<(at + n), with: file[0..<n])
            at += n
        }
        let all = entries
        let keys = try keysFromSecret(followPhrase)
        let scanner = CoreScanner(threads: 1)
        let done = Progress()
        let scan = Task { try await scanner.scan(all[...], keys: keys) { scanned, _ in done.set(scanned) } }
        try await waitUntil(60) { done.value > 0 }
        scan.cancel()
        let result = await scan.result
        if case .success = result { XCTFail("the scan ended with its matches, not a cancellation") }
        if case let .failure(error) = result { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThanOrEqual(done.value, 3 * CoreScanner.pieceEntries, "the pieces under way when it was cancelled, no more")
        XCTAssertLessThan(done.value, pieces * CoreScanner.pieceEntries)
        // Cancelled before it starts: no piece at all.
        let early = Task { () async throws -> [Int] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await scanner.scan(all[...], keys: keys, progress: nil)
        }
        do {
            _ = try await early.value
            XCTFail("a scan whose task was cancelled ran")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// A closed store refuses every call; `close` waits for a write under way, which lands; nothing after it does.
    func testAClosedStoreRefusesEveryCallAfterTheWritesUnderWay() async throws {
        final class SlowStorage: Storage, @unchecked Sendable {
            let base = MemoryStorage()
            func read(_ key: String) throws -> Data? { try base.read(key) }
            func write(_ key: String, _ value: Data) throws {
                Thread.sleep(forTimeInterval: 0.3)
                try base.write(key, value)
            }
            func delete(_ key: String) throws { try base.delete(key) }
            func keys(prefix: String) throws -> [String] { try base.keys(prefix: prefix) }
        }
        let slow = SlowStorage()
        let store = ClosableStorage(base: slow)
        try store.write("wallet/a/first", Data([1]))
        XCTAssertEqual(try store.read("wallet/a/first"), Data([1]))
        let writing = Thread { try? store.write("wallet/a/under-way", Data([2])) }
        writing.start()
        try await Task.sleep(nanoseconds: 100_000_000)
        store.close()
        XCTAssertEqual(try slow.base.read("wallet/a/under-way"), Data([2]), "close returned after the write under way")
        XCTAssertTrue(store.isClosed)
        XCTAssertThrowsError(try store.write("wallet/a/after", Data([3]))) { XCTAssertTrue($0 is StorageClosed) }
        XCTAssertThrowsError(try store.delete("wallet/a/first")) { XCTAssertTrue($0 is StorageClosed) }
        XCTAssertThrowsError(try store.read("wallet/a/first")) { XCTAssertTrue($0 is StorageClosed) }
        XCTAssertThrowsError(try store.keys(prefix: "wallet/")) { XCTAssertTrue($0 is StorageClosed) }
        XCTAssertEqual(try slow.base.keys(prefix: ""), ["wallet/a/first", "wallet/a/under-way"])
    }
}

/// A count shared with the scan's threads.
private final class Progress: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func set(_ v: Int) { lock.withLock { n = Swift.max(n, v) } }
}
