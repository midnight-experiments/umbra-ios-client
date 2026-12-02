# Measured

Every figure with its date (UTC) and device. All were taken on one Apple M4 Max (48 GB) shared with other work: the
iOS simulators run on the Mac's CPU and GPU, so their figures are not a phone's. No figure of this app is from a phone
yet. "Test wallet A" and "test wallet B" are the two Preprod test wallets of [tests.md](tests.md); their balances,
coins and addresses are public chain data. "The local server" is an UmbraDB Preprod server on `127.0.0.1:10540`.

## A sync's requests

2026-12-02, `umbra-sync` on the Mac against the local server (UmbraDB commit `96998ed9`), padding `pow2`:

| Run | Requests | PIR calls | Up | Down |
|---|---|---|---|---|
| First sync, test wallet A (`SyncLiveTests`) | 25 | 5 | 2.49 MB | 5.71 MB |
| Second sync, test wallet A, a few seconds later | 17 | 5 | 341.7 kB | 99.7 kB |
| The web wallet's first and second syncs at the same height (`compare-web-wallet.sh`) | 25; 17 | 5 | 2.49 MB | 5.71 MB |
| An update that finds nothing, the WebSocket down (each 10 s) | 9 | 0 | 0 | the files' new bytes |
| An update at a missed height, finding nothing | 8 | 0 | 0 | the files' new bytes |
| In step with the WebSocket, a minute of heights | 0 | 0 | 0 | 0 |

- A first sync: the server's height, the 7 files and the 2 manifests as of it, 8 blocks of masks, `generation-paths`,
  the 5 calls, the ledger parameters. No request reads a latest manifest.
- Both test wallets' readings (every coin field, the balances, the Dust chains and their value at two times) equal the
  web wallet's at the same height: wallet A 28 coins (19 spent), wallet B 16 coins, Dust 50,000 in 2 chains each.

## Syncs in the app

2026-12-01, the "iPhone 17" simulator (iOS 26.3), Release build. These came before every file was read at one height,
which added one request to a first sync (24 then, 25 now).

- First sync, test wallet A, the local server, the CPU scan: 1.76 s, 24 requests, 5 PIR calls, 2.49 MB up, 5.61 MB
  down; the scan of 76,098 entries 1.23 s on 8 threads.
- First sync, test wallet A, the local server, the Metal scan: 544 ms, the scan 71 ms; test wallet B 408 ms.
- First sync, test wallet A, the public server: 7.60 s, 24 requests, 5 PIR calls, 2.49 MB up, 5.65 MB down; the same
  bytes from the local server in 820 ms. The difference is the round trips, 150 to 400 ms each to the public server.
- A following sync at every height: 1.62 to 2.21 s from the public server, 156 to 266 ms from the local server; 5 PIR
  calls, 341.7 kB up, 61.5 to 98.3 kB down.
- The second launch's sync, 30 heights after the first: 17 requests, 341.7 kB up, 145.3 kB down, 222 ms; the wallet
  opened from the Keychain with no words typed.
- Each padding policy, the public test phrase: bytes up `full` 8.04 MB, `pad8` 2.01 MB, `pad4` 1.01 MB, `pow2` 251.3 kB,
  `none` 40.2 kB in one call; every request equal to `umbra-sync --padding`'s.
- Following the public server over `wss://` for 5 minutes 41 seconds: 56 heights, 22.2 kB, 0 gaps.
- Test wallet A in the app equal to `umbra-sync`'s reading: the same tokens, balances, counts of coins, Dust total and
  chains, and addresses.

2026-12-02, the "iPhone Air" simulator (iOS 26.3.1), Debug build, test wallet A, the local server:

- First sync: 25 requests, every file and both manifests at one height. The sync opening Send makes: 137 ms, 18
  requests.

## The scan

2026-12-01, a made-up commitments file, release builds; Metal the best of three calls up to 70,000 entries. Every
comparison gave the Metal scan the CPU scan's matches.

