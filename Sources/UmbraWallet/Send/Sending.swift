// The steps of a transfer after its draft that reach the node, as the web wallet's `finish` and `submitPrepared` take
// them (`src/send/transfer.ts`, `umbra-web-client` 3ba6dfb), over the node's client (`Node.swift`):
//
// 1. **The root against the node** (`checkRoot`): the node's chain is the wallet's (its genesis), and its own Zswap root
//    after the block of the wallet's last sync is the root the transfer's paths lead to. An unshielded transfer states no
//    root, since no shielded path is involved: only the genesis is compared (`checkGenesis`).
// 2. The proofs: the app's prover (`Prover`), where the web wallet posts to a proof server. The web wallet then checks
//    the finished transaction with the ledger package against a blank state (`checkWellFormed`). The app makes that
//    check, with the Rust library's `checkWellFormed`, for an unshielded transfer: it refuses with the ledger's reason,
//    before the node is asked, one that is unbalanced, wrongly signed or over a limit. A NIGHT transfer of several
//    outputs that costs more to dismiss than the ledger allows is refused earlier, by the draft, before any proof (spec
//    00099, decision 3); this check stays as the last guard. A shielded transfer goes to
//    the node's verdict below without it, as before: that verdict checks the same and more.
// 3. **The node's verdict** (`nodeVerdict`, a read: nothing is submitted).
// 4. **The submission** (`submitTransaction`), refused here when the transfer's Dust spend is already past the time the
//    chain takes it (`checkStillGood`), as `submitPrepared` refuses it.
//
// Two additions to the web wallet's steps, for a phone:
//
// - **A node that does not answer** (`withNode`): the web wallet waits as long as the node does. Here a connection is
//   closed when the node gives no answer within a time, and the step fails with that reason; for a submission the time
//   runs until its first status.
// - **A root that expired** (`expiredReason`): the node's verdict names, by the ledger's error codes, a transaction whose
//   Zswap root or Dust spend the chain no longer takes, or whose intent's time to live passed. The app then builds the
//   transfer again from a new sync instead of showing a refusal.
//
// What crosses here is the proved, bound transaction and public values; the unproved transaction never does.

import Foundation
import UmbraClient

extension DraftedTransfer: @unchecked Sendable {}
extension DraftedUnshieldedTransfer: @unchecked Sendable {}

/// The node's chain is the wallet's: its genesis is `genesis` (hex). Throws the web wallet's words otherwise.
public func checkGenesis(_ node: NodeConnection, genesis: String) async throws {
    let theirs = try await genesisHash(node)
    if theirs != genesis {
        throw WalletError("the node's chain (genesis \(theirs.prefix(16))…) is not the wallet's (\(genesis.prefix(16))…)")
    }
}

/// The web wallet's "Root against the node": the node's genesis is `genesis` (hex), and its Zswap root after the block
/// at `height` is `root` (32 bytes, little-endian). Throws the web wallet's words otherwise.
public func checkRoot(_ node: NodeConnection, genesis: String, height: Int, root: [UInt8]) async throws {
    try await checkGenesis(node, genesis: genesis)
    guard let nodeRoot = try await zswapRootAt(node, height: height) else { throw WalletError("the node has no block at height \(height) yet") }
    if nodeRoot != root { throw WalletError("the node's Zswap root after height \(height) is not the one the wallet's paths lead to") }
}

/// `submitPrepared`'s check before a submission: the transfer's Dust spend is not past `goodUntil` (seconds since 1970)
/// at `now` (milliseconds since 1970).
public func checkStillGood(goodUntil: UInt64, now: Int64) throws {
    if now > Int64(goodUntil) * 1000 {
        throw WalletError("the transfer's Dust spend is too old for the chain to take: prepare it again")
    }
}

/// The ledger's refusals that mean the transfer was built against a state the chain has moved past, by the code the
/// node gives them as `Custom` (midnight-node `ledger/src/ledger_9/types.rs`, ledger 9): an unknown Zswap root, a Dust
/// spend out of its time window, an intent whose time to live passed (as invalid, and as malformed).
public let expiredCodes: [Int: String] = [
    241: "the Zswap root its coins' paths lead to is not one the chain still takes",
    171: "its Dust spend is outside the time the chain takes it",
    242: "its intent's time to live has passed",
    228: "its intent's time to live has passed",
]

/// Why a verdict of the node (`invalid: Custom 241`, as `verdictOf` writes it) means the transfer must be built again,
/// or nil for any other verdict.
public func expiredReason(verdict: String) -> String? {
    guard let range = verdict.range(of: "Custom "), let code = Int(verdict[range.upperBound...].prefix { $0.isNumber }) else { return nil }
    return expiredCodes[code]
}

/// Whether a submission that threw was refused: the node's refusal, or a status that drops the transaction (`invalid`,
/// `dropped`, `usurped`). Nothing was spent then, so what it marked is freed. A submission whose outcome is not known
/// (`SubmissionUnknown`: no block in time, a failed lookup of its block) is taken by its type first, whatever its words.
public func submissionRefused(_ error: Error) -> Bool {
    if error is SubmissionUnknown { return false }
    if error is NodeRefusal { return true }
    let words = (error as? WalletError)?.message ?? String(describing: error)
    return words.range(of: #"reports the transaction as (invalid|dropped|usurped)"#, options: .regularExpression) != nil
}

/// Whether the node did not answer in time (`withNode`).
private final class Silence: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var answered = false

    /// The node answered: the time no longer runs.
    func answer() { lock.withLock { answered = true } }

    /// The time is up: true when nothing had answered.
    func fire() -> Bool {
        lock.withLock {
            if answered { return false }
            fired = true
            return true
        }
    }

    var silent: Bool { lock.withLock { fired } }
}

/// Opens a connection to the node at `url`, runs `body` with it, and closes it. When the node gives no answer within
/// `seconds` (the opening included), the connection is closed, which fails the call waiting, and this throws "the node
/// at … did not answer in N s". `body` is handed a function that stops the time (a submission's first status), after
/// which the node takes as long as it takes (a submission's own deadline then bounds it). `socket` makes the WebSocket
/// (the system's by default; a test's stand-in).
public func withNode<T>(_ url: String, answerWithin seconds: Double, socket: (URL) -> TopicSocket = { URLSessionTopicSocket(url: $0) },
                        _ body: (_ node: NodeConnection, _ answered: @escaping @Sendable () -> Void) async throws -> T) async throws -> T {
    let silence = Silence()
    let words = "the node at \(url) did not answer in \(Int(seconds)) s"
    let started = Date()
    let node: NodeConnection
    do {
        node = try await NodeConnection.open(url, timeoutSeconds: seconds, socket: socket)
    } catch {
        // `open` says "did not answer" itself when its time is up.
        throw error
    }
    let left = max(0.5, seconds - Date().timeIntervalSince(started))
    let timer = Task {
        try? await Task.sleep(nanoseconds: UInt64(left * 1e9))
        if !Task.isCancelled, silence.fire() { node.close() }
    }
    defer {
        timer.cancel()
        node.close()
    }
    do {
        return try await body(node, { silence.answer() })
    } catch {
        if silence.silent { throw WalletError(words) }
        throw error
    }
}
