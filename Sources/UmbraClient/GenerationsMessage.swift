// SPDX-License-Identifier: Apache-2.0
// Licensed under the Apache License, Version 2.0 only (see NOTICE): the repository's MIT option does not cover this file.
// The `generations` topic's message, one schema for both sync modules (`docs/private-sync/common/generations-topic.md`):
// a generation's height, and per name of a file a wallet keeps current the bytes that height added to it, as lower-case
// hex in the form the file's document gives. Ported from UmbraDB's `src/private-sync/tables/module/topic.ts` (the
// schema a wallet reads; following the topic is the wallet's).

/// The topic each sync module declares, served as `<area>.generations`.
public let generationsTopic = "generations"

/// The message of one generation.
public struct GenerationsMessage: Equatable, Sendable {
    /// The height whose generation was published.
    public let height: Int
    /// Per name, in the order written, the bytes the height added to its file; empty when it added none.
    public let entries: [(name: String, bytes: [UInt8])]

    public static func == (a: GenerationsMessage, b: GenerationsMessage) -> Bool {
        a.height == b.height && a.entries.count == b.entries.count && zip(a.entries, b.entries).allSatisfy { $0.name == $1.name && $0.bytes == $1.bytes }
    }

    /// The bytes a name gained, nil when the message does not name it.
    public func added(_ name: String) -> [UInt8]? {
        entries.first { $0.name == name }?.bytes
    }

    /// The topic a module's messages are served on, named by its area: `shielded.generations`, `dust.generations`.
    public static func topic(_ module: SyncModule) -> String { "\(module.area).\(generationsTopic)" }

    /// Reads a message as the topic's schema gives it: an object of exactly `height` (an integer from 0) and `entries`
    /// (names of 1 to 64 lower-case letters, digits and hyphens, starting with a letter or digit, each lower-case hex of
    /// whole bytes). Throws a `RangeError` naming what is not.
    public static func decode(_ json: JSONValue) throws -> GenerationsMessage {
        guard let members = json.members else { throw RangeError("a generations message is an object") }
        if let unknown = members.map(\.0).first(where: { $0 != "height" && $0 != "entries" }) {
            throw RangeError("a generations message has no field \(unknown)")
        }
        guard let height = json["height"]?.int, height >= 0 else { throw RangeError("a generations message's height is an integer from 0") }
        guard let named = json["entries"]?.members else { throw RangeError("a generations message's entries are an object") }
        var entries: [(name: String, bytes: [UInt8])] = []
        for (name, value) in named {
            let letters = Array(name.utf8)
            let allowed = { (c: UInt8) in (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(c) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) }
            guard (1...64).contains(letters.count), allowed(letters[0]), letters.allSatisfy({ allowed($0) || $0 == UInt8(ascii: "-") }) else {
                throw RangeError("\(name) is not a name of a file")
            }
            guard let hex = value.string, hex.utf8.count % 2 == 0, Bytes.isLowerHex(hex, bytes: hex.utf8.count / 2) else {
                throw RangeError("entries.\(name) is lower-case hex of whole bytes")
            }
            entries.append((name, try Bytes.fromHex(hex)))
        }
        return GenerationsMessage(height: height, entries: entries)
    }

    /// The message as a module writes it.
    public var json: JSONValue {
        .object([("height", .number(JSONNumber(height))), ("entries", .object(entries.map { ($0.name, .string(Bytes.hex($0.bytes))) }))])
    }
}
