// The scan of the commitments file on the device's cores: the entries cut into pieces, each tested by the Rust library's
// `scan` (the scan kernel built natively, one thread) on a thread of its own, every piece whatever the others found. The
// result is the same as one thread's. Ported from the web wallet's `src/scan/pool.ts` and `src/platform/node.ts`, whose
// Web Workers and worker threads are threads here. The scan on the GPU, with this one as its fallback, is
// `MetalScan.swift`. A scan whose task is cancelled hands out no further piece and throws `CancellationError` once the
// pieces under way end.

import Foundation
import PsClient
import UmbraClient

/// A pass over entries of `file/commitments`: the indexes, relative to the entries given, that match the wallet's pad 0.
public protocol Scanner: Sendable {
    /// How it scans, for the report: `cpu (8 threads)`; for a scanner with a fallback, how the last scan ran.
    var name: String { get }
    func scan(_ entries: ArraySlice<UInt8>, keys: WalletKeys, progress: (@Sendable (Int, Int) -> Void)?) async throws -> [Int]
    /// How the scanner was set up, for the screens (a GPU's kernels compiled and checked); nil when there is nothing to say.
    var setup: String? { get }
    /// The scanners a measurement of the scan times (the web wallet's `platform.scanners`): by default this one.
    func measured() async -> [Scanner]
}

extension Scanner {
    public var setup: String? { nil }
    public func measured() async -> [Scanner] { [self] }
}

/// The scan on the CPU's cores.
public struct CoreScanner: Scanner {
    /// Entries a piece holds: small enough for progress to show, large enough that the copies cost little.
    public static let pieceEntries = 8192

    public let threads: Int
    public var name: String { "cpu (\(threads) thread\(threads == 1 ? "" : "s"))" }

    /// By default the machine's cores less one, at most 8, as the web wallet's Node platform.
    public init(threads: Int? = nil) {
        self.threads = Swift.max(1, threads ?? Swift.min(8, ProcessInfo.processInfo.activeProcessorCount - 1))
    }

    public func scan(_ entries: ArraySlice<UInt8>, keys: WalletKeys, progress: (@Sendable (Int, Int) -> Void)?) async throws -> [Int] {
        try Task.checkCancellation()
        let entryBytes = commitmentEntryBytes
        if entries.count % entryBytes != 0 { throw WalletError("a scan takes whole entries of \(entryBytes) bytes, got \(entries.count) bytes") }
        let total = entries.count / entryBytes
        if total == 0 { return [] }
        var pieces: [Int] = []
        var at = 0
        while at < total {
            pieces.append(at)
            at += Self.pieceEntries
        }
        let workers = Swift.min(threads, pieces.count)
        let base = entries.startIndex
        let source = entries
        let state = ScanState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[Int], Error>) in
                let group = DispatchGroup()
                for _ in 0..<workers {
                    group.enter()
                    Thread.detachNewThread {
                        defer { group.leave() }
                        while let piece = state.next(pieces) {
                            let end = Swift.min(total, piece + Self.pieceEntries)
                            let bytes = Data(source[(base + piece * entryBytes)..<(base + end * entryBytes)])
                            do {
                                let hits = try RustLibrary.scan(bytes, keys)
                                let done = state.finish(hits: hits.map { piece + Int($0) }, entries: end - piece)
                                progress?(done, total)
                            } catch {
                                state.fail(error)
                                return
                            }
                        }
                    }
                }
                group.notify(queue: .global()) {
                    if let error = state.error { continuation.resume(throwing: error) } else { continuation.resume(returning: state.hits.sorted()) }
                }
            }
        } onCancel: {
            // No piece is handed out from now on; the ones under way end.
            state.fail(CancellationError())
        }
    }
}

/// The pieces handed out and the hits gathered, shared by the scan's threads.
private final class ScanState: @unchecked Sendable {
    private let lock = NSLock()
    private var nextPiece = 0
    private var done = 0
    private(set) var hits: [Int] = []
    private(set) var error: Error?

    func next(_ pieces: [Int]) -> Int? {
        lock.withLock {
            if error != nil || nextPiece >= pieces.count { return nil }
            defer { nextPiece += 1 }
            return pieces[nextPiece]
        }
    }

    func finish(hits found: [Int], entries: Int) -> Int {
        lock.withLock {
            hits += found
            done += entries
            return done
        }
    }

    func fail(_ e: Error) { lock.withLock { if error == nil { error = e } } }
}
