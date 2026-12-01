# umbra-ios-client

The iOS shell of the IPIR+SP client: a Swift package over the static libraries and UniFFI Swift bindings built by
[`universal-gpu-reinspire-client`](https://github.com/midnight-experiments/universal-gpu-reinspire-client) (`dist/ios/`).

| Path | What |
|---|---|
| `Package.swift` | `ps_clientFFI` (binary target: `Frameworks/ps_clientFFI.xcframework`, iPhone, simulator and Mac, arm64) and `PsClient` (the generated `Sources/PsClient/ps_client.swift`: the IPIR+SP client, the wallet's keys, the scan and the ledger's functions; the list is in the Rust repository's README) |
| `Tests/PsClientTests/RoundTripTests.swift` | the round trip on the simulator, against the test server |
| `Tests/PsClientTests/BindingsTests.swift` | every function of the bindings called once with a vector's input (`vendor/umbradb/`, the IPIR+SP vectors) or a test secret of the Rust repository's cross-check with the web wallet, against the value it gives; no server |
| `vendor/umbradb/` | UmbraDB's private-sync test vectors that a client runs against its own code (`test/private-sync/vectors/`), its licence, and `COMMIT`, the UmbraDB commit they are copied from |
| `scripts/vendor-umbradb-vectors.sh` | copies those vectors from a commit of an UmbraDB clone, without the server's own (`table-follow/`, `answer-at-a-height/`) |
| `Sources/UmbraClient/` | UmbraDB's private-sync client library in Swift, ported from its TypeScript: the table layer (profile, shapes, placement, cells, capacity, the manifest, calls, refusals, routes, changes), the record formats (shielded, Dust spends and first coins, the date map, LEB128), the Merkle paths with the tree hash given by the caller, the IPIR+SP sizes and the masks file. It depends on nothing else in the package |
| `Tests/UmbraClientTests/` | one XCTest file a vector folder, run on macOS (`scripts/test-client.sh`) |
| `Sources/UmbraWallet/` | the wallet, ported from the web wallet's `src/` (`umbra-web-client`): HTTP and its meter, the PIR reader and its padding, storage, the scan over the CPU's cores, the shielded sync, the wallet and its view. The Dust sync comes next |
| `Sources/umbra-sync/` | the macOS command line: one sync of a wallet, its reading written as the web wallet's `scripts/headless-sync.ts` writes it |
| `Tests/UmbraWalletTests/` | the web wallet's tests ported case for case, the Dust commitment paths with the ledger's tree hash, the requests and the stores |
| `scripts/stand-in-server.mjs`, `compare-web-wallet.*`, `failure-cases.sh` | the tools that compare `umbra-sync` with the web wallet against a real server, and its failure cases |

`Frameworks/` and `Sources/PsClient/ps_client.swift` are build outputs, copied in by `scripts/test.sh` and not
committed. For distribution they would be zipped into a release asset and referenced with
`.binaryTarget(url:checksum:)`; that is not done yet.

```swift
import PsClient
let client = try PsClient(rows: rows, cols: cols, masks: masks)
let request = try client.request(row: 42)          // send request.bytes()
let row = try client.decode(request: request, answer: answer)   // u16 little-endian cells
```

## UmbraClient

UmbraDB's private-sync client library in Swift (`Sources/UmbraClient/`): what the wallet computes from the manifests,
the public files and the answers, ported from UmbraDB's TypeScript at the commit `vendor/umbradb/COMMIT` names. Its
tests (`Tests/UmbraClientTests/`, one file a vector folder) run on the Mac over UmbraDB's client vectors, with no
simulator and no server:

```sh
scripts/test-client.sh
```

It runs `swift test`. In a checkout with no `Frameworks/` it sets `UMBRA_WITHOUT_PS_CLIENT=1`, which leaves `PsClient`
and its tests out of the package (`Package.swift`), so nothing has to be built first; with the XCFramework in place it
also runs `BindingsTests`, and the round trip is skipped because `PS_SERVER` is not set. The vectors are
`vendor/umbradb/test/private-sync/vectors/`, or the folder `UMBRADB_VECTORS` names. What the vectors hold that only the
ledger computes is not asserted here: the tree hash (group roots, the hashed siblings, a path's root), Dust coins
derived from a record or a spend, and the parameters' own bytes; the Rust library gives those.

## UmbraWallet and umbra-sync

`UmbraWallet` (`Sources/UmbraWallet/`) is the wallet over `UmbraClient` and the Rust library: so far the shielded half
(the manifest, the files by byte range with `If-Match`, the scan on the device, the candidates' records and the paths
by padded PIR calls, the spends from the nullifier file), as the web wallet syncs it. `umbra-sync` syncs one wallet on
the Mac. The mnemonic is read from an environment variable (`PSS_MNEMONIC_A` by default) and is never printed or
written; the wallet's data is kept in memory, or in a folder with `--storage`:

```sh
swift build -c release --product umbra-sync
(set -a; . <a file that sets PSS_MNEMONIC_A>; set +a; .build/release/umbra-sync --no-dust --server http://127.0.0.1:10540 --padding full --out reading.json)
```

`--no-dust` is required until the Dust sync is built. The other options are `headless-sync.ts`'s: `--env`, `--syncs`,
`--wait`, `--history`, `--genesis`, `--start-date`, `--calls`, `--short`.

`scripts/compare-web-wallet.sh` syncs one wallet with `umbra-sync` and then with the web wallet's `headless-sync.ts`
through `scripts/stand-in-server.mjs`, which pins the server's latest manifests at one height so both read the same
height, and compares the two readings field by field and the requests phase by phase (`compare-web-wallet.mjs`).
`scripts/failure-cases.sh` runs a stored wallet through the stand-in while it answers another genesis, `412`, a height
that left the window, or closes every connection, and checks the reason is reported and the wallet unchanged.

Measured on 2026-11-30 against a local Preprod server (an M4 Max, release build): for the two test wallets and each of
the five padding policies, the readings and the requests equal the web wallet's; a first sync reads 3.4 MB and takes
1.5 s, of which 1.2 s is the scan of 76,098 entries on 8 threads; a second sync with no new entry downloads 20 kB. Not
measured: a phone, and a first sync with a start date.

## Build and test

Needs the Rust repository next to this one (or `RUST_CLIENT=<path>`), Xcode 26 (26.2 used) and an iOS simulator
(`SIMULATOR`, default `iPhone 17`).

```sh
scripts/test.sh
```

It builds the XCFramework, the Swift bindings and the test server in the Rust repository, copies them here, starts
`ps-server` on port 8787 (`PORT`) with three tables (2,048 × 2,048, 8,192 × 4,096, 32,768 × 2,048), and runs
`xcodebuild test` on the simulator. For each table the test loads the masks, makes 7 requests, has the server answer
them, decodes, and asserts that the decoded row equals the table's row byte for byte. The same run executes
`BindingsTests`. The reports are in `results/reports.jsonl`, and the Xcode log is in `results/xcodebuild.log`.

With the XCFramework's Mac slice, the package also builds on macOS: once `scripts/test.sh` (or the Rust repository's
`scripts/build-ios.sh` and the two copies it makes) has put `Frameworks/` and `Sources/PsClient/ps_client.swift` in
place, `swift test` runs the bindings' test and UmbraClient's with no simulator and no server.

<!-- common: start (the same section in all four repositories) -->
## The four repositories

| Repository | What it holds |
|---|---|
| [universal-gpu-reinspire-client](https://github.com/midnight-experiments/universal-gpu-reinspire-client) | The Rust code: the shared client over upstream `ipir-sp`, the C-ABI wasm for the Web, the UniFFI crate for Swift and Kotlin, and the test server. It builds `dist/` for the three below. |
| [umbra-web-client](https://github.com/midnight-experiments/umbra-web-client) | Web: the wasm in the browser and in Node |
| [umbra-ios-client](https://github.com/midnight-experiments/umbra-ios-client) | iOS: Swift package over the XCFramework, XCTest on the simulator |
| [umbra-android-client](https://github.com/midnight-experiments/umbra-android-client) | Android: Gradle library over `libps_client.so`, instrumentation test on the emulator |

The platform repositories expect `universal-gpu-reinspire-client` to be cloned next to them (or at `RUST_CLIENT`).
Each one's `scripts/test.sh` builds what it needs there, starts the test server and runs the round trip.

## Results (2026-11-25)

Every platform ran the same round trip against the same native server. For each of three tables (2,048 × 2,048,
8,192 × 4,096, and 32,768 × 2,048, the row cap), the client loaded the masks and made 7 requests (5 for wasmtime). The
server answered each one, the client decoded it, and the decoded row equalled the table's row byte for byte on every
platform.

| Platform | Code | Round trip | Query build, ms (2048² / 8192×4096 / 32768×2048) | Decode, ms | Masks load, ms | Client binary | Memory |
|---|---|---|---|---|---|---|---|
| iOS simulator (iPhone 17, iOS 26.3) | UniFFI Swift | 3/3 match | 4.5 / 7.7 / 19.1 | 0.04–0.07 | 1.5 | 0.50 MB (arm64 dylib) | +5.7 to +11.7 MB footprint |
| Android emulator (API 35, arm64-v8a) | UniFFI Kotlin + JNA | 3/3 match | 6.2 / 9.3 / 26.1 | 0.76–1.35 | 2.9–21.0 ¹ | 0.57 MB (arm64 `.so`) | 7.0–8.4 MB native heap ² |
| Browser (Chromium) | C-ABI wasm | 3/3 match | 7.3 / 12.1 / 30.3 | ≤ 0.1 ³ | 2.5–7.1 | 157,625 B (wasm) | 2.2–3.5 MB wasm memory |
| Node 24.9 | C-ABI wasm | 3/3 match | 7.4 / 12.4 / 30.7 | 0.03–0.06 | 2.6–5.7 | same wasm | 2.2–3.5 MB wasm memory |
| macOS, native Rust (baseline) | Rust | 3/3 match | 5.7 / 7.5 / 18.9 | 0.02–0.04 | 1.4–2.0 | — | 2.6–10.1 MB peak RSS ² |
| wasmtime 36, Cranelift JIT (on macOS) | same wasm | 3/3 match | 10.0 / 17.3 / 43.4 | 0.02–0.04 | 2.6–3.2 | wasm + 7.5 MB runtime | 2.2–4.6 MB wasm memory |
| wasmtime 36, Pulley interpreter (on macOS; what iOS would need, no JIT) | same wasm | 3/3 match | 230 / 401 / 1,045 | 0.57–1.10 | 48–64 | wasm + 7.5 MB runtime | 2.2–4.6 MB wasm memory |

¹ The first load includes loading the library through JNA. ² The whole process. ³ The browser clamps
`performance.now()` to 0.1 ms.

The sizes on the wire are the same on every platform:

| Table | Masks (once per table) | Request (fresh key in each) | Answer | Decoded row |
|---|---|---|---|---|
| 2,048 × 2,048 | 14,884 B | 40,228 B | 5,700 B | 4,096 B |
| 8,192 × 4,096 | 29,732 B | 77,860 B | 11,332 B | 8,192 B |
| 32,768 × 2,048 | 14,884 B | 228,388 B | 5,700 B | 4,096 B |

How it was run:

- One Apple M4 Max (48 GB), shared with other work. Times are medians of the client's own work, without the
  network. The server answered each request in 1–3 ms.
- The iOS simulator and the Android emulator (an arm64 guest under the macOS hypervisor) run at close to the Mac's
  speed, not a phone's. No real device was measured.
- The wasm is bit-identical to the private shielded sync proof of concept's: sha256 `826610cd…49e6`.

**Conclusion.** UniFFI for iOS and Android and the C-ABI wasm for the Web, all over one Rust crate. Both bindings ran
at native speed from the same source as the wasm. Running the wasm in an embedded runtime on iOS would mean an
interpreter (no JIT is allowed there), 40–55× slower: a second per query at the row cap.

Every report, the timings of each run and the build steps are in
[`docs/platform-results-2026-11-25.md`](https://github.com/midnight-experiments/universal-gpu-reinspire-client/blob/main/docs/platform-results-2026-11-25.md).
<!-- common: end -->
