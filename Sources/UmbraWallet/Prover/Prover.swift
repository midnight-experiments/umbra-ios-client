// The prover in the app: the ledger's own prover, called natively through the Rust library's
// `prove(unproven:material:threads:)` (the code the proof server runs, `midnight-ledger` tag `ledger-9.1.0.2`), wrapped in
// requests the screens can follow. It takes the place of the web wallet's proof server (`src/send/prove.ts`): where the
// web wallet posts the unproved transaction to `/prove`, the app proves it on the device.
//
// - **A request** has an identifier and a state: waiting, proving, then done, failed or cancelled. It takes an unproved
//   transaction (a transfer's `DraftedTransfer` or `DraftedUnshieldedTransfer`, or one of the synthetic test
//   transactions) and gives the proved, bound transaction and its hash (`transactionHash`, what the web wallet marks a
//   transfer's spent coins with), or an error.
//   It records the time the proofs took, the threads, the process's peak memory during the proofs, and the room iOS
//   reported for the app before they started.
// - **One request at a time**, in the order they were made, off the main thread: the prover's thread pools are one for
//   the process (two proofs at once would share the last thread count), and a proof takes about 570 MiB.
// - **Threads** are a setting (`defaultThreads`: the processor count, at most 8), passed to `prove`.
// - **Cancelling**: a waiting request ends at once; a proof under way cannot be stopped (the native prover has no way
//   to), so its result is discarded when it ends, and the next request proves as usual.
// - **The background**: each proof asks iOS for time to end (`beginBackgroundTask`), so leaving the app during a proof
//   does not suspend it at once; the time is given back when the proof ends, or when iOS says it is up.
// - **Memory**: an allocation that fails ends the whole app, so before a proof starts the room iOS reports for the app
//   (`os_proc_available_memory`) is read and the request refused, with the reason, when it is below what a proof needs
//   (570 MiB, the process's peak on an iPhone 13). A simulator reports 0, which means "not reported": it is not refused.
//
// **The unproved transaction is a secret** when it is a wallet's transfer: its proofs' inputs hold the coin and Dust
// secret keys. The prover reaches its bytes only inside `withTransaction`, hands them to the Rust library (which zeroes
// its copies), keeps no copy, and clears the holder (zeroing it) when the request ends, whatever the outcome. An error
// carries only the Rust library's fixed reasons and this package's own words, never the prover's own text.

import Foundation
import PsClient
#if os(iOS)
import os
import UIKit
#endif

/// An unproved transaction the prover can take: its bytes reached only inside `withTransaction`, and zeroed by `clear`.
public protocol UnprovedTransaction: AnyObject {
    func withTransaction<T>(_ body: (Data) throws -> T) throws -> T
    func clear()
}

extension DraftedTransfer: UnprovedTransaction {}
extension DraftedUnshieldedTransfer: UnprovedTransaction {}

/// Where a request stands.
public enum ProvingState: String, Sendable {
    case waiting, proving, done, failed, cancelled

    /// Whether the request has ended.
    public var ended: Bool { self == .done || self == .failed || self == .cancelled }
}

/// A proving request as it stands: what the screens show.
public struct ProvingRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// What is proved, in words ("the test Zswap transfer", "a transfer of 3 coins").
    public let label: String
    public internal(set) var state: ProvingState = .waiting
    public let threads: Int
    /// Asked to be cancelled while proving: the result is discarded when the proof ends.
    public internal(set) var cancelling = false
    /// The proofs' time in seconds, once they ended.
    public internal(set) var seconds: Double?
    /// The process's physical footprint before the proofs and its peak during them, in bytes.
    public internal(set) var footprintBefore: UInt64?
    public internal(set) var peakFootprint: UInt64?
    /// The room iOS reported for the app before the proofs, in bytes; nil when it reports none (a simulator, a Mac).
    public internal(set) var availableMemory: UInt64?
    /// The proved, bound transaction (public: what is submitted), and its hash.
    public internal(set) var proved: Data?
    public internal(set) var hash: String?
    public internal(set) var error: String?
}

/// What the prover needs of the system, so the tests can stand in for it.
public struct ProverSystem: Sendable {
    /// The room iOS reports for the app, in bytes; nil when none is reported.
    public var availableMemory: @Sendable () -> UInt64?
    /// The process's physical footprint, in bytes.
    public var footprint: @Sendable () -> UInt64?
    /// Asks for time to end work in the background. Returns a token. When the time is up the system ends the task itself,
    /// then calls `expired`; the caller must not end it again.
    public var beginBackground: @Sendable (_ name: String, _ expired: @escaping @Sendable () -> Void) -> Int
    /// Gives the time back, once the work ended before it was up.
    public var endBackground: @Sendable (_ token: Int) -> Void

