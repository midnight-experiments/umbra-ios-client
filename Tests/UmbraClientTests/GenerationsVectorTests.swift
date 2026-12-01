// The generations vectors (`vectors/generations/`): a start and 30 heights of a test chain, with the names each height
// publishes and its manifest's canonical text, and each generation's topic message. As UmbraDB's
// `test/private-sync/tables/module/vectors.test.ts` reads them: one manifest a height that a wallet accepts, its window
// from the start, the nullifier names gone at 31; and messages of the topic's schema. Beyond it: each manifest written
// again by the canonical writer is its text byte for byte, and each message's bytes are what its height added to each
// file, by the manifests before and after it.

import UmbraClient
import XCTest

/// The `small` test profile of UmbraDB's module tests (ring 256).
let small = Profile(name: "small", ring: 256, cellBytes: 2, maxRows: 1024, maxCells: 1 << 20, callRequests: 32, headerBytes: 36, keyBytes: 64,
                    queryBits: 49, answerBits: 22, answerDigestBytes: 32, maskBits: 58, packingBytes: 1000)

final class GenerationsVectorTests: XCTestCase {
    let start = 10, last = 40, dropAt = 31

    func testTimeline() throws {
        let timeline = try Vectors.json("generations/timeline.json")
        XCTAssertEqual(timeline["profile"]?.string, small.name)
        XCTAssertEqual(timeline["start"]?.int, start)
        let heights = try XCTUnwrap(timeline["heights"]?.array)
        XCTAssertEqual(heights.map { $0["height"]!.int! }, Array(start...last))
        for h in heights {
            let height = h["height"]!.int!
            let text = h["manifest"]!.string!
            let m = try parseManifest(.shielded, text, profiles: [small])
            XCTAssertEqual(m.presentNames, h["names"]!.array!.map { $0.string! }, "names at \(height)")
            XCTAssertEqual(m.height, height)
            XCTAssertEqual(m.oldestHeight, Swift.max(start, height - 19), "the window at \(height)")
            XCTAssertEqual(try writeManifest(m, profiles: [small]), text, "the canonical text at \(height)")
            // A wallet built for `ipir-sp-1` alone refuses the test profile.
            XCTAssertThrowsError(try parseManifest(.shielded, text))
        }
        XCTAssertEqual(heights.first { $0["height"]?.int == dropAt }?["names"]?.array?.map { $0.string! }, ["commitments", "paths"])
    }

    func testMessages() throws {
        let timeline = try XCTUnwrap(try Vectors.json("generations/timeline.json")["heights"]?.array)
        let manifests = Dictionary(uniqueKeysWithValues: try timeline.map { ($0["height"]!.int!, try parseManifest(.shielded, $0["manifest"]!.string!, profiles: [small])) })
        let file = try Vectors.json("generations/messages.json")
        XCTAssertEqual(file["stream"]?.string, try Vectors.json("generations/timeline.json")["stream"]?.string)
        let messages = try XCTUnwrap(file["messages"]?.array)
        XCTAssertEqual(messages.count, last - start)
        for (i, json) in messages.enumerated() {
            let message = try GenerationsMessage.decode(json)
            assertSameJSON(message.json, json, "message \(i)")
            // Each height published after the start has its message, in order.
            XCTAssertEqual(message.height, start + 1 + i)
            let now = try XCTUnwrap(manifests[message.height])
            let before = try XCTUnwrap(manifests[message.height - 1])
            for (name, bytes) in message.entries {
                // A name absent from the manifest of that height is not in its message.
                XCTAssertNotNil(now.names[name], "\(name) at \(message.height)")
                let description = try describeName(.shielded, name)
                let fileBytes = try XCTUnwrap(description.fileBytes)
                let added = try now.fileEntries(name) - (before.names[name] == nil ? 0 : try before.fileEntries(name))
                XCTAssertEqual(bytes.count, added * fileBytes, "the bytes \(message.height) added to \(name)")
            }
            XCTAssertEqual(message.entries.map(\.name), now.presentNames.filter { ["commitments", "nullifiers"].contains($0) }, "names at \(message.height)")
        }
        XCTAssertEqual(GenerationsMessage.topic(.shielded), "mod-shielded.generations")
        XCTAssertEqual(GenerationsMessage.topic(.dust), "mod-dust.generations")
    }

    func testAMessageOutsideTheSchemaIsRefused() throws {
        XCTAssertThrowsError(try GenerationsMessage.decode(try JSON.value(#"{"height":1,"entries":{"commitments":"0"}}"#)))
        XCTAssertThrowsError(try GenerationsMessage.decode(try JSON.value(#"{"height":1,"entries":{"Commitments":""}}"#)))
        XCTAssertThrowsError(try GenerationsMessage.decode(try JSON.value(#"{"height":1,"entries":{},"more":1}"#)))
        XCTAssertThrowsError(try GenerationsMessage.decode(try JSON.value(#"{"height":-1,"entries":{}}"#)))
    }

    func testTheFolderHoldsTheVectorsTested() throws {
        XCTAssertEqual(try Vectors.files("generations"), ["messages.json", "timeline.json"])
    }
}
