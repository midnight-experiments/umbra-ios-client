// What a sync cost: for each phase, the requests it sent, the bytes up and down (bodies only), and its time, split into
// the time spent waiting for the server and the wallet's own work. Ported from the web wallet's `src/net/meter.ts`.
//
// Requests of one phase may run at once (the masks' blocks): the meter is safe to use from several tasks.

import Foundation

/// One request the server received, as the wallet counts it.
public struct RequestLog: Hashable, Sendable, Codable {
    public let phase: String
    public let method: String
    /// The route after the base URL, its `genesis` parameter's value written `…`.
    public let path: String
    public let status: Int
    public let bytesUp: Int
    public let bytesDown: Int
    public let ms: Double

    public init(phase: String, method: String, path: String, status: Int, bytesUp: Int, bytesDown: Int, ms: Double) {
        self.phase = phase
        self.method = method
        self.path = path
        self.status = status
        self.bytesUp = bytesUp
        self.bytesDown = bytesDown
        self.ms = ms
    }
}

/// What one phase of a sync cost.
public struct PhaseCost: Hashable, Sendable, Codable {
    public let phase: String
    /// HTTP requests of any kind.
    public var requests = 0
    /// PIR calls among them (`POST …/query/<name>`).
    public var calls = 0
    public var bytesUp = 0
    public var bytesDown = 0
    /// Wall time of the phase.
    public var ms = 0.0
    /// Time of it spent in requests.
    public var networkMs = 0.0
    /// A short note: how many entries, candidates, coins.
    public var note: String?

    public init(phase: String) { self.phase = phase }
}

/// The sums of a sync's phases.
public struct CostTotals: Hashable, Sendable, Codable {
    public var requests = 0
    public var calls = 0
    public var bytesUp = 0
    public var bytesDown = 0
    public var ms = 0.0
    public var networkMs = 0.0

    public init() {}

    public init(requests: Int, calls: Int, bytesUp: Int, bytesDown: Int, ms: Double, networkMs: Double) {
        self.requests = requests
        self.calls = calls
        self.bytesUp = bytesUp
        self.bytesDown = bytesDown
        self.ms = ms
        self.networkMs = networkMs
    }
}

/// Milliseconds on a monotonic clock.
public func monotonicMilliseconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000
}

/// The phases and requests of one sync.
public final class Meter: @unchecked Sendable {
    private let lock = NSLock()
    private var phaseList: [PhaseCost] = []
    private var requestList: [RequestLog] = []
    private var current: Int?
    private let now: () -> Double

    public init(now: @escaping () -> Double = monotonicMilliseconds) {
        self.now = now
    }

    /// The phases so far, in order.
    public var phases: [PhaseCost] { lock.withLock { phaseList } }

    /// Every request sent so far, in the order they ended.
    public var requests: [RequestLog] { lock.withLock { requestList } }

    /// Runs `body` as phase `name`; requests made meanwhile are counted to it. Phases do not nest: a phase started
    /// inside another counts its requests to itself, and the outer one's count again after it.
    public func phase<T>(_ name: String, _ body: (_ note: @escaping (String) -> Void) async throws -> T) async rethrows -> T {
        let (index, outer) = lock.withLock { () -> (Int, Int?) in
            phaseList.append(PhaseCost(phase: name))
            let outer = current
            current = phaseList.count - 1
            return (phaseList.count - 1, outer)
        }
        let started = now()
        defer {
            let ms = now() - started
            lock.withLock {
                phaseList[index].ms = ms
                current = outer
            }
        }
        return try await body { [weak self] text in
            self?.lock.withLock { self?.phaseList[index].note = text }
        }
    }

    /// Counts a request to the current phase.
    public func record(method: String, path: String, status: Int, bytesUp: Int, bytesDown: Int, ms: Double) {
        lock.withLock {
            let phase = current.map { phaseList[$0].phase } ?? "(none)"
            requestList.append(RequestLog(phase: phase, method: method, path: path, status: status, bytesUp: bytesUp, bytesDown: bytesDown, ms: ms))
            guard let index = current else { return }
            phaseList[index].requests += 1
            if method == "POST" { phaseList[index].calls += 1 }
            phaseList[index].bytesUp += bytesUp
            phaseList[index].bytesDown += bytesDown
            phaseList[index].networkMs += ms
        }
    }

    /// The sums of the phases.
    public func totals() -> CostTotals {
        lock.withLock {
            var sum = CostTotals()
            for p in phaseList {
                sum.requests += p.requests
                sum.calls += p.calls
                sum.bytesUp += p.bytesUp
                sum.bytesDown += p.bytesDown
                sum.ms += p.ms
                sum.networkMs += p.networkMs
            }
            return sum
        }
    }
}
