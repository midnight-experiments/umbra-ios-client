// The test helpers: where UmbraDB's client vectors are (`vendor/umbradb/test/private-sync/vectors/`, or
// `UMBRADB_VECTORS`), reading them as JSON with exact numbers, comparing JSON as `toEqual` does (an object's keys in any
// order), and reading an HTTP exchange in the vectors' text format (`binary-routes.md`, "Vectors").

import Foundation
import UmbraClient
import XCTest

enum Vectors {
    /// The vectors folder: `UMBRADB_VECTORS` when set, else the copy vendored in this repository.
    static let root: URL = {
        if let given = ProcessInfo.processInfo.environment["UMBRADB_VECTORS"] { return URL(fileURLWithPath: given, isDirectory: true) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("vendor/umbradb/test/private-sync/vectors", isDirectory: true)
    }()

    static func url(_ path: String) -> URL { root.appendingPathComponent(path) }

    static func data(_ path: String) throws -> Data { try Data(contentsOf: url(path)) }

    static func bytes(_ path: String) throws -> [UInt8] { [UInt8](try data(path)) }

    static func text(_ path: String) throws -> String { String(decoding: try data(path), as: UTF8.self) }

    static func json(_ path: String) throws -> JSONValue { try JSON.value(try text(path)) }

    /// The files of a folder of the vectors, sorted.
    static func files(_ folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url(folder).path).sorted()
    }
}

/// A JSON value built in a test.
func j(_ value: Int) -> JSONValue { .number(JSONNumber(value)) }
func j(_ value: String) -> JSONValue { .string(value) }
func j(_ value: Bool) -> JSONValue { .bool(value) }
func j(_ values: [Int]) -> JSONValue { .array(values.map(j)) }
func j(_ range: Range<Int>) -> JSONValue { j([range.lowerBound, range.upperBound]) }
func j(_ members: KeyValuePairs<String, JSONValue>) -> JSONValue { .object(members.map { ($0.key, $0.value) }) }

/// Whether two JSON values are equal as `toEqual` compares them: an object's keys in any order.
func sameJSON(_ a: JSONValue, _ b: JSONValue) -> Bool {
    switch (a, b) {
    case let (.object(x), .object(y)):
        let left = Dictionary(x, uniquingKeysWith: { _, last in last })
        let right = Dictionary(y, uniquingKeysWith: { _, last in last })
        return left.count == right.count && left.allSatisfy { key, value in right[key].map { sameJSON(value, $0) } ?? false }
    case let (.array(x), .array(y)):
        return x.count == y.count && zip(x, y).allSatisfy(sameJSON)
    default:
        return a == b
    }
}

/// Asserts two JSON values are equal as `toEqual` compares them, naming the case.
func assertSameJSON(_ computed: JSONValue, _ vector: JSONValue, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(sameJSON(computed, vector), "\(what): computed \(computed.compactText), the vector holds \(vector.compactText)", file: file, line: line)
}

/// The JSON value of a vector field that is an array of integers.
func ints(_ value: JSONValue?) -> [Int] { value?.array?.compactMap(\.int) ?? [] }

/// One side of an HTTP exchange: its head's lines (request or status line first) and its body.
struct ExchangeSide {
    let head: [String]
    let body: [UInt8]

    /// A header's value, its name compared in any case.
    func header(_ name: String) -> String? {
        head.dropFirst().first { $0.lowercased().hasPrefix(name.lowercased() + ":") }
            .map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) }
    }

    /// The status of a response's status line.
    var status: Int? { head.first.flatMap { Int($0.split(separator: " ")[1]) } }
}

/// An HTTP exchange of the vectors: what it shows, the request as a client sends it, and the answer.
struct Exchange {
    let about: String
    let request: ExchangeSide
    let response: ExchangeSide

    /// Reads a vector file's text, as `test/private-sync/http-vectors.ts` reads it.
    static func read(_ text: String) throws -> Exchange {
        var lines = text.hasSuffix("\n") ? Array(text.dropLast().split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
                                         : text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let first = lines.isEmpty ? "" : lines.removeFirst()
        let about = first.hasPrefix("# ") ? String(first.dropFirst(2)) : first
        func side(_ name: String) throws -> ExchangeSide {
            guard !lines.isEmpty, lines.removeFirst() == name else { throw Failure("a vector's \(name) section is missing") }
            var head: [String] = []
            while true {
                guard !lines.isEmpty else { throw Failure("a vector's \(name) head does not end") }
                let line = lines.removeFirst()
                if line.isEmpty { break }
                head.append(line)
            }
            let bodyLine = lines.isEmpty ? "" : lines.removeFirst()
            let parts = bodyLine.split(separator: " ")
            guard parts.count >= 2, parts[0] == "BODY", let length = Int(parts[1]) else { throw Failure("a vector's \(name) has no BODY line") }
            let isText = parts.count == 3 && parts[2] == "text"
            var written: [String] = []
            while let next = lines.first, next != "RESPONSE" { written.append(lines.removeFirst()) }
            let body = isText ? Array(written.joined(separator: "\n").unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
                              : try Bytes.fromHex(written.joined())
            guard body.count == length else { throw Failure("a vector's \(name) body is \(body.count) bytes, not \(length)") }
            return ExchangeSide(head: head, body: body)
        }
        return Exchange(about: about, request: try side("REQUEST"), response: try side("RESPONSE"))
    }
}
