// The prover's requests (`Prover`) with a stand-in proving function and a stand-in system, on the Mac: an identifier
// and the states each request goes through; an error carrying the Rust library's reason and never another error's text;
// a cancellation while proving (the result discarded, the next request proved) and while waiting (never proved); one
// request at a time, in order; the refusal when iOS reports too little room, and no refusal when it reports none; the
// background time asked for and given back once a proof, and not again when iOS ended it; the transaction cleared
// whatever the outcome; the threads.
// Also the two bundled test transactions (phase 1's, by their SHA-256) and the hash binding.
//
// No proof is made here: `MaterialStoreTests.swift`'s `ProverLiveTests` proves with the Rust library's prover.

import CryptoKit
import Foundation
import PsClient
@testable import UmbraWallet
import XCTest

/// `XCTUnwrap` of a value an `await` gave (an autoclosure cannot await).
func awaited<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}

/// A transaction that records what the prover did with it.
final class HeldTransaction: UnprovedTransaction, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data
    private(set) var clears = 0

    init(_ bytes: Data = Data([1, 2, 3, 4])) { self.bytes = bytes }

    func withTransaction<T>(_ body: (Data) throws -> T) throws -> T {
        try lock.withLock {
            if bytes.isEmpty { throw WalletError("the unproved transaction was cleared") }
            return try body(bytes)
        }
    }

    func clear() {
        lock.withLock {
            bytes = Data()
            clears += 1
        }
    }

    var held: Bool { lock.withLock { !bytes.isEmpty } }
}

/// What the stand-in system was asked.
final class SystemLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

/// The states a request went through, as `onChange` told them.
final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [UUID: [ProvingState]] = [:]
    private var waiting: [(UUID, ProvingState, XCTestExpectation)] = []

    func add(_ r: ProvingRequest) {
        let fulfilled: [XCTestExpectation] = lock.withLock {
            if states[r.id]?.last != r.state { states[r.id, default: []].append(r.state) }
            let hit = waiting.filter { $0.0 == r.id && $0.1 == r.state }.map(\.2)
            waiting.removeAll { $0.0 == r.id && $0.1 == r.state }
            return hit
        }
        fulfilled.forEach { $0.fulfill() }
    }

    func of(_ id: UUID) -> [ProvingState] { lock.withLock { states[id] ?? [] } }

    /// An expectation fulfilled when `id` reaches `state` (at once when it has already).
    func expect(_ id: UUID, _ state: ProvingState, _ test: XCTestCase) -> XCTestExpectation {
        let e = test.expectation(description: "\(id) \(state)")
        let now: Bool = lock.withLock {
            if states[id]?.contains(state) == true { return true }
            waiting.append((id, state, e))
            return false
        }
        if now { e.fulfill() }
        return e
    }
}

final class ProverTests: XCTestCase {
    private func system(room: UInt64? = nil, log: SystemLog = SystemLog()) -> ProverSystem {
        ProverSystem(availableMemory: { room }, footprint: { 100 << 20 },
                     beginBackground: { name, _ in log.add("begin \(name)"); return 7 },
                     endBackground: { token in log.add("end \(token)") })
    }

    /// A proving function that waits for `gate` (when given) and reverses the bytes.
    private func stand(_ gate: DispatchSemaphore? = nil, calls: SystemLog = SystemLog()) -> Prover.ProveFunction {
        { bytes, threads in
            calls.add("prove \(bytes.count) bytes, \(threads) threads")
            gate?.wait()
            return Data(bytes.reversed())
        }
    }

    func testARequestHasAnIdentifierAndGoesFromWaitingToDone() async throws {
        let log = SystemLog(), calls = SystemLog(), states = StateLog()
        let prover = Prover(prove: stand(calls: calls), hash: { "hash of \($0.count) bytes" }, system: system(log: log), onChange: { states.add($0) })
        let transaction = HeldTransaction()
        let made = prover.submit(transaction, label: "a test", threads: 3)
        XCTAssertEqual(made.state, .waiting)
        XCTAssertEqual(made.label, "a test")
        let ended = try awaited(await prover.ended(made.id))
        XCTAssertEqual(ended.id, made.id)
        XCTAssertEqual(ended.state, .done)
        XCTAssertEqual(states.of(made.id), [.waiting, .proving, .done])
        XCTAssertEqual(ended.proved, Data([4, 3, 2, 1]))
        XCTAssertEqual(ended.hash, "hash of 4 bytes")
        XCTAssertEqual(ended.threads, 3)
        XCTAssertNotNil(ended.seconds)
        XCTAssertEqual(ended.peakFootprint, 100 << 20)
        XCTAssertNil(ended.error)
        XCTAssertEqual(calls.all, ["prove 4 bytes, 3 threads"])
        // The background time asked for once, and given back.
        XCTAssertEqual(log.all, ["begin proof", "end 7"])
        // The unproved transaction is cleared once the request ends.
        XCTAssertFalse(transaction.held)
        XCTAssertEqual(prover.request(made.id)?.state, .done)
        let other = UUID()
        let none = await prover.ended(other)
        XCTAssertNil(none)
    }