| Entries (matches) | Mac, Metal | Mac, CPU 8 threads | "iPhone 17" simulator, Metal | Simulator, CPU 8 threads |
|---|---|---|---|---|
| 16,384 (11) | 0.98 µs an entry | 48.43 µs ¹ | 1.10 µs | 46.71 µs ¹ |
| 70,000 (38) | 0.78 µs | 18.24 µs | 0.82 µs | 16.91 µs |
| 1,000,000 (475) | 0.69 µs (686 ms) | 13.44 µs (13.4 s) | 0.70 µs (704 ms) | 12.44 µs (12.4 s) |
| 2,000,000 (940) | 0.69 µs (1.37 s) | 13.66 µs (27.3 s) | 0.71 µs (1.41 s) | 12.06 µs (24.1 s) |

¹ Two pieces of 8,192 entries: two threads at work.

- The local server's commitments file (76,102 entries), 2026-12-01, Mac: 0.71 µs an entry with Metal, 16.2 µs on the
  CPU; test wallet A 27 matches, wallet B 15, equal on both. `umbra-sync`'s first sync of wallet A: 534 ms with Metal
  (the scan 66 ms), 1.76 s with the CPU (the scan 1.29 s).
- The kernels' compile time, 2026-12-01, "iPhone 17" simulator: 1,079 ms at the app's first launch (the source 706
  ms, the pipelines 373 ms), 11 ms at a later launch; the known scan 8 to 16 ms.

## Memory

