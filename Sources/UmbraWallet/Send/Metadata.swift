// The node's runtime metadata (`state_getMetadata`), read as far as a transaction's submission needs: the type
// registry's variants, each pallet's name, index and calls type, and the extrinsic versions the runtime takes. What the
// web wallet takes from `@polkadot-api/substrate-bindings` 0.21.2 (`decAnyMetadata`, then `unifyMetadata`) for
// `extrinsicFor` (`src/send/node.ts`), for metadata of versions 14 and 15, in the same SCALE layout
// (`dist/codecs/metadata/lookup.js`, `pallets.js`, `v14.js`, `v15.js`). A version 16 metadata, or any other, is
// refused with its version named. The Preprod node answers version 14 (2026-12-01).
//
// What is read and dropped: the docs, the storage entries, the constants, the events and errors; the rest of a version
// 15 metadata after its extrinsic (runtime APIs, outer enums, custom values) is not read at all.

import Foundation
import UmbraClient

/// A type of the registry, as far as `extrinsicFor` looks at it: a variant type's variants, or another kind.
public enum MetadataType: Equatable, Sendable {
    case variant([MetadataVariant])
    case other
}

/// One variant of a variant type: its name, its fields' count and its index.
public struct MetadataVariant: Equatable, Sendable {
    public let name: String
    public let fields: Int
    public let index: UInt8
}

/// A pallet: its name, its index, and the registry's type of its calls (nil: no calls).
public struct MetadataPallet: Equatable, Sendable {
    public let name: String
    public let index: UInt8
    public let calls: Int?
}

/// The metadata as far as it is read.
public struct RuntimeMetadata: Sendable {
    /// 14 or 15.
    public let version: Int
    /// The registry's types by position (`lookup[id]`, as `unifyMetadata`'s array; the registry numbers them in order).
    public let lookup: [MetadataType]
    public let pallets: [MetadataPallet]
    /// The extrinsic versions the runtime takes (`unifyMetadata`'s `extrinsic.version`).
    public let extrinsicVersions: [UInt8]
}

/// A SCALE reader over the metadata's bytes.
struct ScaleReader {
    let bytes: [UInt8]
    var at = 0

    init(_ bytes: [UInt8], at: Int = 0) {
        self.bytes = bytes
        self.at = at
    }

    mutating func u8() throws -> UInt8 {
        guard at < bytes.count else { throw WalletError("the metadata ends at byte \(at), inside a value") }
        defer { at += 1 }
        return bytes[at]
    }

    mutating func u32() throws -> UInt32 {
        let b = try take(4)
        return UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }

    mutating func take(_ n: Int) throws -> [UInt8] {
        guard n >= 0, at + n <= bytes.count else { throw WalletError("the metadata ends at byte \(bytes.count), inside a value of \(n) bytes at \(at)") }
        defer { at += n }
        return Array(bytes[at..<(at + n)])
    }

    /// A SCALE compact integer that fits in 53 bits (a length or a type's number), as the bindings' `compactNumber`.
    mutating func compact() throws -> Int {
        let first = try u8()
        switch first & 3 {
        case 0: return Int(first >> 2)
        case 1: return (Int(first) | Int(try u8()) << 8) >> 2
        case 2: return Int((UInt32(first) | UInt32(try u8()) << 8 | UInt32(try u8()) << 16 | UInt32(try u8()) << 24) >> 2)
        default:
            let length = Int(first >> 2) + 4
            let value = try take(length)
            if value.dropFirst(7).contains(where: { $0 != 0 }) || (value.count > 6 && value[6] > 0x1f) {
                throw WalletError("a compact integer of the metadata is past 2^53")
            }
            return value.prefix(7).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        }
    }

    mutating func str() throws -> String {
        let n = try compact()
        guard let text = String(bytes: try take(n), encoding: .utf8) else { throw WalletError("a text of the metadata is not UTF-8") }
        return text
    }

    mutating func skipBytes() throws { _ = try take(try compact()) }

    mutating func option<T>(_ read: (inout ScaleReader) throws -> T) throws -> T? {
        switch try u8() {
        case 0: return nil
        case 1: return try read(&self)
        case let b: throw WalletError("an option of the metadata starts with \(b)")
        }
    }

    mutating func vector<T>(_ read: (inout ScaleReader) throws -> T) throws -> [T] {
        let n = try compact()
        var out: [T] = []
        out.reserveCapacity(Swift.min(n, 1 << 16))
        for _ in 0..<n { out.append(try read(&self)) }
        return out
    }

    mutating func docs() throws { _ = try vector { try $0.str() } }
}

/// The fields of a composite type or a variant: their count (the names, types and docs are read and dropped).
private func fieldCount(_ r: inout ScaleReader) throws -> Int {
    try r.vector { r in
        _ = try r.option { try $0.str() }
        _ = try r.compact()
        _ = try r.option { try $0.str() }
        try r.docs()
    }.count
}

/// One entry of the type registry (`lookup.js`): its number, path, parameters, definition and docs.
private func registryEntry(_ r: inout ScaleReader) throws -> (id: Int, type: MetadataType) {
    let id = try r.compact()
    try r.docs() // the path: a list of texts
    _ = try r.vector { r in
        _ = try r.str()
        _ = try r.option { try $0.compact() }
    }
    let type: MetadataType
    switch try r.u8() {
    case 0: _ = try fieldCount(&r); type = .other // composite
    case 1: // variant
        type = .variant(try r.vector { r in
            let name = try r.str()
            let fields = try fieldCount(&r)
            let index = try r.u8()
            try r.docs()
            return MetadataVariant(name: name, fields: fields, index: index)
        })
    case 2: _ = try r.compact(); type = .other // sequence
    case 3: _ = try r.u32(); _ = try r.compact(); type = .other // array
    case 4: _ = try r.vector { try $0.compact() }; type = .other // tuple
    case 5: // primitive
        let p = try r.u8()
        if p > 14 { throw WalletError("a primitive type \(p) of the metadata is unknown") }
        type = .other
    case 6: _ = try r.compact(); type = .other // compact
    case 7: _ = try r.compact(); _ = try r.compact(); type = .other // bit sequence
    case let d: throw WalletError("a type definition \(d) of the metadata is unknown")
    }
    try r.docs()
    return (id, type)
}

