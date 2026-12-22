// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// JSON as the client library reads and writes it: a strict parser that keeps each object's keys in their order, keeps a
// number's text so an integer is read exactly, and names every key written twice in one object; and a compact writer
// that writes keys in the order given, as `JSON.stringify` does. Foundation's parser keeps neither the order nor the
// keys written twice, which the manifest's checks need.

/// A JSON number: its text as written, read as an integer or a double.
public struct JSONNumber: Equatable, Sendable {
    /// The number's text, as written in the document (or as the writer writes it).
    public let text: String

    public init(text: String) { self.text = text }

    public init(_ value: Int) { self.text = String(value) }

    public init(_ value: Double) { self.text = JSONNumber.write(value) }

    /// The number as JavaScript reads it.
    public var double: Double { Double(text) ?? .nan }

    /// The number as an integer when JavaScript reads it as a safe integer (`Number.isSafeInteger`); nil otherwise.
    public var safeInteger: Int? {
        if !text.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) {
            // By its magnitude: the smallest `Int` has no absolute value.
            guard let value = Int(text), value.magnitude <= UInt(maxSafeInteger) else { return nil }
            return value
        }
        let value = double
        guard value.isFinite, value == value.rounded(), abs(value) <= Double(maxSafeInteger) else { return nil }
        return Int(value)
    }

    /// A double as JavaScript's `String(number)` writes it: a whole number below 10^21 with no fraction or exponent
    /// (exact below 2^53; from there the shortest digits that read back the same, padded with zeros), anything else in
    /// its shortest form.
    static func write(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 9007199254740992 { return String(Int64(value)) }
        if value == value.rounded(), abs(value) < 1e21 { return (value < 0 ? "-" : "") + wholeDigits(value.magnitude) }
        var text = "\(value)"
        if let e = text.firstIndex(of: "e"), text[text.index(after: e)] != "-", text[text.index(after: e)] != "+" {
            text.insert("+", at: text.index(after: e))
        }
        return text
    }

    /// A whole number from 2^53 to 10^21: Swift's shortest digits that read back the same (as `description` gives them,
    /// in either of its forms), padded with zeros to the decimal point.
    private static func wholeDigits(_ value: Double) -> String {
        var text = "\(value)"
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = Int(text[text.index(after: e)...]) ?? 0
            text = String(text[..<e])
        }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let digits = parts.joined()
        // The digits after the point are zeros: the value is whole.
        let point = parts[0].count + exponent
        return digits.count >= point ? String(digits.prefix(point)) : digits + String(repeating: "0", count: point - digits.count)
    }
}

/// A JSON value. An object keeps its keys in the order written.
public indirect enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(JSONNumber)
    case string(String)
    case array([JSONValue])
    case object([(String, JSONValue)])

    public static func == (a: JSONValue, b: JSONValue) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.bool(x), .bool(y)): return x == y
        case let (.number(x), .number(y)): return x.text == y.text || (x.double == y.double && !x.double.isNaN)
        case let (.string(x), .string(y)): return x == y
        case let (.array(x), .array(y)): return x == y
        case let (.object(x), .object(y)): return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    /// The value of `key` in an object (the last one written, as `JSON.parse` keeps); nil when absent or not an object.
    public subscript(key: String) -> JSONValue? {
        guard case let .object(members) = self else { return nil }
        return members.last(where: { $0.0 == key })?.1
    }

    /// The element `index` of an array.
    public subscript(index: Int) -> JSONValue? {
        guard case let .array(items) = self, index >= 0, index < items.count else { return nil }
        return items[index]
    }

    public var string: String? { if case let .string(s) = self { return s } else { return nil } }
    public var bool: Bool? { if case let .bool(b) = self { return b } else { return nil } }
    public var number: JSONNumber? { if case let .number(n) = self { return n } else { return nil } }
    /// A safe integer, as `z.int()` takes it.
    public var int: Int? { number?.safeInteger }
    public var double: Double? { number?.double }
    public var array: [JSONValue]? { if case let .array(a) = self { return a } else { return nil } }
    public var members: [(String, JSONValue)]? { if case let .object(m) = self { return m } else { return nil } }
    public var isNull: Bool { if case .null = self { return true } else { return false } }

    /// The object's keys in their order.
    public var keys: [String]? { members?.map(\.0) }

    /// The value as compact JSON, keys in their order, as `JSON.stringify` writes it.
    public var compactText: String {
        var out = ""
        write(to: &out, indent: nil, depth: 0)
        return out
    }

    /// The value as JSON indented by `spaces`, as `JSON.stringify(value, null, spaces)` writes it.
    public func indentedText(spaces: Int) -> String {
        var out = ""
        write(to: &out, indent: String(repeating: " ", count: spaces), depth: 0)
        return out
    }

    private func write(to out: inout String, indent: String?, depth: Int) {
        switch self {
        case .null: out += "null"
        case let .bool(b): out += b ? "true" : "false"
        case let .number(n): out += n.text
        case let .string(s): JSONValue.writeString(s, to: &out)
        case let .array(items):
            if items.isEmpty { out += "[]"; return }
            out += "["
            for (i, item) in items.enumerated() {
                if i > 0 { out += "," }
                if let indent { out += "\n" + String(repeating: indent, count: depth + 1) }
                item.write(to: &out, indent: indent, depth: depth + 1)
            }
            if let indent { out += "\n" + String(repeating: indent, count: depth) }
            out += "]"
        case let .object(members):
            if members.isEmpty { out += "{}"; return }
            out += "{"
            for (i, (key, value)) in members.enumerated() {
                if i > 0 { out += "," }
                if let indent { out += "\n" + String(repeating: indent, count: depth + 1) }
                JSONValue.writeString(key, to: &out)
                out += indent == nil ? ":" : ": "
                value.write(to: &out, indent: indent, depth: depth + 1)
            }
            if let indent { out += "\n" + String(repeating: indent, count: depth) }
            out += "}"
        }
    }

    private static func writeString(_ s: String, to out: inout String) {
        out += "\""
        for unit in s.unicodeScalars {
            switch unit {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if unit.value < 0x20 {
                    let hex = String(unit.value, radix: 16)
                    out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                } else {
                    out.unicodeScalars.append(unit)
                }
            }
        }
        out += "\""
    }
}

