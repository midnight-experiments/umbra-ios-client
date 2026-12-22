// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// A sync module's routes as a wallet names them: the manifests, the files, the masks route and the query route, and
// the checks the server makes of a route's parameters. Ported from UmbraDB's `src/private-sync/tables/routes.ts` (the
// routes' inputs; the handlers are the server's) and the paths of the web wallet's `src/net/http.ts`.
//
// A module's routes are served under its area (`SyncModule.area`): `/shielded/…` for `mod-shielded`, `/dust/…` for
// `mod-dust`. The module's name is not part of a path.
//
// - `GET /<area>/manifest`, `GET /<area>/<height>/manifest[?genesis=…]`: the latest manifest, one of the window.
// - `GET /<area>/<height>/file/<name>`, by `Range`: a public file as it was published at a height of the window, read
//   by its tail (`bytes=<held>-`, no precondition) or by a closed range (`common/public-files.md`, "Every file at one
//   height"). `GET /<area>/file/<name>` is the file at the latest height: a wallet asks it only for the server's
//   height, from a range no file reaches.
// - `POST /<area>/<height>/query/<name>?genesis=…[&counts=…]`: one call, full or short; the answer is the call's
//   answers, `application/octet-stream`.
// - `GET /<area>/<height>/masks/<name>/<table>/<block>?genesis=…`: one column block's masks at that height.
// - Both the query and the masks route require `genesis`, the genesis the wallet's files are of.
// - `GET /chain/parameters`: the ledger parameters, of the chain area.

import Foundation

/// The type of every answer of the query and masks routes, and of a call's body.
public let octetStream = "application/octet-stream"

/// The most bytes a file route of a sync module answers at once (`FILE_READ_BYTES`).
public let fileReadBytes = 8 * 1024 * 1024

/// The routes of one sync module, as paths after the server's address (no leading slash), under the module's area.
public enum ModuleRoutes {
    /// The latest manifest: never read by an update or a sync (their manifest is of the height their files are at).
    public static func latestManifest(_ module: SyncModule) -> String { "\(module.area)/manifest" }

    /// The manifest of a height of the window; `genesis` when the wallet knows it.
    public static func manifest(_ module: SyncModule, height: Int, genesis: String? = nil) -> String {
        "\(module.area)/\(height)/manifest" + (genesis.map { "?genesis=\($0)" } ?? "")
    }

    /// A public file, read by `Range`: as of `height` when given, else at the latest height.
    public static func file(_ module: SyncModule, name: String, height: Int? = nil) -> String {
        height.map { "\(module.area)/\($0)/file/\(name)" } ?? "\(module.area)/file/\(name)"
    }

    /// A range no file reaches (2^50 bytes on): what the latest file route answers `416` to, with the server's height.
    public static let beyondEveryFile = "bytes=\(1 << 50)-"

    /// One column block's masks at a height.
    public static func masks(_ module: SyncModule, height: Int, name: String, table: Int, block: Int, genesis: String) -> String {
        "\(module.area)/\(maskRoute(height: height, name: name, table: table, block: block))?genesis=\(genesis)"
    }

    /// A call to a name's tables at a height; a short call names its `counts` (`countsParameter`).
    public static func query(_ module: SyncModule, height: Int, name: String, genesis: String, counts: String? = nil) -> String {
        "\(module.area)/\(height)/query/\(name)?genesis=\(genesis)" + (counts.map { "&counts=\($0)" } ?? "")
    }

    /// The ledger parameters route, `GET /chain/parameters` (`common/parameters.md`).
    public static let parameters = "chain/parameters"

    /// The `Range` header of bytes [start, end).
    public static func range(_ bytes: Range<Int>) -> String { "bytes=\(bytes.lowerBound)-\(bytes.upperBound - 1)" }

    /// The `Range` header of the bytes from `start` to the file's end: a tail read.
    public static func range(from start: Int) -> String { "bytes=\(start)-" }

    /// The `If-Match` header of an etag.
    public static func ifMatch(_ etag: String) -> String { "\"\(etag)\"" }
}

/// A `Content-Range` header of a byte range (RFC 9110, 14.4): `bytes <first>-<last>/<size>` on a `206`, or
/// `bytes */<size>` on a `416`. The size is nil when the server wrote `*` (unknown).
public struct ContentRange: Hashable, Sendable {
    /// The first and last byte the answer holds; nil for `bytes */<size>`.
    public let first: Int?
    public let last: Int?
    public let size: Int?

    /// Reads a header's value; nil for one that is not a byte range of this form.
    public init?(_ text: String?) {
        guard let text else { return nil }
        let value = text.trimmingCharacters(in: .whitespaces)
        guard value.lowercased().hasPrefix("bytes ") else { return nil }
        let rest = value.dropFirst("bytes ".count).trimmingCharacters(in: .whitespaces)
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        func number(_ s: Substring) -> Int? {
            guard !s.isEmpty, s.utf8.count <= 16, s.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
            return Int(s)
        }
        if parts[1] == "*" { size = nil } else if let n = number(parts[1]) { size = n } else { return nil }
        if parts[0] == "*" {
            guard size != nil else { return nil }
            first = nil
            last = nil
        } else {
            let ends = parts[0].split(separator: "-", omittingEmptySubsequences: false)
            guard ends.count == 2, let a = number(ends[0]), let b = number(ends[1]), a <= b else { return nil }
            if let size, b >= size { return nil }
            first = a
            last = b
        }
    }
}

/// The opaque tag of a strong `ETag` header, without its quotes; nil for no header, a weak tag (`W/"…"`), which a
/// file's `etag` never is, or a value that is not one tag (a quote inside: `"a", "b"`; spec 00105, C1).
public func entityTag(_ header: String?) -> String? {
    guard let header else { return nil }
    let value = header.trimmingCharacters(in: .whitespaces)
    guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return nil }
    let tag = value.dropFirst().dropLast()
    return tag.contains("\"") ? nil : String(tag)
}

/// The inputs of the query and masks routes, checked as the server's schema checks them.
public enum RouteInput {
    /// Why a `genesis` parameter is refused (64 lower-case hex digits), or nil.
    public static func genesisProblem(_ genesis: String) -> String? {
        Bytes.isLowerHex(genesis, bytes: 32) ? nil : "64 lower-case hex digits"
    }

    /// Why a name is refused (1 to 64 characters), or nil.
    public static func nameProblem(_ name: String) -> String? {
        (1...64).contains(name.utf16.count) ? nil : "a name of 1 to 64 characters"
    }

    /// The counts a short call's `counts` parameter names: whole numbers without leading zeros, at most 9 digits each,
    /// between commas, at most 64 of them and 512 characters; nil for a text the route refuses.
    public static func counts(_ text: String) -> [Int]? {
        guard text.utf8.count <= 512 else { return nil }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard (1...64).contains(parts.count) else { return nil }
        var counts: [Int] = []
        for part in parts {
            let digits = Array(part.utf8)
            guard (1...9).contains(digits.count), digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }),
                  digits.count == 1 || digits[0] != UInt8(ascii: "0"), let value = Int(part) else { return nil }
            counts.append(value)
        }
        return counts
    }
}
