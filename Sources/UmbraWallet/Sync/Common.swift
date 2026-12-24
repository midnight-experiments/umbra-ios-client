// What both modules' updates share: the options, the context, how an update runs (`UpdateHow`: one target height T for
// every file), and the loops around a moving server (a target height no longer served, a height not reached yet, a new
// chain or era). Ported from the web wallet's `src/sync/common.ts`.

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
    /// candidates beyond the calls sent wait for the next sync (but Dust's in the sync a spend runs for its paths). The
    /// group tables get one call a sync, but in the sync a spend runs for its paths (`UpdateHow.allPaths`).
    public var maxCalls: Int
    /// Whether a sync reads the shielded `paths` table: on the wallet's schedule (every sync), or only in the sync a
    /// spend runs for the paths of the shielded coins it uses (`UpdateHow.allPaths`).
    public var readShieldedPaths: Bool
    /// The first wait, in seconds, before a read as of a height the server has not reached (`409 height-ahead`) is asked
    /// again; then 2, 4, 8 and 10 times it, with no bound (tests shorten it).
    public var heightAheadSeconds: Double

    public init(expectedGenesis: String? = nil, startDate: Int? = nil, stepBackDays: Int = 0, padding: Padding = .pow2, maxCalls: Int = 1,
                readShieldedPaths: Bool = true, heightAheadSeconds: Double = 1) {
        self.expectedGenesis = expectedGenesis
        self.startDate = startDate
        self.stepBackDays = stepBackDays
        self.padding = padding
        self.maxCalls = maxCalls
        self.readShieldedPaths = readShieldedPaths
        self.heightAheadSeconds = heightAheadSeconds
    }
}

/// How a module runs its part of an update (specification FR-012, FR-018, FR-020): every file of the module as of one
/// target height T, then, for a private read, the manifest of T and the masks and calls at T.
public struct UpdateHow: Sendable {
    /// The target height T: every file is read as of it, and the manifest and the calls are T's.
    public let target: Int
    /// Whether the files' missing bytes are read as of T and scanned. A module whose files are at T already (a topic
    /// message in step brought them) reads only the files a message does not carry, and only for a private read. A
    /// module whose files are at another height reads them whatever this says.
    public let tails: Bool
    /// The private read: the manifest of T, each file held from byte 0 checked against it, the masks that changed and the
    /// calls at T, padded as always (a sync's, on its user's request; an update's once what was found is due).
    public let privateRead: Bool
    /// Without a private read: whether a module that knows no chain yet reads the manifest of T, for the genesis and era
    /// its files' etags need. Not when a private read follows at T (a sync), which reads it.
    public let readsChain: Bool
    /// Whether a private read sends the shielded `paths` call: once a sync, so a half that reads privately again after
    /// its target moved sends none, and the coins it found wait for their paths until the next sync (spec 00105, B3).
    public let callsPaths: Bool
    /// The sync a spend runs before its draft, for the paths of the coins it uses (Decision 8 of spec 00105), set for
    /// each module with something not synced: its group tables' calls (`paths`, and Dust's `generation-paths`) read
    /// every group the wallet lacks, and Dust's `first-coins` call every candidate's record, in as many padded calls as
    /// they take, in place of one call whose rows beyond it wait for the next sync. The shielded `paths` call is sent at
    /// every private read of such a sync, also after its target moved.
    public let allPaths: Bool

    public init(target: Int, tails: Bool, privateRead: Bool, readsChain: Bool = true, callsPaths: Bool = true, allPaths: Bool = false) {
        self.target = target
        self.tails = tails
        self.privateRead = privateRead
        self.readsChain = readsChain
        self.callsPaths = callsPaths
        self.allPaths = allPaths
    }
}

/// The target height T is no longer served as the update needs it: it left the server's window (`410 height-gone`), a
/// file's bytes of T are gone (`410 file-changed`: `spends` or `generation-paths` rewritten since), or the server has no
/// room to prepare T's tables again (`503 height-busy`). The update starts again at a newer T for both modules, every
/// file read as of it.
public struct TargetGone: Error, CustomStringConvertible, Sendable {
    public let target: Int
    /// The latest height the refusal named, when it named one: for `ahead`, the server's committed height.
    public let latest: Int?
    public let message: String
    /// T was above the server's committed height (`TargetAhead`): the update takes the server's height instead.
    public var ahead = false
    public var description: String { message }
}

/// Whether an error of a read as of `target` means T is no longer served (`TargetGone`): a `410` other than a new chain or
/// era (`height-gone`, `file-changed`), a `503 height-busy` (an older height whose tables the server has no room to
/// prepare again, which the latest never needs), or a file's bytes of T that changed between two answers (`412`). Not a
/// `503 server-busy`, which holds at every height.
public func targetGone(_ error: Error, target: Int) -> TargetGone? {
    if let gone = error as? TargetGone { return gone }
    if let ahead = error as? TargetAhead {
        return TargetGone(target: target, latest: ahead.served, message: ahead.description, ahead: true)
    }
    if let moved = error as? MovedOn {
        return TargetGone(target: target, latest: nil, message: "\(moved.file): its bytes of height \(target) changed between two answers")
    }
    guard let refusal = error as? RouteAnswerError, case let .refusal(status, code, message, latest, _, _) = refusal else { return nil }
    if code == "chain-changed" || code == "era-changed" || code == "height-ahead" || code == "not-ready" { return nil }
    guard status == 410 || code == "height-gone" || code == "file-changed" || code == "height-busy" else { return nil }
    return TargetGone(target: target, latest: latest, message: "height \(target): \(status) \(code): \(message)")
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

/// Runs one update of a module at a target height, again when the server is not ready yet or refuses a height ahead
/// (the masks or a call, at a server behind the one that answered the files), or the chain or era changed (after
/// `reset`). A target height no longer served is thrown as `TargetGone`: the wallet takes a newer one for both modules.
/// A refusal names nothing of the wallet: retrying shows the server only that a call was refused.
public func withRestarts<T>(target: Int, reset: (SyncRestart.Why) async throws -> Void, once: () async throws -> T, log: (String) -> Void) async throws -> T {
    var attempt = 0
    while true {
        do {
            return try await once()
        } catch {
            if let gone = targetGone(error, target: target) { throw gone }
            if attempt >= 5 { throw error }
            attempt += 1
            if let restart = error as? SyncRestart {
                log("starting again: \(restart.message)")
                if restart.why != .height { try await reset(restart.why) }
                continue
            }
            guard let refusal = error as? RouteAnswerError, case let .refusal(_, code, _, _, _, retryAfter) = refusal else { throw error }
            if code == "chain-changed" {
                try await reset(.genesis)
            } else if code == "era-changed" {
                try await reset(.era)
            } else if code == "not-ready" || code == "height-ahead" {
                try await Task.sleep(nanoseconds: UInt64(Swift.min(10, retryAfter ?? 2) * 1_000_000_000))
            } else {
                throw error
            }
            log("the server answered \(code): the module's update starts again at height \(target)")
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