    public init(availableMemory: @escaping @Sendable () -> UInt64?, footprint: @escaping @Sendable () -> UInt64?,
                beginBackground: @escaping @Sendable (String, @escaping @Sendable () -> Void) -> Int, endBackground: @escaping @Sendable (Int) -> Void) {
        self.availableMemory = availableMemory
        self.footprint = footprint
        self.beginBackground = beginBackground
        self.endBackground = endBackground
    }

    /// This device: `os_proc_available_memory` and `beginBackgroundTask` on iOS; on a Mac, no room reported and no
    /// background time to ask for.
    public static var current: ProverSystem {
        ProverSystem(
            availableMemory: {
                #if os(iOS)
                let room = UInt64(os_proc_available_memory())
                return room == 0 ? nil : room
                #else
                return nil
                #endif
            },
            footprint: { physicalFootprint() },
            beginBackground: { name, expired in
                #if os(iOS)
                return DispatchQueue.main.sync {
                    let task = BackgroundTaskBox()
                    task.identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
                        // The time is up: iOS wants the task ended now, on this thread.
                        UIApplication.shared.endBackgroundTask(task.identifier)
                        expired()
                    }
                    return task.identifier.rawValue
                }
                #else
                return 0
                #endif
            },
            endBackground: { token in
                #if os(iOS)
                if token == 0 { return }
                DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: token)) }
                #endif
            })
    }
}

#if os(iOS)
/// A background task's identifier, set once `beginBackgroundTask` returns and read by its expiration handler (both on
/// the main thread).
private final class BackgroundTaskBox: @unchecked Sendable {
    var identifier = UIBackgroundTaskIdentifier.invalid
}
#endif

/// The process's physical footprint (`task_info`, `TASK_VM_INFO`), in bytes: what iOS counts against the app's limit.
public func physicalFootprint() -> UInt64? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? UInt64(info.phys_footprint) : nil
}

/// The prover (see the file's description).
public final class Prover: @unchecked Sendable {
    /// Proves an unproved transaction's bytes with this many threads: the Rust library's `prove` with the material.
    public typealias ProveFunction = @Sendable (_ unproven: Data, _ threads: UInt32) throws -> Data
    /// The proved transaction's hash.
    public typealias HashFunction = @Sendable (_ proved: Data) throws -> String

    /// What a proof needs: the process's peak while proving a Zswap transfer on an iPhone 13 (570 MiB; plan 00068,
    /// phase 2N).
    public static let neededMemory: UInt64 = 570 << 20
    /// The processor count, at most 8.
    public static var defaultThreads: Int { max(1, min(ProcessInfo.processInfo.activeProcessorCount, 8)) }
    /// The most threads a request takes.
    public static var maxThreads: Int { max(8, ProcessInfo.processInfo.activeProcessorCount) }

    private let prove: ProveFunction
    private let hash: HashFunction
    private let system: ProverSystem
    private let needed: UInt64
    private let onChange: @Sendable (ProvingRequest) -> Void
    private let queue = DispatchQueue(label: "umbra.prover", qos: .userInitiated)
    private let lock = NSLock()
    private var requests: [UUID: ProvingRequest] = [:]
    private var transactions: [UUID: UnprovedTransaction] = [:]
    /// A request's own prove and hash functions and memory, when it has them (a dApp's fee intent or circuit).
    private var own: [UUID: (prove: ProveFunction, hash: HashFunction, needed: UInt64)] = [:]
    private var waiters: [UUID: [CheckedContinuation<ProvingRequest?, Never>]] = [:]

    /// A prover over `prove` (the Rust library's, with the material) and `hash` (the Rust library's
    /// `transactionHash`); `onChange` is told each request's new state, on the prover's thread.
    public init(prove: @escaping ProveFunction, hash: @escaping HashFunction = { try transactionHash(proved: $0) },
                system: ProverSystem = .current, neededMemory: UInt64 = Prover.neededMemory,
                onChange: @escaping @Sendable (ProvingRequest) -> Void = { _ in }) {
        self.prove = prove
        self.hash = hash
        self.system = system
        needed = neededMemory
        self.onChange = onChange
    }

