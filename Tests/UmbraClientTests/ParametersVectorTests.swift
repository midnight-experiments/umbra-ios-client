// The parameters vector (`vectors/parameters/parameters.json`): the parameters route's answer at real heights of
// Mainnet, Preview and Preprod, under ledger 9 and ledger 8. Each answer is read into the wallet's types (integers as
// UInt64, never a double) and written back to the same JSON; the networks and ledgers are the ones listed; a ledger 8
// height answers `shieldedRootTtl` 3,600 and a ledger 9 one `globalTtl`; the serialization's tag is the ledger's.
// The values of `parameters` itself are read by the ledger: that check is phase 3's (the plan lists it under 2.4).

import UmbraClient
import XCTest

final class ParametersVectorTests: XCTestCase {
    func testAnswers() throws {
        let v = try Vectors.json("parameters/parameters.json")
        let answers = try XCTUnwrap(v["answers"]?.array)
        XCTAssertEqual(answers.map { "\($0["network"]!.string!) \($0["ledger"]!.string!)" },
                       ["mainnet v9", "preview v9", "preprod v9", "preprod v9", "preprod v8"])
        for entry in answers {
            let what = "\(entry["network"]!.string!) \(entry["answer"]!["height"]!.string!)"
            let json = try XCTUnwrap(entry["answer"])
            let answer = try LedgerParametersAnswer.decode(json)
            assertSameJSON(answer.json, json, "\(what): read and written back")
            XCTAssertEqual(json.keys, ["height", "globalTtl", "shieldedRootTtl", "dust", "feePrices", "parameters"], what)
            let ledger = entry["ledger"]!.string!
            // shieldedRootTtl: 3,600 at a ledger 8 height, global_ttl from ledger 9 on.
            XCTAssertEqual(answer.shieldedRootTtl, ledger == "v8" ? 3600 : answer.globalTtl, what)
            XCTAssertEqual(answer.parametersTag, ledger == "v8" ? "midnight:ledger-parameters[v5]" : "midnight:ledger-parameters[v8]", what)
            // The fee prices' factors average 1 (`parameters.md`, "The values").
            let factors = [answer.feePrices.readFactor, answer.feePrices.computeFactor, answer.feePrices.blockUsageFactor, answer.feePrices.writeFactor]
            XCTAssertEqual(factors.reduce(0, +) / 4, 1, accuracy: 1e-9, what)
        }
        let v8 = try LedgerParametersAnswer.decode(try XCTUnwrap(answers.first { $0["ledger"]?.string == "v8" }?["answer"]))
        XCTAssertEqual([v8.globalTtl, v8.shieldedRootTtl], [1_209_600, 3600])
        XCTAssertNotNil(v["about"]?.string)
        XCTAssertNotNil(v["source"]?.string)
    }

    func testAnAnswerWithAnIntegerAsANumberIsRefused() throws {
        let answer = try XCTUnwrap(try Vectors.json("parameters/parameters.json")["answers"]?[0]?["answer"])
        guard case var .object(members) = answer else { return XCTFail("not an object") }
        members[1] = ("globalTtl", j(1_209_600))
        XCTAssertThrowsError(try LedgerParametersAnswer.decode(.object(members)))
    }

    func testTheFolderHoldsTheVectorTested() throws {
        XCTAssertEqual(try Vectors.files("parameters"), ["parameters.json"])
    }
}
