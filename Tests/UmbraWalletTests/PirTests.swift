// The web wallet's `test/pir.test.ts`, case for case, over the Rust library's `PsClient`: every setup identifier of the
// profile; and a table's masks file put together from its blocks at each step, loaded by the client, and the recorded
// answers of the vector's call.
//
// The vector's requests are built from fixed randomness, and the web wallet's test hands that randomness to the client.
// The Rust library's wallet build takes no randomness from its caller (the Rust client's `request_from_randomness` is
// behind the feature `seeded-requests`, off in the mobile library, so no wallet's request can be made predictable): here
// a request is built fresh for each of the vector's rows and checked for its size, each recorded answer for its size, and
// a recorded answer, made for the vector's request and not for the fresh one, must not decode to the vector's cells.
// Decoding answers is checked end to end by every sync against the server, whose records are then checked against
// commitments and roots.
import CryptoKit
import Foundation
import PsClient
import UmbraClient
@testable import UmbraWallet
import XCTest

final class PirTests: XCTestCase {
    /// "computes every setup identifier of the profile".
    func testComputesEverySetupIdentifierOfTheProfile() throws {
        let setups = try XCTUnwrap(try vectorJSON("setup-identifier/identifiers.json")["setups"]?.array)
        XCTAssertEqual(setups.count, 16)
        for setup in setups {
            XCTAssertEqual(Bytes.hex(try MasksFile.setupIdentifier(rows: setup["rows"]!.int!)), setup["setupId"]?.string)
        }
    }

    /// "puts a table's masks file together from its blocks and decodes the recorded answers", as far as a client with no
    /// seeded request can (see the file's comment).
    func testPutsATablesMasksFileTogetherFromItsBlocksAndTheRecordedAnswers() throws {
        let table = try vectorJSON("ipir-sp/table.json")
        let rows = table["rows"]!.int!
        let build = [UInt8](try vectorData("ipir-sp/block-masks-build.bin"))
        let grow = [UInt8](try vectorData("ipir-sp/block-masks-grow.bin"))
        let blocks = [Array(build[0..<blockMasksBytes]), Array(build[blockMasksBytes...]), grow]
        var refused = 0
        for step in try XCTUnwrap(table["steps"]?.array) {
            let served = step["served"]!.int!
            let masks = try MasksFile.file(rows: rows, blocks: Array(blocks.prefix(served)))
            XCTAssertEqual(masks.count, step["masksFileBytes"]?.int)
            XCTAssertEqual(Bytes.sha256Hex(masks), step["masksFileSha256"]?.string)
            let client = try PsClient(rows: UInt32(rows), cols: UInt32(served * 2048), masks: Data(masks))
            XCTAssertEqual(Bytes.hex(client.setupId()), table["setupId"]?.string)
            let answers = [UInt8](try vectorData("ipir-sp/\(step["answers"]!.string!)"))
            XCTAssertEqual(Bytes.sha256Hex(answers), step["answersSha256"]?.string)
            let answerBytes = step["answerBytes"]!.int!
            let requests = try XCTUnwrap(table["requests"]?.array)
            XCTAssertEqual(answers.count, requests.count * answerBytes)
            XCTAssertEqual(answerBytes, Int(responseBytes(cols: UInt32(served * 2048))))
            let reads = step["reads"]!.array ?? [step["reads"]!]
            for (i, request) in requests.enumerated() {
                let row = request["row"]!.int!
                let fresh = try client.request(row: UInt32(row))
                XCTAssertEqual(fresh.bytes().count, request["requestBytes"]?.int)
                let recorded = Data(answers[(i * answerBytes)..<((i + 1) * answerBytes)])
                guard let read = reads.first(where: { $0["row"]?.int == row }) else { continue }
                if let cells = try? client.decode(request: fresh, answer: recorded) {
                    XCTAssertNotEqual(Bytes.sha256Hex(cells), read["cellsSha256"]?.string, "row \(row): another request's answer")
                } else {
                    refused += 1
                }
            }
        }
        XCTAssertGreaterThan(refused, 0)
    }
}