    /// A request to prove `transaction` with `threads` threads (1 to `maxThreads`), proved after those made before it.
    /// The prover clears the transaction when the request ends.
    /// `prove`, `hash` and `neededMemory`, when given, stand for the prover's own for this request alone: a dApp's fee
    /// intent is proved without being sealed, a dApp's circuit gives a proof and no transaction (spec 00099, Part 4).
    @discardableResult
    public func submit(_ transaction: UnprovedTransaction, label: String, threads: Int = Prover.defaultThreads,
                       prove ownProve: ProveFunction? = nil, hash ownHash: HashFunction? = nil, neededMemory: UInt64? = nil) -> ProvingRequest {
        let request = ProvingRequest(id: UUID(), label: label, threads: max(1, min(threads, Prover.maxThreads)))
        lock.withLock {
            requests[request.id] = request
            transactions[request.id] = transaction
            if ownProve != nil || ownHash != nil || neededMemory != nil {
                own[request.id] = (ownProve ?? prove, ownHash ?? hash, neededMemory ?? needed)
            }
        }
        onChange(request)
        // The queue holds the identifier alone: a request forgotten while it waits (a Logout) leaves nothing of it, its
        // label included, in the block that would run it.
        let id = request.id
        queue.async { [self] in run(id) }
        return request
    }

    /// Cancels a request: a waiting one ends now; one proving ends when its proof does, its result discarded.
    public func cancel(_ id: UUID) {
        var ended: ProvingRequest?
        var changed: ProvingRequest?
        lock.withLock {
            guard var r = requests[id], !r.state.ended, !r.cancelling else { return }
            if r.state == .waiting {
                r.state = .cancelled
                ended = r
            } else {
                r.cancelling = true
            }
            requests[id] = r
            changed = r
        }
        if ended != nil { finish(id) }
        if let changed { onChange(changed) }
    }

    /// Forgets every request (a Logout): an ended one at once, its proved bytes with it; a waiting one ends as cancelled
    /// and is forgotten, never proved; one proving is forgotten now and ends as cancelled when its proof does, its result
    /// discarded. Those waiting for a request are told it ended; `request` knows none of them any more.
    public func forget() {
        let waiting: [ProvingRequest] = lock.withLock {
            let waiting = requests.values.filter { $0.state == .waiting }.map { r -> ProvingRequest in
                var r = r
                r.state = .cancelled
                return r
            }
            requests.removeAll()
            return waiting
        }
        for r in waiting { finish(r.id, as: r) }
    }

    /// The request as it stands.
    public func request(_ id: UUID) -> ProvingRequest? {
        lock.withLock { requests[id] }
    }

    /// Waits until the request ends, and gives it as it ended; nil for a request this prover never made.
    public func ended(_ id: UUID) async -> ProvingRequest? {
        await withCheckedContinuation { (continuation: CheckedContinuation<ProvingRequest?, Never>) in
            let answer: (now: Bool, request: ProvingRequest?) = lock.withLock {
                guard let r = requests[id] else { return (true, nil) }
                if r.state.ended { return (true, r) }
                waiters[id, default: []].append(continuation)
                return (false, nil)
            }
            if answer.now { continuation.resume(returning: answer.request) }
        }
    }

    // MARK: - one request, on the prover's thread

