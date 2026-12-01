// The IPIR+SP sizes and the masks file (task 2.5), against vectors beyond the plan's list that hold them: the setup
// identifier of each of the 16 row counts (`vectors/setup-identifier/identifiers.json`: the 283 bytes it hashes and its
// SHA-256), and the IPIR+SP client's tables (`vectors/ipir-sp-client/`: each table's masks file, the length of each
// request and answer). Each masks file is cut into its blocks and assembled again from them, as a wallet assembles it
// from the masks route's blocks. Decoding the answers is the Rust client's (phase 1), not checked here.

import UmbraClient
import XCTest

final class IpirSizesTests: XCTestCase {
    func testTheSetupIdentifierOfEachRowCount() throws {
        let v = try Vectors.json("setup-identifier/identifiers.json")
        XCTAssertEqual(v["profile"]?.string, IpirSp1.profileName)
        let setups = try XCTUnwrap(v["setups"]?.array)
        XCTAssertEqual(setups.map { $0["rows"]!.int! }, IpirSp1.rowCounts)
        for setup in setups {
            let rows = setup["rows"]!.int!
            XCTAssertEqual(Bytes.hex(MasksFile.setupIdentifierInput(rows: rows)), setup["hashInput"]?.string, "\(rows) rows: the bytes hashed")
            XCTAssertEqual(Bytes.hex(try MasksFile.setupIdentifier(rows: rows)), setup["setupId"]?.string, "\(rows) rows: the identifier")
        }
    }

    func testEachTablesMasksFileItsBlocksAndTheLengthsOfItsRequestsAndAnswers() throws {
        let v = try Vectors.json("ipir-sp-client/round-trips.json")
        let tables = try XCTUnwrap(v["tables"]?.array)
        XCTAssertEqual(tables.count, 5)
        for table in tables {
            let (rows, cols) = (table["rows"]!.int!, table["cols"]!.int!)
            let what = "\(rows) × \(cols)"
            XCTAssertNil(IpirSp1.shapeProblem(rows: rows, cols: cols), what)
            XCTAssertEqual(Bytes.hex(try MasksFile.setupIdentifier(rows: rows)), table["setupId"]?.string, what)
            let file = try Vectors.bytes("ipir-sp-client/\(table["masks"]!.string!)")
            XCTAssertEqual(file.count, table["masksBytes"]?.int, what)
            XCTAssertEqual(file.count, IpirSp1.masksBytes(cols: cols), what)
            XCTAssertEqual(file.count, try Profile.ipirSp1.masksBytes(cols: cols) + IpirSp1.headerBytes, what)
            XCTAssertEqual(Bytes.sha256Hex(file), table["masksSha256"]?.string, what)
            let blocks = try MasksFile.blocks(of: file, rows: rows, cols: cols)
            XCTAssertEqual(blocks.count, cols / IpirSp1.ring, what)
            XCTAssertTrue(blocks.allSatisfy { $0.count == Profile.ipirSp1.blockMasksBytes }, what)
            XCTAssertEqual(try MasksFile.file(rows: rows, blocks: blocks), file, "\(what): the file from its blocks")
            for read in try XCTUnwrap(table["reads"]?.array) {
                let answer = try Vectors.bytes("ipir-sp-client/\(read["answer"]!.string!)")
                XCTAssertEqual(answer.count, read["answerBytes"]?.int, what)
                XCTAssertEqual(answer.count, IpirSp1.responseBytes(cols: cols), what)
                XCTAssertEqual(answer.count, try Profile.ipirSp1.answerBytes(cols: cols), what)
                XCTAssertEqual(Bytes.sha256Hex(answer), read["answerSha256"]?.string, what)
                XCTAssertEqual(Array(answer[4..<36]), try MasksFile.setupIdentifier(rows: rows), "\(what): an answer names its setup")
                XCTAssertEqual(ints(read["firstCells"]).count, 4)
            }
        }
        for request in try XCTUnwrap(try Vectors.json("ipir-sp-client/requests.json")["requests"]?.array) {
            let rows = request["rows"]!.int!
            XCTAssertEqual(request["length"]?.int, IpirSp1.requestBytes(rows: rows))
            XCTAssertEqual(request["length"]?.int, try Profile.ipirSp1.requestBytes(rows: rows))
            XCTAssertEqual(request["setupId"]?.string, Bytes.hex(try MasksFile.setupIdentifier(rows: rows)))
            XCTAssertEqual(String(request["firstBytes"]!.string!.dropFirst(8).prefix(64)), request["setupId"]?.string, "a request names its setup")
        }
    }

    func testTheSizesOfTheProfileAndTheRefusedShapes() {
        XCTAssertEqual(IpirSp1.requestBytes(rows: 2048), 40_228)
        XCTAssertEqual(IpirSp1.responseBytes(cols: 2048), 5_700)
        XCTAssertEqual(IpirSp1.masksBytes(cols: 2048), 14_884)
        XCTAssertEqual(IpirSp1.rowBytes(cols: 2048), 4_096)
        XCTAssertEqual(IpirSp1.rowCounts.count, 16)
        XCTAssertNotNil(IpirSp1.rowsProblem(1024))
        XCTAssertNotNil(IpirSp1.colsProblem(2049))
        XCTAssertNotNil(IpirSp1.shapeProblem(rows: 32768, cols: 65536))
        XCTAssertNil(IpirSp1.shapeProblem(rows: 32768, cols: 32768))
    }
}
