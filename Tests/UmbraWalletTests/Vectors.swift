// Where UmbraDB's client vectors are for the wallet's tests: `UMBRADB_VECTORS` when set, else the copy vendored in this
// repository (`vendor/umbradb/test/private-sync/vectors/`); and their JSON read with Foundation.
import Foundation
import UmbraClient

func vectorURL(_ path: String) -> URL {
    let root: URL
    if let given = ProcessInfo.processInfo.environment["UMBRADB_VECTORS"] {
        root = URL(fileURLWithPath: given, isDirectory: true)
    } else {
        root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("vendor/umbradb/test/private-sync/vectors", isDirectory: true)
    }
    return root.appendingPathComponent(path)
}

func vectorData(_ path: String) throws -> Data { try Data(contentsOf: vectorURL(path)) }

func vectorJSON(_ path: String) throws -> JSONValue { try JSON.value(String(decoding: try vectorData(path), as: UTF8.self)) }

func hexBytes(_ value: JSONValue?) throws -> [UInt8] {
    guard let text = value?.string else { throw Failure("not a hex string: \(String(describing: value))") }
    return try Bytes.fromHex(text)
}