    func testAnErrorCarriesTheLibrarysReasonAndNeverAnotherErrorsText() async throws {
        let log = SystemLog()
        let refusing = Prover(prove: { _, _ in throw PsError.Failed(reason: "the proving material lacks dust/10/spend.prover") },
                              hash: { _ in "" }, system: system(log: log))
        let t1 = HeldTransaction()
        let r1 = try awaited(await refusing.ended(refusing.submit(t1, label: "x").id))
        XCTAssertEqual(r1.state, .failed)
        XCTAssertEqual(r1.error, "the proving material lacks dust/10/spend.prover")
        XCTAssertNil(r1.proved)
        XCTAssertFalse(t1.held)

        let secret = "witness 0123456789abcdef"
        let leaking = Prover(prove: { _, _ in throw NSError(domain: "prover", code: 1, userInfo: [NSLocalizedDescriptionKey: secret]) },
                             hash: { _ in "" }, system: system(log: log))
        let t2 = HeldTransaction()
        let r2 = try awaited(await leaking.ended(leaking.submit(t2, label: "x").id))
        XCTAssertEqual(r2.state, .failed)
        XCTAssertFalse(r2.error?.contains("0123456789") ?? true, r2.error ?? "")
        XCTAssertEqual(r2.error, "the prover failed (its own error is not shown, as it may hold the transaction's secrets)")
        XCTAssertFalse(t2.held)
        // The background time is given back after a failure too.
        XCTAssertEqual(log.all, ["begin proof", "end 7", "begin proof", "end 7"])

        // A transaction already cleared: the holder's own words.
        let cleared = HeldTransaction()
        cleared.clear()
        let ok = Prover(prove: stand(), hash: { _ in "" }, system: system())
        let r3 = try awaited(await ok.ended(ok.submit(cleared, label: "x").id))
        XCTAssertEqual(r3.error, "the unproved transaction was cleared")

        // A hash that cannot be read is a failure, not a result.
        let noHash = Prover(prove: stand(), hash: { _ in throw PsError.Failed(reason: "the bytes are not a proved, signed and bound transaction") },
                            system: system())
        let r4 = try awaited(await noHash.ended(noHash.submit(HeldTransaction(), label: "x").id))
        XCTAssertEqual(r4.state, .failed)
        XCTAssertEqual(r4.error, "the bytes are not a proved, signed and bound transaction")
        XCTAssertNil(r4.proved)
    }

    func testACancelledProofIsDiscardedWhenItEndsAndTheNextRequestIsProved() async throws {
        let gate = DispatchSemaphore(value: 0), calls = SystemLog(), states = StateLog()
        let prover = Prover(prove: stand(gate, calls: calls), hash: { _ in "h" }, system: system(), onChange: { states.add($0) })
        let first = HeldTransaction()
        let a = prover.submit(first, label: "first")
        await fulfillment(of: [states.expect(a.id, .proving, self)], timeout: 5)
        prover.cancel(a.id)
        let cancelling = try XCTUnwrap(prover.request(a.id))
        XCTAssertEqual(cancelling.state, .proving, "a proof under way cannot be stopped")
        XCTAssertTrue(cancelling.cancelling)
        gate.signal()
        let ended = try awaited(await prover.ended(a.id))
        XCTAssertEqual(ended.state, .cancelled)
        XCTAssertNil(ended.proved)
        XCTAssertNil(ended.hash)
        XCTAssertEqual(states.of(a.id), [.waiting, .proving, .cancelled])
        XCTAssertFalse(first.held)
        // Cancelling again, or a request that ended, changes nothing.
        prover.cancel(a.id)
        XCTAssertEqual(prover.request(a.id)?.state, .cancelled)

        gate.signal()
        let b = try awaited(await prover.ended(prover.submit(HeldTransaction(), label: "next").id))
        XCTAssertEqual(b.state, .done)
        XCTAssertEqual(b.proved, Data([4, 3, 2, 1]))
        XCTAssertEqual(calls.all.count, 2)
    }

