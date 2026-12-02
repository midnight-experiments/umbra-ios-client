// What both modules' syncs share: the options, the context, and the loops around a moving server (a file read under a
// manifest's etag that moved on, a refused height, a new chain or era). Ported from the web wallet's `src/sync/common.ts`.

import Foundation
import PsClient
import Security
import UmbraClient

/// How a wallet syncs.
public struct SyncOptions: Sendable {
    /// The genesis the wallet expects; a manifest of another chain is refused. Nil: the server's is taken.
    public var expectedGenesis: String?
    /// The wallet's start date, seconds since 1970-01-01 UTC; nil for a wallet with no date, read from entry 0.
    public var startDate: Int?
    /// The step back in days drawn for this first sync, one for every file of both modules.
    public var stepBackDays: Int
    /// How the wallet pads each call of a sync. The documents recommend `full` at a sync; the others send fewer dummies
    /// and show the server more of how many rows the wallet reads.
    public var padding: Padding
    /// The most calls a sync sends to `commitments` (and, for Dust, `first-coins`) for its candidates' records. A second
    /// call to a name at one height shows the server that the wallet reads more rows of one table than a call holds;
    /// candidates beyond the calls sent wait for the next sync. The group tables get one call a sync.
    public var maxCalls: Int
    /// Whether a sync reads the shielded `paths` table: on the wallet's schedule (every sync), or never.
    public var readShieldedPaths: Bool

    public init(expectedGenesis: String? = nil, startDate: Int? = nil, stepBackDays: Int = 0, padding: Padding = .pow2, maxCalls: Int = 1,
                readShieldedPaths: Bool = true) {
        self.expectedGenesis = expectedGenesis
        self.startDate = startDate
        self.stepBackDays = stepBackDays
        self.padding = padding
        self.maxCalls = maxCalls
        self.readShieldedPaths = readShieldedPaths
    }
}

/// What a module's sync is given.
public struct SyncContext {
    public let client: ModuleClient
    public let meter: Meter
    public let keys: WalletKeys
    public let options: SyncOptions
    public let scanner: Scanner
    /// Milliseconds, monotonic.
    public let now: () -> Double
    /// A line for the sync's log: never a key, a position's secret or anything a server could not see.
    public let log: (String) -> Void
}

/// A sync that must start again from the manifest: the chain or the era changed, or the server moved past the height.
public struct SyncRestart: Error, CustomStringConvertible, Sendable {
    public enum Why: String, Sendable { case genesis, era, height }
    public let why: Why
    public let message: String
    public var description: String { message }
}

/// Checks a manifest serves the chain the wallet expects.
public func checkGenesis(_ manifest: Manifest, expected: String?) throws {
    if let expected, manifest.genesis != expected {
        throw WalletError("the server serves the chain of genesis \(manifest.genesis), not \(expected): nothing of it is used")
    }
}

/// Runs `body` with a manifest until it completes without a file having moved on: a `412` reads the latest manifest
/// again and runs `body` again, which goes on from what the wallet holds. Returns the manifest `body` completed with.
/// Only a read that still names the manifest's etag in If-Match needs it: `generation-paths`, changed in place.
public func withCurrentManifest(_ client: ModuleClient, _ manifest: Manifest, _ body: (Manifest) async throws -> Void) async throws -> Manifest {
    var m = manifest
    var attempt = 0
    while true {
        do {
            try await body(m)
            return m
        } catch let error as MovedOn {
            if attempt >= 8 { throw error }
            attempt += 1
            m = try await client.latestManifest()
        }
    }
}

/// Runs one sync of a module, again when the server refuses its height (`height-gone`, `height-ahead`), is not ready
/// yet, or the chain or era changed (after `reset`). A refusal names nothing of the wallet: retrying shows the server
/// only that a call was refused.
public func withRestarts<T>(reset: (SyncRestart.Why) async throws -> Void, once: () async throws -> T, log: (String) -> Void) async throws -> T {
    var attempt = 0
    while true {
        do {
            return try await once()
        } catch let error as SyncRestart {
            if attempt >= 5 { throw error }
            attempt += 1
            log("starting again: \(error.message)")
            if error.why != .height { try await reset(error.why) }
        } catch let error as RouteAnswerError {
            if attempt >= 5 { throw error }
            guard case let .refusal(_, code, _, _, _, retryAfter) = error else { throw error }
            attempt += 1
            if code == "chain-changed" {
                try await reset(.genesis)
            } else if code == "era-changed" {
                try await reset(.era)
            } else if code == "not-ready" || code == "height-ahead" {
                try await Task.sleep(nanoseconds: UInt64(Swift.min(10, retryAfter ?? 2) * 1_000_000_000))
            } else if code != "height-gone" {
                throw error
            }
            log("the server answered \(code): reading the manifest again")
        }
    }
}

/// The counters a wallet of `date` starts from in a date map, after the step back: the day never below day 0.
public func startPointer(_ map: DateMap, date: Int, stepBackDays: Int) throws -> (Int, Int) {
    let day = Swift.max(0, try dateMapDay(map, date: date) - stepBackDays)
    guard day < map.pointers.count else { return (0, 0) }
    return (map.pointers[day].first, map.pointers[day].second)
}

/// A whole number of days from 0 to `most`, uniformly, from the system's cryptographic source.
public func drawStepBack(most: Int = 30) throws -> Int {
    try cryptoRandom(most + 1)
}

/// Milliseconds from now, as the report's times: the monotonic clock.
func elapsed(since start: Double) -> Double { monotonicMilliseconds() - start }

/// A count in the notes' form, `76,098`.
func grouped(_ n: Int) -> String {
    let digits = String(n.magnitude)
    var out = ""
    for (i, c) in digits.enumerated() {
        if i > 0 && (digits.count - i) % 3 == 0 { out += "," }
        out.append(c)
    }
    return n < 0 ? "-" + out : out
}
