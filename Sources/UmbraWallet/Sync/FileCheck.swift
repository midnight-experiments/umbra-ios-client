// A public file read by its tail as of the update's target height T and checked against the `ETag` of the answer that
// reached its end, T's (UmbraDB's `docs/private-sync/common/public-files.md`, "Every file at one height", "Reading a
// file's tail" and "Checking a copy against the `ETag`"):
//
// - A copy held from the file's first byte has its content hash kept running beside it (`RunningHash`), so a tail costs
//   a hash of its own bytes; the hash is rebuilt from the stored copy once a session, at its first check (CryptoKit
//   cannot write a hash's state out).
// - After the answer that reaches the file's end, or a `416` of the size held, the wallet computes the file's `etag`
//   over its copy and the tail (the chain's genesis and the ledger era of the first manifest it read, the module, the
//   name) and compares it with the answer's `ETag`.
// - Equal: the tail is appended. Different: nothing is appended and the copy is kept; the manifest of T says whether
//   the chain or the era changed (the update starts again, as at a refusal), else the file is read whole again as of T
//   and must hash to its own answer's `ETag`, and it takes the copy's place.
// - A `416` of a size below the bytes held: the manifest of T, as above; if neither changed, the copy is not the file
//   and nothing new is read.
// - A copy held from a date's pointer, not from byte 0, is not checked; nor is any copy before the wallet knows its
//   chain (a first sync: its update's manifest gives the genesis and era, and the files are checked against it).

import Foundation
import UmbraClient

/// A copy's content hash kept running: the bytes appended since the last digest are hashed, and the digest is read
/// without ending the hash.
public struct RunningHash {
    private var hash = ContentHash()

    public init() {}

    /// Bytes hashed so far.
    public var count: Int { hash.count }

    /// The SHA-256 of `bytes[0..<end]` followed by `tail`. The running hash is caught up to `end` (bytes before it never
    /// change: an append-only copy, or the spend file's full chunks); one past `end` (a copy put back or read again) is
    /// hashed again from the start. `tail` is hashed on a copy of the state.
    public mutating func digest<D: DataProtocol>(_ bytes: [UInt8], upTo end: Int, then tail: D) -> [UInt8] {
        if hash.count > end { hash = ContentHash() }
        if hash.count < end { hash.append(bytes[hash.count..<end]) }
        var copy = hash
        copy.append(tail)
        return copy.digest
    }

    /// The SHA-256 of `bytes`, all of which are hashed into the running hash.
    public mutating func digest(_ bytes: [UInt8]) -> [UInt8] {
        digest(bytes, upTo: bytes.count, then: [UInt8]())
    }
}

/// What a checked tail read did.
public struct TailRead {
    public enum Kind: Sendable {
        /// Append `bytes` (none when nothing is new).
        case append
        /// The copy did not hash to the answer's `ETag` and the file was read whole again: `bytes` take its place.
        case replace
        /// The server's file is shorter than the copy (a server behind another): nothing is appended.
        case behind
    }

    public let kind: Kind
    public let bytes: [UInt8]
    /// The copy's running hash, caught up to what it held.
    public let hash: RunningHash
    /// The answer's `ETag`, when the read checked it.
    public let etag: String?
    /// Whether the copy and the tail were compared with the answer's `ETag` and found equal.
    public let checked: Bool
    /// For the sync's note: what the check found.
    public let word: String
}

/// Reads the tail of `file/<name>` as of `height` (the latest state when nil) after a copy of `held` bytes that begins at
/// the file's byte `heldFrom`, in entries of `align` bytes, and checks it when `context` is given (a copy held from byte
/// 0, of a chain the wallet knows). `identity` reads the manifest of that height and throws `SyncRestart` when its chain
/// or era is not the wallet's; it is called only on a difference or a file shorter than held. Nothing of the wallet is
/// changed: the caller applies what the result says.
public func readTail(_ client: ModuleClient, _ name: String, held: [UInt8], heldFrom: Int = 0, align: Int, context: FileEtagContext?,
                     hash: RunningHash, height: Int? = nil, unchecked: String = "held from a date",
                     identity: () async throws -> Void) async throws -> TailRead {
    var hash = hash
    let tail: FileTail
    do {
        tail = try await client.fileTail(name, from: heldFrom + held.count, align: align, height: height)
    } catch let error as FileShorterThanHeld {
        try await identity()
        return TailRead(kind: .behind, bytes: [], hash: hash, etag: nil, checked: false,
                        word: "\(name) not read: the server's file is \(error.size) bytes, fewer than held")
    }
    guard let context else {
        return TailRead(kind: .append, bytes: tail.bytes, hash: hash, etag: tail.etag, checked: false, word: "\(name) not checked (\(unchecked))")
    }
    guard let etag = tail.etag else {
        return TailRead(kind: .append, bytes: tail.bytes, hash: hash, etag: nil, checked: false, word: "\(name) not checked (no ETag)")
    }
    if try fileEtag(context, contentHash: hash.digest(held, upTo: held.count, then: tail.bytes)) == etag {
        return TailRead(kind: .append, bytes: tail.bytes, hash: hash, etag: etag, checked: true, word: name)
    }
    // A difference: nothing is appended. Another chain or era starts the sync again; else the file is read whole again.
    try await identity()
    let whole = try await client.fileTail(name, from: 0, align: align, height: height)
    guard let wholeEtag = whole.etag, try fileEtag(context, bytes: whole.bytes) == wholeEtag else {
        throw WalletError("file/\(name) read whole does not hash to its ETag")
    }
    if whole.bytes.count < held.count {
        throw WalletError("file/\(name) read whole is \(whole.bytes.count) bytes, fewer than the \(held.count) the wallet held")
    }
    var fresh = RunningHash()
    _ = fresh.digest(whole.bytes)
    return TailRead(kind: .replace, bytes: whole.bytes, hash: fresh, etag: wholeEtag, checked: true,
                    word: "\(name) read whole again (the copy did not hash to the ETag)")
}

/// `readTail` when `read`, else nil: a file an update reads only when the server serves it.
public func readTailIf(_ read: Bool, _ client: ModuleClient, _ name: String, held: [UInt8], heldFrom: Int = 0, align: Int, context: FileEtagContext?,
                       hash: RunningHash, height: Int? = nil, unchecked: String = "held from a date",
                       identity: () async throws -> Void) async throws -> TailRead? {
    guard read else { return nil }
    return try await readTail(client, name, held: held, heldFrom: heldFrom, align: align, context: context, hash: hash, height: height,
                              unchecked: unchecked, identity: identity)
}

/// Checks a copy held from byte 0 against the `etag` the manifest of its height names, with its running hash: the
/// files an update read as of T, against the manifest of T. Throws on a difference; returns the name for the note.
func checkAgainstManifest(_ name: String, _ bytes: [UInt8], _ context: FileEtagContext, _ hash: inout RunningHash, _ manifest: Manifest) throws -> String {
    guard let etag = manifest.names[name]?.etag else { throw WalletError("the manifest of height \(manifest.height) names no etag of \(name)") }
    let computed = try fileEtag(context, contentHash: hash.digest(bytes))
    if computed != etag {
        throw WalletError("file/\(name) as held at height \(manifest.height) does not hash to the etag of its manifest (\(computed) against \(etag))")
    }
    return name
}
