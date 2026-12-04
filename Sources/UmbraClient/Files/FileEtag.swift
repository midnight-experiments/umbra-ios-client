// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The `etag` of a public file: what the manifest names for the file and the file route sends as `ETag`. It hashes the
// file's identity with its content hash (the SHA-256 of its bytes), so a wallet holding the file from its first byte
// computes it again over its own copy, and a copy of another chain, another ledger era, another module or another file
// gives another value. Ported from UmbraDB's `src/private-sync/tables/files/etag.ts` (`docs/private-sync/common/
// public-files.md`, "The `etag`"):
//
// ```
// etag = hex( SHA-256( "umbradb-file-etag-1"      19 ASCII bytes
//                    ‖ 0x00
//                    ‖ genesis                    32 bytes
//                    ‖ era                        8 bytes, unsigned, little-endian
//                    ‖ length(module) ‖ module    unsigned LEB128, then ASCII
//                    ‖ length(name)   ‖ name      unsigned LEB128, then ASCII
//                    ‖ content hash ) )           32 bytes
// ```
//
// `era` is the manifest's `eraFirstHeight`, and 0 for a module whose manifest has none (`mod-shielded`). A length is
// unsigned LEB128, which under 128 is one byte holding the length; a name is at most 64 characters (`isName`), so each
// length is written here as that one byte. Only the content hash depends on the file's size: `ContentHash` keeps it
// running, so a wallet that appends a tail hashes the tail's bytes alone, then about a hundred bytes around the hash.

import CryptoKit
import Foundation

/// The bytes the hash begins with, before a zero byte.
public let fileEtagDomain = "umbradb-file-etag-1"

/// Who a file is: what its `etag` hashes beside its content hash.
public struct FileEtagContext: Hashable, Sendable {
    /// The chain's genesis hash, 64 lower-case hex digits: the manifest's `genesis`.
    public let genesis: String
    /// The manifest's `eraFirstHeight`; 0 for a module whose manifest has none.
    public let era: Int
    /// The module's name: `mod-shielded`, `mod-dust`.
    public let module: String
    /// The file's name, as the file route names it: `commitments`, `spends-chunks`, …
    public let name: String

    public init(genesis: String, era: Int, module: String, name: String) {
        self.genesis = genesis
        self.era = era
        self.module = module
        self.name = name
    }
}

/// A file's SHA-256 kept running: bytes appended are hashed once, and the digest so far is read without ending it.
public struct ContentHash {
    private var hasher = SHA256()
    /// The bytes hashed so far.
    public private(set) var count = 0

    public init() {}

    /// The running hash of `bytes`.
    public init<D: DataProtocol>(of bytes: D) {
        append(bytes)
    }

    /// Hashes bytes appended at the end.
    public mutating func append<D: DataProtocol>(_ bytes: D) {
        hasher.update(data: bytes)
        count += bytes.count
    }

    /// The SHA-256 of every byte appended so far; the hash goes on.
    public var digest: [UInt8] { Array(hasher.finalize()) }
}

/// A module's or a file's name: lower-case letters, digits and dashes, at most 64, not beginning with a dash.
private func isName(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard let first = bytes.first, bytes.count <= 64, first != UInt8(ascii: "-") else { return false }
    return bytes.allSatisfy { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) || $0 == UInt8(ascii: "-") }
}

/// The bytes the `etag` of a file of `context` whose bytes hash to `contentHash` is the SHA-256 of. Throws a `RangeError`
/// for a context or a hash the server's function refuses.
public func fileEtagInput(_ context: FileEtagContext, contentHash: [UInt8]) throws -> [UInt8] {
    guard Bytes.isLowerHex(context.genesis, bytes: 32) else { throw RangeError("a file etag's genesis is 64 lower-case hex digits") }
    guard context.era >= 0, context.era <= maxSafeInteger else { throw RangeError("a file etag's era is a whole number, not \(context.era)") }
    guard isName(context.module) else { throw RangeError("a file etag's module is lower-case letters, digits and dashes, not \"\(context.module)\"") }
    guard isName(context.name) else { throw RangeError("a file etag's name is lower-case letters, digits and dashes, not \"\(context.name)\"") }
    guard contentHash.count == 32 else { throw RangeError("a file's content hash is 32 bytes, got \(contentHash.count)") }
    var out = Bytes.ascii(fileEtagDomain)
    out.append(0)
    out += try Bytes.fromHex(context.genesis, length: 32)
    out += Bytes.littleEndian(UInt64(context.era), count: 8)
    out.append(UInt8(context.module.utf8.count))
    out += Bytes.ascii(context.module)
    out.append(UInt8(context.name.utf8.count))
    out += Bytes.ascii(context.name)
    out += contentHash
    return out
}

/// The `etag` of a file of `context` whose bytes hash to `contentHash`, lower-case hex.
public func fileEtag(_ context: FileEtagContext, contentHash: [UInt8]) throws -> String {
    Bytes.sha256Hex(try fileEtagInput(context, contentHash: contentHash))
}

/// The `etag` of a file of `context` whose content hash runs in `hash`.
public func fileEtag(_ context: FileEtagContext, hash: ContentHash) throws -> String {
    try fileEtag(context, contentHash: hash.digest)
}

/// The `etag` of a file of `context` holding `bytes`.
public func fileEtag<D: DataProtocol>(_ context: FileEtagContext, bytes: D) throws -> String {
    try fileEtag(context, contentHash: Bytes.sha256(bytes))
}

/// The `etag` of the file `name` of `module` holding `bytes`, on the chain of `genesis` in the era from `era`.
public func fileEtag<D: DataProtocol>(genesis: String, era: Int, module: String, name: String, bytes: D) throws -> String {
    try fileEtag(FileEtagContext(genesis: genesis, era: era, module: module, name: name), bytes: bytes)
}

/// The `etag` of the file `name` of `module` whose content hash runs in `hash`.
public func fileEtag(genesis: String, era: Int, module: String, name: String, hash: ContentHash) throws -> String {
    try fileEtag(FileEtagContext(genesis: genesis, era: era, module: module, name: name), hash: hash)
}
