// The window's timeline vector (`vectors/window/timeline.json`): for a start and 45 heights published after it, the
// window at each latest height, and for sample heights asked at sample latest heights whether a call is answered, is
// `height-gone` or `height-ahead`. Each window is the rule's (`windowOf`), and each call is answered or refused by
// `resolveHeight` over a state that serves that window, as a wallet expects the server to.

import UmbraClient
import XCTest

final class WindowVectorTests: XCTestCase {
    func testTimeline() throws {
        let v = try Vectors.json("window/timeline.json")
        let heights = try XCTUnwrap(v["heights"]?.int)
        let start = try XCTUnwrap(v["start"]?.int)
        XCTAssertEqual(heights, defaultWindowHeights)
        XCTAssertEqual(start, 1000)

        // The window at each latest height, from the start to 45 heights after it.
        let windows = try XCTUnwrap(v["windows"]?.array)
        XCTAssertEqual(windows.count, 46)
        for (i, window) in windows.enumerated() {
            let w = windowOf(first: start, latest: start + i, heights: heights)
            assertSameJSON(j(["oldest": j(w.oldest), "latest": j(w.latest)]), window, "the window at \(start + i)")
        }

        // The heights asked at each sample latest height: the start's height before, 20 and 19 below the latest, the
        // latest, one below and one above it.
        let asked = try XCTUnwrap(v["asked"]?.array)
        let samples = [1000, 1001, 1010, 1019, 1020, 1021, 1039, 1040, 1045]
        let expected = samples.flatMap { latest in
            Array(Set([start - 1, latest - 20, latest - 19, latest - 1, latest, latest + 1])).sorted().map { (latest, $0) }
        }
        XCTAssertEqual(asked.map { [$0["latest"]!.int!, $0["height"]!.int!] }, expected.map { [$0.0, $0.1] })

        // Each call against a state serving that window: answered, height-gone or height-ahead.
        let manifest = try vectorManifest(.shielded, "shielded-mainnet.json")
        for a in asked {
            let (latest, height) = (a["latest"]!.int!, a["height"]!.int!)
            let w = windowOf(first: start, latest: latest, heights: heights)
            let state = try servedState(module: .shielded, genesis: manifest.genesis, prefix: "/mod-shielded",
                                        manifests: (w.oldest...w.latest).map { atHeight(manifest, $0, oldest: w.oldest) })
            XCTAssertEqual([state.oldest, state.latest], [w.oldest, latest])
            let outcome: String
            do {
                let served = try resolveHeight(state, height: height, genesis: manifest.genesis)
                XCTAssertEqual(served.height, height)
                outcome = "answered"
            } catch let refused as RouteRefused {
                outcome = refused.refusal.code.rawValue
                XCTAssertEqual(refused.refusal.body?.latest, latest)
            }
            XCTAssertEqual(outcome, a["outcome"]?.string, "\(height) at \(latest)")
            let byRule = height > latest ? "height-ahead" : height < w.oldest ? "height-gone" : "answered"
            XCTAssertEqual(outcome, byRule, "\(height) at \(latest), by the rule")
        }
    }

    func testTheFolderHoldsTheVectorTested() throws {
        XCTAssertEqual(try Vectors.files("window"), ["timeline.json"])
    }
}
