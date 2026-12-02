// A public file read by its tail and checked against the `ETag` of the answer that reached its end (UmbraDB's
// `docs/private-sync/common/public-files.md`, "Reading a file's tail" and "Checking a copy against the `ETag`"):
//
// - A copy held from the file's first byte has its content hash kept running beside it (`RunningHash`), so a tail costs
//   a hash of its own bytes; the hash is rebuilt from the stored copy once a session, at its first check (CryptoKit
//   cannot write a hash's state out).
// - After the answer that reaches the file's end, or a `416` of the size held, the wallet computes the file's `etag`
//   over its copy and the tail (the chain's genesis and the ledger era of the first manifest it read, the module, the
//   name) and compares it with the answer's `ETag`.
// - Equal: the tail is appended. Different: nothing is appended and the copy is kept; the latest manifest says whether
//   the chain or the era changed (the sync starts again, as at a refusal), else the file is read whole again and must
//   hash to its own answer's `ETag`, and it takes the copy's place.
// - A `416` of a size below the bytes held: the manifest, as above; if neither changed, the server is behind another
//   and nothing new is read from it.
// - A copy held from a date's pointer, not from byte 0, is not checked.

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

/// Reads the tail of `file/<name>` after a copy of `held` bytes that begins at the file's byte `heldFrom`, in entries of
/// `align` bytes, and checks it when `context` is given (a copy held from byte 0). `identity` reads the latest manifest
/// and throws `SyncRestart` when its chain or era is not the wallet's; it is called only on a difference or a file
/// shorter than held. Nothing of the wallet is changed: the caller applies what the result says.
public func readTail(_ client: ModuleClient, _ name: String, held: [UInt8], heldFrom: Int = 0, align: Int, context: FileEtagContext?,
                     hash: RunningHash, identity: () async throws -> Void) async throws -> TailRead {
    var hash = hash
    let tail: FileTail
    do {
        tail = try await client.fileTail(name, from: heldFrom + held.count, align: align)
    } catch let error as FileShorterThanHeld {
        try await identity()
        return TailRead(kind: .behind, bytes: [], hash: hash, etag: nil, checked: false,
                        word: "\(name) not read: the server's file is \(error.size) bytes, fewer than held")
    }
    guard let context else {
        return TailRead(kind: .append, bytes: tail.bytes, hash: hash, etag: tail.etag, checked: false, word: "\(name) not checked (held from a date)")
    }
    guard let etag = tail.etag else {
        return TailRead(kind: .append, bytes: tail.bytes, hash: hash, etag: nil, checked: false, word: "\(name) not checked (no ETag)")
    }
    if try fileEtag(context, contentHash: hash.digest(held, upTo: held.count, then: tail.bytes)) == etag {
        return TailRead(kind: .append, bytes: tail.bytes, hash: hash, etag: etag, checked: true, word: name)
    }
    // A difference: nothing is appended. Another chain or era starts the sync again; else the file is read whole again.
    try await identity()
    let whole = try await client.fileTail(name, from: 0, align: align)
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

/// `readTail` when `read`, else nil: a file a sync reads only when the server serves it.
public func readTailIf(_ read: Bool, _ client: ModuleClient, _ name: String, held: [UInt8], heldFrom: Int = 0, align: Int, context: FileEtagContext?,
                       hash: RunningHash, identity: () async throws -> Void) async throws -> TailRead? {
    guard read else { return nil }
    return try await readTail(client, name, held: held, heldFrom: heldFrom, align: align, context: context, hash: hash, identity: identity)
}

/// Whether a copy held from byte 0 hashes to an `etag` (a manifest's, for a file read under it), with its running hash.
func copyMatches(_ bytes: [UInt8], _ context: FileEtagContext, etag: String, hash: inout RunningHash) throws -> Bool {
    try fileEtag(context, contentHash: hash.digest(bytes)) == etag
}