    private func run(_ id: UUID) {
        guard var r = request(id), r.state == .waiting, let transaction = lock.withLock({ transactions[id] }) else { return }
        let (prove, hash, needed) = lock.withLock { own[id] } ?? (self.prove, self.hash, self.needed)

        // The room iOS leaves the app, before anything is allocated.
        r.availableMemory = system.availableMemory()
        if let room = r.availableMemory, room < needed {
            r.state = .failed
            r.error = "iOS leaves this app \(room >> 20) MiB of memory and a proof needs about \(needed >> 20) MiB: nothing was proved. "
                + "Close other apps and try again."
            if move(r, from: .waiting) { finish(id) }
            return
        }
        r.state = .proving
        r.footprintBefore = system.footprint()
        // Cancelled while this thread was reading the room: it ended already.
        guard move(r, from: .waiting) else { return }

        let background = BackgroundTime(system)
        let sampler = PeakSampler(system.footprint)
        let started = Date()
        var result: Result<Data, Error>
        do {
            let threads = UInt32(r.threads)
            let proved = try transaction.withTransaction { unproven in try prove(unproven, threads) }
            result = .success(proved)
        } catch {
            result = .failure(error)
        }
        // The unproved transaction is not needed any more: zeroed now, whatever the outcome.
        transaction.clear()
        r.seconds = Date().timeIntervalSince(started)
        r.peakFootprint = sampler.stop()
        background.end()

        var hashed: Result<String, Error>?
        if case let .success(proved) = result { hashed = Result { try hash(proved) } }
        // The outcome, and whether a cancellation came while proving, read and written at once. A request forgotten
        // meanwhile (`forget`) ends as cancelled and is not held again.
        let ended: ProvingRequest = lock.withLock {
            let forgotten = requests[id] == nil
            r.cancelling = forgotten || (requests[id]?.cancelling ?? false)
            switch (r.cancelling, result, hashed) {
            case (true, _, _):
                r.state = .cancelled
            case let (false, .success(proved), .success(hash)?):
                r.proved = proved
                r.hash = hash
                r.state = .done
            case let (false, .success, .failure(error)?), let (false, .failure(error), _):
                r.state = .failed
                r.error = Self.reason(error)
            case (false, .success, nil):
                r.state = .failed
                r.error = Self.reason(WalletError("the proved transaction's hash was not read"))
            }
            if !forgotten { requests[id] = r }
            return r
        }
        onChange(ended)
        finish(id, as: ended)
    }

    /// Moves the request to `r` if it is still in `state` (a cancellation may have ended it meanwhile); says whether it
    /// moved.
    private func move(_ r: ProvingRequest, from state: ProvingState) -> Bool {
        let moved: Bool = lock.withLock {
            guard requests[r.id]?.state == state else { return false }
            requests[r.id] = r
            return true
        }
        if moved { onChange(r) }
        return moved
    }

    /// The request has ended: its transaction cleared and dropped, its waiters told (as `given`, or as it is held).
    private func finish(_ id: UUID, as given: ProvingRequest? = nil) {
        let (transaction, waiting, ended): (UnprovedTransaction?, [CheckedContinuation<ProvingRequest?, Never>], ProvingRequest?) = lock.withLock {
            own[id] = nil
            return (transactions.removeValue(forKey: id), waiters.removeValue(forKey: id) ?? [], given ?? requests[id])
        }
        transaction?.clear()
        for w in waiting { w.resume(returning: ended) }
    }

    /// An error in words: the Rust library's fixed reasons and this package's own, never another error's text (the
    /// prover's own could hold a witness).
    public static func reason(_ error: Error) -> String {
        switch error {
        case let PsError.Failed(reason): return reason
        case let e as WalletError: return e.message
        default: return "the prover failed (its own error is not shown, as it may hold the transaction's secrets)"
        }
    }
}

/// The time asked of iOS for one proof: given back once when the proof ends, unless iOS ended it first when the time
/// was up.
private final class BackgroundTime: @unchecked Sendable {
    private let system: ProverSystem
    private let lock = NSLock()
    private var token: Int?
    private var ended = false

    init(_ system: ProverSystem) {
        self.system = system
        let token = system.beginBackground("proof") { [weak self] in self?.expired() }
        let endNow: Bool = lock.withLock {
            self.token = token
            return ended
        }
        if endNow { system.endBackground(token) }
    }

    /// The system ended the task when the time was up: it is not ended again.
    private func expired() {
        lock.withLock { ended = true }
    }

    func end() {
        let token: Int? = lock.withLock {
            if ended { return nil }
            ended = true
            return self.token
        }
        if let token { system.endBackground(token) }
    }
}

/// The process's peak footprint while a proof runs: sampled every 10 ms on a thread of its own.
private final class PeakSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var running = true
    private let done = DispatchSemaphore(value: 0)
    private let read: @Sendable () -> UInt64?

    init(_ read: @escaping @Sendable () -> UInt64?) {
        self.read = read
        sample()
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                sample()
                Thread.sleep(forTimeInterval: 0.01)
            }
            done.signal()
        }
        thread.name = "prover-memory"
        thread.start()
    }

    private func sample() {
        if let value = read() { lock.withLock { peak = max(peak, value) } }
    }

    /// Stops sampling and gives the peak seen; nil when the footprint could not be read.
    func stop() -> UInt64? {
        lock.withLock { running = false }
        done.wait()
        sample()
        return lock.withLock { peak == 0 ? nil : peak }
    }
}
