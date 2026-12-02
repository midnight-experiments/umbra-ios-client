// What a sync cost: for each phase, the requests it sent, the bytes up and down (bodies only), and its time, split into
// the time spent waiting for the server and the wallet's own work. Ported from the web wallet's `src/net/meter.ts`.
//
// Requests of one phase may run at once (the masks' blocks), and phases too (the shielded and the Dust syncs, the files'
// tails): the meter is safe to use from several tasks, and counts a request to the phase of the task that sent it (a
// task-local value, which child tasks inherit).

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

/// The phase a task runs in, of one meter.
struct PhaseMark: Sendable {
    let meter: ObjectIdentifier
    let index: Int
}

/// The phases and requests of one sync.
public final class Meter: @unchecked Sendable {
    /// The phase of the running task, per meter.
    @TaskLocal static var mark: PhaseMark?

    private let lock = NSLock()
    private var phaseList: [PhaseCost] = []
    private var requestList: [RequestLog] = []
    private var heightNamed: Int?
    private let now: () -> Double

    public init(now: @escaping () -> Double = monotonicMilliseconds) {
        self.now = now
    }

    /// The phases so far, in order.
    public var phases: [PhaseCost] { lock.withLock { phaseList } }

    /// Every request sent so far, in the order they ended.
    public var requests: [RequestLog] { lock.withLock { requestList } }

    /// The highest height an answer named in its `X-Umbra-Height` header (the server's height when it answered); nil
    /// before any did. What a candidate found in the bytes of these answers is found at.
    public var serverHeight: Int? { lock.withLock { heightNamed } }

    /// An answer named the server's height.
    public func saw(height: Int) {
        lock.withLock { heightNamed = Swift.max(heightNamed ?? height, height) }
    }

    /// Runs `body` as phase `name`; requests the task and its child tasks make meanwhile are counted to it. Phases of
    /// other tasks may run at the same time, each counting its own. Phases do not nest: a phase started inside another
    /// counts its requests to itself, and the outer one's count again after it.
    public func phase<T>(_ name: String, _ body: (_ note: @escaping (String) -> Void) async throws -> T) async rethrows -> T {
        let index = lock.withLock { () -> Int in
            phaseList.append(PhaseCost(phase: name))
            return phaseList.count - 1
        }
        let started = now()
        defer {
            let ms = now() - started
            lock.withLock { phaseList[index].ms = ms }
        }
        return try await Meter.$mark.withValue(PhaseMark(meter: ObjectIdentifier(self), index: index)) {
            try await body { [weak self] text in
                self?.lock.withLock { self?.phaseList[index].note = text }
            }
        }
    }

    /// Counts a request to the phase of the task that sent it.
    public func record(method: String, path: String, status: Int, bytesUp: Int, bytesDown: Int, ms: Double) {
        let mark = Meter.mark
        let current = mark?.meter == ObjectIdentifier(self) ? mark?.index : nil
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
