// The round trip on iOS: for every table of ps-server, load the masks, make requests, have the server answer, decode,
// and check that the decoded row equals the table's row byte for byte. Posts one report per table to /report.
import Foundation
import XCTest
@testable import PsClient

let base = ProcessInfo.processInfo.environment["PS_SERVER"] ?? "http://127.0.0.1:8787"

func http(_ path: String, body: Data? = nil) async throws -> Data {
    var request = URLRequest(url: URL(string: base + path)!)
    if let body { request.httpMethod = "POST"; request.httpBody = body }
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as! HTTPURLResponse).statusCode
    guard status == 200 else { throw NSError(domain: "http \(status) \(path)", code: status) }
    return data
}

func unhex(_ s: String) -> Data {
    var out = Data()
    var i = s.startIndex
    while i < s.endIndex { let j = s.index(i, offsetBy: 2); out.append(UInt8(s[i..<j], radix: 16)!); i = j }
    return out
}

/// The process's physical footprint and its peak (bytes), as Xcode's memory gauge shows them.
func footprint() -> (now: UInt64, peak: UInt64) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? (info.phys_footprint, UInt64(info.ledger_phys_footprint_peak)) : (0, 0)
}

func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) / 1e15 }

struct Setup: Decodable { let name: String; let rows: UInt32; let cols: UInt32; let id: String }

final class RoundTripTests: XCTestCase {
    func testRoundTripEveryTable() async throws {
        // scripts/test.sh starts the test server and names it; a plain `swift test` has none.
        guard ProcessInfo.processInfo.environment["PS_SERVER"] != nil else {
            throw XCTSkip("PS_SERVER is not set: the round trip needs the test server (scripts/test.sh)")
        }
        let tables = try JSONDecoder().decode([Setup].self, from: try await http("/tables"))
        XCTAssertFalse(tables.isEmpty)
        let clock = ContinuousClock()
        let before = footprint()
        for t in tables {
            let masks = try await http("/t/\(t.name)/masks")
            var start = clock.now
            let client = try PsClient(rows: t.rows, cols: t.cols, masks: masks)
            let loadMs = ms(clock.now - start)
            XCTAssertEqual(client.setupId(), unhex(t.id))
            var q: [Double] = [], d: [Double] = []
            var ok = true, requestBytes = 0, answerBytes = 0
            let n = 7
            for i in 0..<n {
                let row = UInt32((i * 7919 + 5) % Int(t.rows))
                start = clock.now
                let request = try client.request(row: row)
                let bytes = request.bytes()
                q.append(ms(clock.now - start))
                let answer = try await http("/t/\(t.name)/answer", body: bytes)
                start = clock.now
                let decoded = try client.decode(request: request, answer: answer)
                d.append(ms(clock.now - start))
                let expected = try await http("/t/\(t.name)/row/\(row)")
                XCTAssertEqual(decoded, expected, "\(t.name) row \(row)")
                ok = ok && decoded == expected
                requestBytes = bytes.count; answerBytes = answer.count
            }
            let fp = footprint()
            let report: [String: Any] = [
                "platform": "ios-simulator", "table": t.name, "match": ok, "requests": n,
                "loadMs": loadMs, "queryMsMedian": q.sorted()[n / 2], "decodeMsMedian": d.sorted()[n / 2],
                "masksBytes": masks.count, "requestBytes": requestBytes, "answerBytes": answerBytes,
                "footprintBeforeBytes": before.now, "footprintBytes": fp.now, "footprintPeakBytes": fp.peak,
            ]
            let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            print("REPORT \(String(data: json, encoding: .utf8)!)")
            _ = try await http("/report", body: json)
        }
    }
}