/// A text that is not JSON.
public struct JSONSyntaxError: Error, CustomStringConvertible, Equatable, Sendable {
    public let message: String
    public var description: String { message }
}

/// What a parse found: the value, and every key written more than once in one object, by path (`commitments.entries`).
public struct ParsedJSON: Sendable {
    public let value: JSONValue
    /// The paths of the keys written twice, in the order met: a path is the keys from the top, joined by dots, an
    /// array adding nothing (as the TypeScript's `keysWrittenTwice` names them).
    public let keysWrittenTwice: [String]
}

/// The strict JSON parser (RFC 8259, as `JSON.parse` takes it).
public enum JSON {
    /// Parses `text`; throws a `JSONSyntaxError` for anything but one JSON value with white space around it.
    public static func parse(_ text: String) throws -> ParsedJSON {
        var parser = Parser(bytes: Array(text.utf8))
        parser.skipSpace()
        let value = try parser.value(path: "")
        parser.skipSpace()
        if parser.at != parser.bytes.count { throw parser.error("unexpected text after the value") }
        return ParsedJSON(value: value, keysWrittenTwice: parser.twice)
    }

    /// Parses `text` and returns its value.
    public static func value(_ text: String) throws -> JSONValue {
        try parse(text).value
    }

    private struct Parser {
        let bytes: [UInt8]
        var at = 0
        var twice: [String] = []

        init(bytes: [UInt8]) { self.bytes = bytes }

        func error(_ what: String) -> JSONSyntaxError {
            JSONSyntaxError(message: "\(what) at byte \(at)")
        }

        mutating func skipSpace() {
            while at < bytes.count, [0x20, 0x09, 0x0a, 0x0d].contains(bytes[at]) { at += 1 }
        }

        mutating func expect(_ literal: String) throws {
            let want = Array(literal.utf8)
            guard at + want.count <= bytes.count, Array(bytes[at..<at + want.count]) == want else { throw error("expected \(literal)") }
            at += want.count
        }

        mutating func value(path: String) throws -> JSONValue {
            guard at < bytes.count else { throw error("unexpected end") }
            switch bytes[at] {
            case UInt8(ascii: "{"): return try object(path: path)
            case UInt8(ascii: "["): return try array(path: path)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try expect("true"); return .bool(true)
            case UInt8(ascii: "f"): try expect("false"); return .bool(false)
            case UInt8(ascii: "n"): try expect("null"); return .null
            default: return .number(try number())
            }
        }