    func testARequestCancelledWhileWaitingIsNeverProved() async throws {
        let gate = DispatchSemaphore(value: 0), calls = SystemLog(), states = StateLog()
        let prover = Prover(prove: stand(gate, calls: calls), hash: { _ in "h" }, system: system(), onChange: { states.add($0) })
        let a = prover.submit(HeldTransaction(), label: "first")
        await fulfillment(of: [states.expect(a.id, .proving, self)], timeout: 5)
        let second = HeldTransaction()
        let b = prover.submit(second, label: "second")
        XCTAssertEqual(prover.request(b.id)?.state, .waiting)
        prover.cancel(b.id)
        XCTAssertEqual(prover.request(b.id)?.state, .cancelled)
        XCTAssertFalse(second.held, "cleared at once")
        gate.signal()
        let first = await prover.ended(a.id)
        XCTAssertEqual(first?.state, .done)
        let cancelled = await prover.ended(b.id)
        XCTAssertEqual(cancelled?.state, .cancelled)
        XCTAssertEqual(states.of(b.id), [.waiting, .cancelled])
        XCTAssertEqual(calls.all.count, 1, "only the first was proved")
    }

    /// A Logout forgets every request (spec 00105, E2): the ended one and its proved bytes, the waiting one never proved,
    /// the one proving dropped when its proof ends, its result discarded, and its late end adds nothing.
    func testForgetDropsEveryRequestAndALateEndAddsNothing() async throws {
        let gate = DispatchSemaphore(value: 0), calls = SystemLog(), states = StateLog()
        let prover = Prover(prove: stand(gate, calls: calls), hash: { _ in "h" }, system: system(), onChange: { states.add($0) })
        gate.signal()
        let done = try awaited(await prover.ended(prover.submit(HeldTransaction(), label: "ended").id))
        XCTAssertEqual(done.state, .done)
        let proving = prover.submit(HeldTransaction(), label: "proving")
        await fulfillment(of: [states.expect(proving.id, .proving, self)], timeout: 5)
        let second = HeldTransaction()
        let waiting = prover.submit(second, label: "waiting")
        // Waiting for the proof under way since before the Logout, as a Send sheet does.
        let late = Task { await prover.ended(proving.id) }
        try await Task.sleep(nanoseconds: 100_000_000)
        prover.forget()
        XCTAssertNil(prover.request(done.id))
        XCTAssertNil(prover.request(proving.id))
        XCTAssertNil(prover.request(waiting.id))
        XCTAssertFalse(second.held, "the waiting one cleared at once")
        let cancelled = await within(5) { await prover.ended(waiting.id) }
        XCTAssertNil(try cancelled.get(), "forgotten")
        // The proof under way ends: discarded, told to whoever waited as cancelled, and not held again.
        gate.signal()
        let lateEnd = try awaited(try await within(5) { await late.value }.get())
        XCTAssertEqual(lateEnd.state, .cancelled)
        XCTAssertNil(lateEnd.proved)
        XCTAssertNil(lateEnd.hash)
        XCTAssertNil(prover.request(proving.id))
        XCTAssertEqual(calls.all.count, 2, "the waiting one was never proved")
        // The prover goes on: a new request is proved.
        gate.signal()
        let nextID = prover.submit(HeldTransaction(), label: "next").id
        let next = try awaited(try await within(5) { await prover.ended(nextID) }.get())
        XCTAssertEqual(next.state, .done)
    }

    func testOneRequestAtATimeInTheOrderMade() async throws {
        final class Count: @unchecked Sendable {
            let lock = NSLock()
            var now = 0, most = 0
            var order: [UInt8] = []
        }
        let count = Count()
        let prover = Prover(prove: { bytes, _ in
            count.lock.withLock {
                count.now += 1
                count.most = max(count.most, count.now)
                count.order.append(bytes[0])
            }
            Thread.sleep(forTimeInterval: 0.15)
            count.lock.withLock { count.now -= 1 }
            return bytes
        }, hash: { _ in "h" }, system: system())
        let made = (1...3).map { prover.submit(HeldTransaction(Data([UInt8($0)])), label: "\($0)") }
        // While the first proves, the others wait.
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(prover.request(made[1].id)?.state, .waiting)
        XCTAssertEqual(prover.request(made[2].id)?.state, .waiting)
        for r in made {
            let ended = await prover.ended(r.id)
            XCTAssertEqual(ended?.state, .done)
        }
        XCTAssertEqual(count.most, 1)
        XCTAssertEqual(count.order, [1, 2, 3])
    }

