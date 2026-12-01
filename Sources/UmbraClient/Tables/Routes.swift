// A sync module's routes as a wallet names them: the manifests, the files, the masks route and the query route, and
// the checks the server makes of a route's parameters. Ported from UmbraDB's `src/private-sync/tables/routes.ts` (the
// routes' inputs; the handlers are the server's) and the paths of the web wallet's `src/net/http.ts`.
//
// - `GET /<module>/manifest`, `GET /<module>/<height>/manifest[?genesis=…]`: the latest manifest, one of the window.
// - `GET /<module>/file/<name>`, by `Range` with `If-Match` the manifest's `etag`: a public file.
// - `POST /<module>/<height>/query/<name>?genesis=…[&counts=…]`: one call, full or short; the answer is the call's
//   answers, `application/octet-stream`.
// - `GET /<module>/<height>/masks/<name>/<table>/<block>?genesis=…`: one column block's masks at that height.
// - Both the query and the masks route require `genesis`, the genesis the wallet's files are of.

/// The type of every answer of the query and masks routes, and of a call's body.
public let octetStream = "application/octet-stream"

/// The most bytes a file route of a sync module answers at once (`FILE_READ_BYTES`).
public let fileReadBytes = 8 * 1024 * 1024

/// The routes of one sync module, as paths after the server's address (no leading slash).
public enum ModuleRoutes {
    /// The latest manifest.
    public static func latestManifest(_ module: SyncModule) -> String { "\(module.rawValue)/manifest" }

    /// The manifest of a height of the window; `genesis` when the wallet knows it.
    public static func manifest(_ module: SyncModule, height: Int, genesis: String? = nil) -> String {
        "\(module.rawValue)/\(height)/manifest" + (genesis.map { "?genesis=\($0)" } ?? "")
    }

    /// A public file, read by `Range` with `If-Match`.
    public static func file(_ module: SyncModule, name: String) -> String { "\(module.rawValue)/file/\(name)" }

    /// One column block's masks at a height.
    public static func masks(_ module: SyncModule, height: Int, name: String, table: Int, block: Int, genesis: String) -> String {
        "\(module.rawValue)/\(maskRoute(height: height, name: name, table: table, block: block))?genesis=\(genesis)"
    }

    /// A call to a name's tables at a height; a short call names its `counts` (`countsParameter`).
    public static func query(_ module: SyncModule, height: Int, name: String, genesis: String, counts: String? = nil) -> String {
        "\(module.rawValue)/\(height)/query/\(name)?genesis=\(genesis)" + (counts.map { "&counts=\($0)" } ?? "")
    }

    /// The core's ledger parameters route (`common/parameters.md`).
    public static let parameters = "core-ledger-parameters/v1/parameters"

    /// The `Range` header of bytes [start, end).
    public static func range(_ bytes: Range<Int>) -> String { "bytes=\(bytes.lowerBound)-\(bytes.upperBound - 1)" }

    /// The `If-Match` header of an etag.
    public static func ifMatch(_ etag: String) -> String { "\"\(etag)\"" }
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