/// One pallet of a version 14 or 15 metadata (`pallets.js`: `v14Pallet`, `v15Pallet`).
private func pallet(_ r: inout ScaleReader, version: Int) throws -> MetadataPallet {
    let name = try r.str()
    _ = try r.option { r in // storage
        _ = try r.str()
        _ = try r.vector { r in
            _ = try r.str()
            _ = try r.u8()
            switch try r.u8() {
            case 0: _ = try r.compact()
            case 1:
                _ = try r.vector { r in
                    let h = try r.u8()
                    if h > 6 { throw WalletError("a storage hasher \(h) of the metadata is unknown") }
                }
                _ = try r.compact()
                _ = try r.compact()
            case let k: throw WalletError("a storage entry's kind \(k) of the metadata is unknown")
            }
            try r.skipBytes() // the default value
            try r.docs()
        }
    }
    let calls = try r.option { try $0.compact() }
    _ = try r.option { try $0.compact() } // events
    _ = try r.vector { r in // constants
        _ = try r.str()
        _ = try r.compact()
        try r.skipBytes()
        try r.docs()
    }
    _ = try r.option { try $0.compact() } // errors
    let index = try r.u8()
    if version >= 15 { try r.docs() }
    return MetadataPallet(name: name, index: index, calls: calls)
}

/// The metadata from `bytes` that begin with its magic number and version (`metadata.js`'s `metadata`).
private func metadataAt(_ bytes: [UInt8], from start: Int) throws -> RuntimeMetadata {
    var r = ScaleReader(bytes, at: start)
    if try r.u32() != 0x6174_656d { throw WalletError("the metadata does not start with its magic number (\"meta\")") }
    let version = Int(try r.u8())
    guard version == 14 || version == 15 else { throw WalletError("the node's metadata is of version \(version); this client reads versions 14 and 15") }
    let entries = try r.vector { try registryEntry(&$0) }
    for (position, entry) in entries.enumerated() where entry.id != position {
        throw WalletError("the metadata's type \(position) is numbered \(entry.id)")
    }
    let pallets = try r.vector { try pallet(&$0, version: version) }
    let extrinsicVersion: UInt8
    if version == 14 {
        _ = try r.compact()
        extrinsicVersion = try r.u8()
    } else {
        extrinsicVersion = try r.u8()
        for _ in 0..<4 { _ = try r.compact() }
    }
    _ = try r.vector { r in // signed extensions
        _ = try r.str()
        _ = try r.compact()
        _ = try r.compact()
    }
    return RuntimeMetadata(version: version, lookup: entries.map(\.type), pallets: pallets, extrinsicVersions: [extrinsicVersion])
}

/// The metadata of `state_getMetadata`'s bytes, as `decAnyMetadata` reads them: the metadata itself, or wrapped as an
/// `Option<Vec<u8>>`, a `Vec<u8>`, or a compact length followed by a `Vec<u8>` (the runtime API's forms), the first
/// that reads.
public func decodeMetadata(_ bytes: [UInt8]) throws -> RuntimeMetadata {
    var errors: [String] = []
    func attempt(_ start: () throws -> Int) -> RuntimeMetadata? {
        do {
            return try metadataAt(bytes, from: try start())
        } catch {
            errors.append(errorMessage(error))
            return nil
        }
    }
    if let m = attempt({ 0 }) { return m }
    if let m = attempt({ var r = ScaleReader(bytes); guard try r.u8() == 1 else { throw WalletError("not an option") }; _ = try r.compact(); return r.at }) { return m }
    if let m = attempt({ var r = ScaleReader(bytes); _ = try r.compact(); return r.at }) { return m }
    if let m = attempt({ var r = ScaleReader(bytes); _ = try r.compact(); _ = try r.compact(); return r.at }) { return m }
    throw WalletError("the node's metadata does not read: \(errors.first ?? "")")
}

/// The indexes of `Midnight.send_mn_transaction(bytes)`, the call a Midnight transaction travels in, from the metadata,
/// and the check that the runtime takes extrinsics of version 4; refused in the web wallet's words.
public func midnightTransactionCall(_ metadata: RuntimeMetadata) throws -> (pallet: UInt8, call: UInt8) {
    if !metadata.extrinsicVersions.contains(4) {
        throw WalletError("the node takes extrinsics of version \(metadata.extrinsicVersions.map(String.init).joined(separator: ", ")), not 4")
    }
    guard let pallet = metadata.pallets.first(where: { $0.name == "Midnight" }), let calls = pallet.calls else {
        throw WalletError("the node's runtime has no Midnight pallet with calls")
    }
    guard calls < metadata.lookup.count, case let .variant(variants) = metadata.lookup[calls],
          let call = variants.first(where: { $0.name == "send_mn_transaction" }), call.fields == 1 else {
        throw WalletError("the node's Midnight pallet has no send_mn_transaction(bytes) call")
    }
    return (pallet.index, call.index)
}