    func testTooLittleRoomIsRefusedBeforeAnythingIsProved() async throws {
        let log = SystemLog(), calls = SystemLog()
        let prover = Prover(prove: stand(calls: calls), hash: { _ in "h" }, system: system(room: 400 << 20, log: log))
        let transaction = HeldTransaction()
        let r = try awaited(await prover.ended(prover.submit(transaction, label: "x").id))
        XCTAssertEqual(r.state, .failed)
        XCTAssertEqual(r.availableMemory, 400 << 20)
        XCTAssertEqual(r.error, "iOS leaves this app 400 MiB of memory and a proof needs about 570 MiB: nothing was proved. "
            + "Close other apps and try again.")
        XCTAssertTrue(calls.all.isEmpty)
        XCTAssertTrue(log.all.isEmpty, "no background time asked for")
        XCTAssertFalse(transaction.held)

        // Room enough, or none reported (a simulator reports 0): proved.
        for room in [UInt64(600 << 20), nil] {
            let p = Prover(prove: stand(), hash: { _ in "h" }, system: system(room: room))
            let done = try awaited(await p.ended(p.submit(HeldTransaction(), label: "x").id))
            XCTAssertEqual(done.state, .done)
            XCTAssertEqual(done.availableMemory, room)
        }
        XCTAssertEqual(Prover.neededMemory, 570 << 20)
    }

    func testTheThreadCount() async throws {
        XCTAssertGreaterThanOrEqual(Prover.defaultThreads, 1)
        XCTAssertLessThanOrEqual(Prover.defaultThreads, 8)
        XCTAssertEqual(Prover.defaultThreads, min(ProcessInfo.processInfo.activeProcessorCount, 8))
        let calls = SystemLog()
        let prover = Prover(prove: stand(calls: calls), hash: { _ in "h" }, system: system())
        for threads in [1, 6, 0, 10_000] {
            _ = await prover.ended(prover.submit(HeldTransaction(), label: "x", threads: threads).id)
        }
        XCTAssertEqual(calls.all, ["prove 4 bytes, 1 threads", "prove 4 bytes, 6 threads", "prove 4 bytes, 1 threads",
                                   "prove 4 bytes, \(Prover.maxThreads) threads"])
    }

    func testTheBackgroundTimeIsNotGivenBackAgainWhenIOSEndedIt() async throws {
        let log = SystemLog()
        let gate = DispatchSemaphore(value: 0)
        final class Expiry: @unchecked Sendable { var call: (@Sendable () -> Void)? }
        let expiry = Expiry()
        let sys = ProverSystem(availableMemory: { nil }, footprint: { nil },
                               beginBackground: { _, expired in expiry.call = expired; log.add("begin"); return 9 },
                               endBackground: { log.add("end \($0)") })
        let states = StateLog()
        let prover = Prover(prove: stand(gate), hash: { _ in "h" }, system: sys, onChange: { states.add($0) })
        let r = prover.submit(HeldTransaction(), label: "x")
        await fulfillment(of: [states.expect(r.id, .proving, self)], timeout: 5)
        expiry.call?()
        gate.signal()
        let ended = await prover.ended(r.id)
        XCTAssertEqual(ended?.state, .done, "the proof goes on while iOS lets it")
        XCTAssertNil(ended?.peakFootprint)
        // iOS ended the task when the time was up: the prover does not end it again.
        XCTAssertEqual(log.all, ["begin"])
    }

    // MARK: - the test transactions and the hash

    func testTheTestTransactionsArePhaseOnesBaseline() throws {
        let expected = ["zswap-transfer": ("48c40b14c1246c36e58b805b7d6ba452bd38b9ade75ce9440ad1d6b054ee1f39", 2204),
                        "dust-spend": ("116d1d73768b1b77645531469ea51d516cbbfd48e99bcca6175e779706ea7d92", 1393)]
        XCTAssertEqual(TestTransaction.kinds.map(\.kind), ["zswap-transfer", "dust-spend"])
        for (kind, (sha256, size)) in expected {
            let t = try TestTransaction(kind)
            try t.withTransaction { bytes in
                XCTAssertEqual(bytes.count, size)
                XCTAssertEqual(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), sha256)
            }
            t.clear()
            XCTAssertThrowsError(try t.withTransaction { _ in () })
        }
        XCTAssertThrowsError(try TestTransaction("contract-call"))
    }

    func testTheHashBindingGivesTheSha256OfAProvedTransactionAndRefusesAnUnprovedOne() throws {
        // The made-up wallet's proved transfer of phase 4 (public); the Rust library's tests compare the binding with the
        // ledger package's `transactionHash()`, which is the SHA-256 of the bytes.
        let proved = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/transfer-proved.bin"))
        let hash = try transactionHash(proved: proved)
        XCTAssertEqual(hash, SHA256.hash(data: proved).map { String(format: "%02x", $0) }.joined())
        let unproven = try TestTransaction("zswap-transfer")
        try unproven.withTransaction { bytes in
            XCTAssertThrowsError(try transactionHash(proved: bytes)) { error in
                XCTAssertEqual(Prover.reason(error), "the bytes are not a proved, signed and bound transaction")
            }
        }
    }
}
