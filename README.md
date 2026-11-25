# umbra-ios-client

The iOS shell of the IPIR+SP client: a Swift package over the static libraries and UniFFI Swift bindings built by
[`universal-gpu-reinspire-client`](../universal-gpu-reinspire-client) (`dist/ios/`).

| Path | What |
|---|---|
| `Package.swift` | `ps_clientFFI` (binary target: `Frameworks/ps_clientFFI.xcframework`, device + simulator arm64) and `PsClient` (the generated `Sources/PsClient/ps_client.swift`) |
| `Tests/PsClientTests/RoundTripTests.swift` | the round trip on the simulator, against the test server |

`Frameworks/` and `Sources/PsClient/ps_client.swift` are build outputs, copied in by `scripts/test.sh` and not
committed. For distribution they would be zipped into a release asset and referenced with
`.binaryTarget(url:checksum:)`; that is not done yet.

```swift
import PsClient
let client = try PsClient(rows: rows, cols: cols, seed: seed, snapshot: snapshot, masks: masks)
let request = try client.request(row: 42)          // send request.bytes()
let row = try client.decode(request: request, answer: answer)   // u16 little-endian cells
```

## Build and test

Needs the Rust repository next to this one (or `RUST_CLIENT=<path>`), Xcode 26 (26.2 used) and an iOS simulator
(`SIMULATOR`, default `iPhone 17`).

```sh
scripts/test.sh
```

It builds the XCFramework, the Swift bindings and the test server in the Rust repository, copies them here, starts
`ps-server` on port 8787 (`PORT`) with three tables (2,048 × 2,048, 8,192 × 4,096, 32,768 × 2,048), and runs
`xcodebuild test` on the simulator. For each table the test loads the masks, makes 7 requests, has the server answer
them, decodes, and asserts that the decoded row equals the table's row byte for byte. The reports are in
`results/reports.jsonl`, and the Xcode log is in `results/xcodebuild.log`.

## Measured (iPhone 17 simulator, iOS 26.3, on an Apple M4 Max: native arm64, so not a phone's speed)

Query build 4.5–19 ms, decode 0.04–0.07 ms, masks load 1.5 ms. The arm64 library is about 0.5 MB as a stripped dylib.
A request is 40–228 KB, an answer 5.7–11 KB.