        mutating func object(path: String) throws -> JSONValue {
            at += 1
            var members: [(String, JSONValue)] = []
            var seen = Set<String>()
            skipSpace()
            if at < bytes.count, bytes[at] == UInt8(ascii: "}") { at += 1; return .object(members) }
            while true {
                skipSpace()
                guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") else { throw error("expected a key") }
                let key = try string()
                let keyPath = path.isEmpty ? key : "\(path).\(key)"
                if seen.contains(key) { twice.append(keyPath) }
                seen.insert(key)
                skipSpace()
                guard at < bytes.count, bytes[at] == UInt8(ascii: ":") else { throw error("expected a colon") }
                at += 1
                skipSpace()
                members.append((key, try value(path: keyPath)))
                skipSpace()
                guard at < bytes.count else { throw error("an object does not end") }
                if bytes[at] == UInt8(ascii: ",") { at += 1; continue }
                if bytes[at] == UInt8(ascii: "}") { at += 1; return .object(members) }
                throw error("expected a comma or the end of an object")
            }
        }

        mutating func array(path: String) throws -> JSONValue {
            at += 1
            var items: [JSONValue] = []
            skipSpace()
            if at < bytes.count, bytes[at] == UInt8(ascii: "]") { at += 1; return .array(items) }
            while true {
                skipSpace()
                items.append(try value(path: path))
                skipSpace()
                guard at < bytes.count else { throw error("an array does not end") }
                if bytes[at] == UInt8(ascii: ",") { at += 1; continue }
                if bytes[at] == UInt8(ascii: "]") { at += 1; return .array(items) }
                throw error("expected a comma or the end of an array")
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard at + 4 <= bytes.count else { throw error("a \\u escape is cut short") }
            var value: UInt32 = 0
            for _ in 0..<4 {
                let c = bytes[at]
                let digit: UInt32
                switch c {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt32(c - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt32(c - UInt8(ascii: "a") + 10)
                case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt32(c - UInt8(ascii: "A") + 10)
                default: throw error("not a hex digit in a \\u escape")
                }
                value = value << 4 | digit
                at += 1
            }
            return value
        }

        mutating func string() throws -> String {
            at += 1
            var out: [UInt8] = []
            var scalars = String.UnicodeScalarView()
            func flush() {
                if !out.isEmpty {
                    scalars.append(contentsOf: String(decoding: out, as: UTF8.self).unicodeScalars)
                    out.removeAll(keepingCapacity: true)
                }
            }
            while true {
                guard at < bytes.count else { throw error("a string does not end") }
                let c = bytes[at]
                if c == UInt8(ascii: "\"") { at += 1; break }
                if c < 0x20 { throw error("a control character in a string") }
                if c != UInt8(ascii: "\\") { out.append(c); at += 1; continue }
                at += 1
                guard at < bytes.count else { throw error("an escape does not end") }
                let e = bytes[at]
                at += 1
                switch e {
                case UInt8(ascii: "\""): out.append(e)
                case UInt8(ascii: "\\"): out.append(e)
                case UInt8(ascii: "/"): out.append(e)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0c)
                case UInt8(ascii: "n"): out.append(0x0a)
                case UInt8(ascii: "r"): out.append(0x0d)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "u"):
                    flush()
                    var code = try hex4()
                    if (0xd800..<0xdc00).contains(code), at + 1 < bytes.count, bytes[at] == UInt8(ascii: "\\"), bytes[at + 1] == UInt8(ascii: "u") {
                        let save = at
                        at += 2
                        let low = try hex4()
                        if (0xdc00..<0xe000).contains(low) {
                            code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00)
                        } else {
                            at = save
                        }
                    }
                    scalars.append(Unicode.Scalar(code) ?? "\u{FFFD}")
                default: throw error("an unknown escape")
                }
            }
            flush()
            return String(scalars)
        }

        mutating func number() throws -> JSONNumber {
            let start = at
            if at < bytes.count, bytes[at] == UInt8(ascii: "-") { at += 1 }
            func digits() -> Int {
                let from = at
                while at < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[at]) { at += 1 }
                return at - from
            }
            guard at < bytes.count else { throw error("a number does not end") }
            if bytes[at] == UInt8(ascii: "0") {
                at += 1
            } else if digits() == 0 {
                throw error("unexpected character")
            }
            if at < bytes.count, bytes[at] == UInt8(ascii: ".") {
                at += 1
                if digits() == 0 { throw error("a fraction without digits") }
            }
            if at < bytes.count, bytes[at] == UInt8(ascii: "e") || bytes[at] == UInt8(ascii: "E") {
                at += 1
                if at < bytes.count, bytes[at] == UInt8(ascii: "+") || bytes[at] == UInt8(ascii: "-") { at += 1 }
                if digits() == 0 { throw error("an exponent without digits") }
            }
            return JSONNumber(text: String(decoding: bytes[start..<at], as: UTF8.self))
        }
    }
}