2026-12-01, the "iPhone 17" simulator, Release build, test wallet A (`phys_footprint` of the app's process):

- The peak during the first sync at the first launch: 76.0 MB with the Metal scan, 84.1 MB with the CPU scan.
- Five minutes of following at every height, the Wallet screen in view: 63.9 to 77.6 MB, 64.7 MB the median, no growth.
- In the simulator the GPU's buffers may live on the Mac's side and not count; on a phone they do (about 22 MB a chunk
  of 32,768 entries).

## Proving

2026-12-01, the "iPhone Air" simulator (iOS 26.3.1), the two test transactions (made-up keys):

- A Zswap transfer (3 proofs) in 2.9 s with 8 threads, 12.5 s with 1; a Dust spend in 0.26 s with 8 threads, 1.13 s
  with 1. The app's peak 472 to 719 MiB, the material and the earlier proof's memory included.
- The proving material from Midnight's data provider: 10.4 s for the 12 files (29.9 MB).
- On the Mac (`ProverLiveTests`, 4 threads): the Zswap transfer in 3.90 s, the Dust spend in 0.36 s.
- Every transaction proved (2 on the Mac, 14 in the app) accepted and applied by a native ledger verifier
  (`midnight-ledger-v9` 1.0.2 with `proof-verifying`); every copy with one byte changed refused; each hash the app
  showed equal to the ledger package's `transactionHash()`.

## Sending

- 2026-12-02, "iPhone Air" simulator, a UI test's transfer of 2 coins with change (5 proofs) to the stand-in node: Build
  47 ms, the root 40 ms, Prove 3.98 s with 8 threads, the verdict 32 ms, Submit 200 ms. The 12 transactions the
  stand-in received accepted and applied by the native verifier.
- 2026-12-02, "iPhone Air" simulator, Debug build, a transfer on Preprod: 1 pssUSD from test wallet A to test wallet B
  through the local server and `wss://preprod-rpc.zkdojo.com`; one coin of 100 spent, change 99; Build 56 ms, the root
  against the node 1.12 s, Prove 3.03 s (4 proofs, 8 threads, 18.5 kB), the verdict 1.18 s, Submit 18.84 s to
  "finalized in block 3,672,993" (4.6 s to the block). Fee 0.3855 DUST, equal to the drafts of the same transfer by
  `umbra-sync` and by the web wallet. Transaction hash
  `3c735564630cad92729737a12bd3343d1a070f876bc84b4e4cb0c16ee823269f`.
- 2026-12-02, Mac, `compare-transfer.sh`, test wallet A at a pinned height: 10 cases, 8 drafted and 2 refused alike,
  1,506 values and checks equal, the fee within 0.0019 %.
- 2026-12-01, Mac, `TransferTests` on the synthetic chain: every coin and fee-coin choice equal to the web wallet's; for
  the 6 transfers drafted, the review equal in every figure but the two new commitments, the fee within 0.0032 %.
- 2026-12-01, Mac, `compare-node.sh`: in each of the stand-in node's 8 ways of answering, Swift's results equal the web
  wallet's, and the stand-in received the same 89 requests from each client.

## The app's size

2026-12-01, Release, arm64, with the prover linked: 21.67 MB for a phone (14.68 MB with its symbols stripped), 21.55
MB for the simulator (14.56 MB stripped).

## The platforms' round trip

2026-11-25, the same IPIR+SP round trip on every platform against one native server: for each of three tables, the
client loaded the masks and made 7 requests (5 for wasmtime), and every decoded row equalled the table's row byte for
byte. Times are medians of the client's own work, without the network; the simulator and the emulator run at close to
the Mac's speed, not a phone's.

| Platform | Code | Query build, ms (2048² / 8192×4096 / 32768×2048) | Decode, ms | Masks load, ms | Client binary | Memory |
|---|---|---|---|---|---|---|
| iOS simulator ("iPhone 17", iOS 26.3) | UniFFI Swift | 4.5 / 7.7 / 19.1 | 0.04–0.07 | 1.5 | 0.50 MB (arm64 dylib) | +5.7 to +11.7 MB footprint |
| Android emulator (API 35, arm64-v8a) | UniFFI Kotlin + JNA | 6.2 / 9.3 / 26.1 | 0.76–1.35 | 2.9–21.0 ¹ | 0.57 MB (arm64 `.so`) | 7.0–8.4 MB native heap ² |
| Browser (Chromium) | C-ABI wasm | 7.3 / 12.1 / 30.3 | ≤ 0.1 ³ | 2.5–7.1 | 157,625 B (wasm) | 2.2–3.5 MB wasm memory |
| Node 24.9 | C-ABI wasm | 7.4 / 12.4 / 30.7 | 0.03–0.06 | 2.6–5.7 | the same wasm | 2.2–3.5 MB wasm memory |
| macOS, native Rust | Rust | 5.7 / 7.5 / 18.9 | 0.02–0.04 | 1.4–2.0 | — | 2.6–10.1 MB peak RSS ² |
| wasmtime 36, Cranelift JIT, macOS | the same wasm | 10.0 / 17.3 / 43.4 | 0.02–0.04 | 2.6–3.2 | wasm + 7.5 MB runtime | 2.2–4.6 MB wasm memory |
| wasmtime 36, Pulley interpreter, macOS | the same wasm | 230 / 401 / 1,045 | 0.57–1.10 | 48–64 | wasm + 7.5 MB runtime | 2.2–4.6 MB wasm memory |

¹ The first load includes loading the library through JNA. ² The whole process. ³ The browser clamps
`performance.now()` to 0.1 ms.

| Table | Masks (once a table) | Request | Answer | Decoded row |
|---|---|---|---|---|
| 2,048 × 2,048 | 14,884 B | 40,228 B | 5,700 B | 4,096 B |
| 8,192 × 4,096 | 29,732 B | 77,860 B | 11,332 B | 8,192 B |
| 32,768 × 2,048 | 14,884 B | 228,388 B | 5,700 B | 4,096 B |

UniFFI on iOS and Android and the C-ABI wasm on the Web run one Rust crate at native speed. The wasm in an embedded
runtime on iOS would need an interpreter (no JIT is allowed there), 40 to 55 times slower: a second a query at the
row cap. Every report and the build steps:
[platform-results-2026-11-25.md](https://github.com/midnight-experiments/universal-gpu-reinspire-client/blob/main/docs/platform-results-2026-11-25.md).

## Not measured

- This app on a phone: a sync's time by phase, the scan's microseconds an entry, the kernels' compile time, the peak
  memory, a proof's time, and what a scan or a proof does when iOS suspends the app.
- The public servers from a phone network; a coin arriving while the app follows.
- A GPU scan that fails in the middle (the simulator does not refuse GPU work in the background); an iOS 16 device.
- A refusal, an expired root or a silence from a real node (the stand-in's only); a transfer that never reaches a
  block, in the app.
