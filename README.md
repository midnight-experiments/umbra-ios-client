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
| `Sources/UmbraWallet/` | the wallet, ported from the web wallet's `src/` (`umbra-web-client`): HTTP and its meter, the PIR reader and its padding, storage, the scan over the CPU's cores, the shielded sync, the Dust sync, the following of new heights over a WebSocket (`Follow.swift`), the wallet and its view |
| `Sources/umbra-sync/` | the macOS command line: one sync of a wallet, its reading written as the web wallet's `scripts/headless-sync.ts` writes it |
| `Tests/UmbraWalletTests/` | the web wallet's tests ported case for case (`shielded`, `padding`, `pir`, `dust`), the vectors that need the ledger's functions (Dust first coins, commitment and generation paths, the walk and the check of the chains), the requests, the tail reads and the `ETag` check, the incremental path and its delay, the stores and the journal a failed sync rolls back; the following of new heights (`FollowTests`; `TopicTests`, the web wallet's own test of its follower ported, against a stand-in module) and against a real server (`FollowLiveTests`) |
| `scripts/stand-in-server.mjs`, `compare-web-wallet.*`, `dust-value-at.mts`, `failure-cases.sh` | the tools that compare `umbra-sync` with the web wallet against a real server, and its failure cases; the stand-in pins every file at one height with that height's `ETag` (`--pin`), relays the topics' WebSocket, with made-up frames between the server's (`--topics --made-up-frames`), and has control routes a running test calls to mark its log, hold a request, close a module's requests, cut the WebSocket or turn the made-up frames off (`--control`) |
| `App/project.yml` | the iOS app "UmbraDB PIR Wallet" and its UI tests, generated with XcodeGen into `App/UmbraWalletApp.xcodeproj` (not committed) |
| `App/UmbraWalletApp/` | the app: its model (an actor that owns the wallet), the Keychain store, the configuration, and the web wallet's screens in SwiftUI |
| `App/UmbraWalletAppUITests/` | the UI tests (against a stand-in server, and with a fixture wallet), and a screenshot tour of the fixture wallet |
| `App/icon/make-icon.swift` | draws the app's icon |
| `scripts/app.sh`, `scripts/ui-test.sh` | build, install and launch the app on a simulator; run its UI tests |
| `scripts/compare-app-requests.mjs` | the app's requests, as the stand-in or the relay recorded them, against an `umbra-sync` reading: the same routes, and each PIR call's padded count and bytes |
| `scripts/run-device.sh`, `scripts/lan-relay.mjs` | build, install and launch the app on an iPhone (it reaches the public Preprod servers); a relay to a server on the Mac for a phone on the local network (HTTP and the topics' WebSocket, the API port only), not needed with the public servers and not used |
| `docs/app/` | a screenshot of each of the app's screens |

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
derived from a record or a spend, and the parameters' own bytes; the Rust library gives those, and
`Tests/UmbraWalletTests/` asserts the first two (the parameters' bytes wait for sending).

## UmbraWallet and umbra-sync

`UmbraWallet` (`Sources/UmbraWallet/`) is the wallet over `UmbraClient` and the Rust library, synced as the web wallet
syncs it, every file at one block height T (UmbraDB's `docs/private-sync/common/public-files.md`, "Every file at one
height"). The shielded half: the files' missing bytes as of T, the scan on the device, the manifest of T, the
candidates' records and the paths by padded PIR calls at T, the spends from the nullifier file. The Dust half
(`Sync/Dust.swift`): the first-coins map scanned with the wallet's Dust key and the candidates' records by PIR, the
spend file from the chunk holding its next entry (kept as the file's bytes and decoded at each start), the walk of each
chain through it with the ledger's nullifier and successor (no request), one call to `paths` that checks every coin the
walk reached and gives each chain's last coin its path, one call to `generation-paths` for the Night records' paths,
the change log of the Nights spent, and each chain's value at a time. The two halves run at the same time, and each
reads its files at the same time. A half whose sync fails goes back to what it held, in memory and in storage
(`Storage/SyncJournal.swift`); the other half's result stands.

| Step | Shielded (`mod-shielded`) | Dust (`mod-dust`) |
|---|---|---|
| The target height T | A topic message's height (the next one in step, or the one that showed a missed height); else the server's height: the `X-Umbra-Height` of the latest file route's `416` to a range no file reaches (`GET /mod-shielded/file/commitments`, `Range: bytes=1125899906842624-`), never below a height the wallet saw or holds its files at | The same T |
| Every file's missing bytes as of T, at the same time | `GET /mod-shielded/<T>/file/<name>` of `commitments`, `nullifiers`, the group roots `paths`: `Range: bytes=<bytes held>-`, no `If-Match`, again from the byte after the last received until an answer reaches the file's end (or from the date map's pointer, read whole as of T at a first sync, after a step back of 0 to 30 days). T is stored with the files | The first-coins map, its change log (a wallet holding a count of it), the group roots of the commitment tree; `spends` from the chunk holding its next entry, after that chunk's entry of `spends-chunks`, its further ranges under the first answer's `ETag` |
| T refused | `409 height-ahead` (T not published yet): asked again after 1, 2, 4, 8, then every 10 s, with no bound; but a missed message's height above the server's committed height (the `409`'s `X-Umbra-Height`: a frame may name a height no server reached) is dropped for that committed height at once. `410 height-gone` or `410 file-changed`: both halves read every file again as of the `latest` the refusal names, at most 5 times an update; a new chain or era starts the half again | The same |
| Checks of the files (`Sync/FileCheck.swift`) | Each copy held from byte 0, after the answer that reached the file's end (a `416` of the size held too): its `etag` computed again (the SHA-256 of the bytes, kept running beside the copy, hashed with the genesis, the era, the module and the name) equals T's `ETag`. A difference appends nothing: the manifest of T says whether the chain or the era changed (the update starts again), otherwise the file is read whole again and must hash to its own `ETag`. A first sync's files are checked against the manifest of T, which gives the genesis | The same, `spends` included (its full chunks' running hash and the bytes read); `generation-paths` against the manifest's `etag`. Not checked: a copy held from a date's pointer, the change log (not kept) |
| On the device | The scan of the new commitment entries (Metal, or the CPU's threads): every match is a candidate, found at T; every coin's nullifier against the new nullifier entries | The map against the Dust public key: every match is a candidate; the change log's entries of the wallet's own Night records |
| Manifest of T (a private read, or a wallet that knows no chain yet) | `GET /mod-shielded/<T>/manifest`, asked again while T is ahead; each file's count is its count, each file held from byte 0 hashes to its `etag`. Never the latest manifest | The same, genesis and era checked; the generation tree's group roots read as of T with its `etag` in `If-Match` |
| Masks | Every block served of `commitments` and `paths` at T; a returning wallet only the blocks that changed | The same for `paths`, `first-coins`, `generation-paths` |
| PIR calls, padded, at T | `commitments`: the candidates' records, each settled by decrypting the coin and recomputing its commitment. `paths`: the groups of the coins it holds no full record of | `first-coins`: the candidates' records. `paths`: the group of every coin the walk reached. `generation-paths`: the groups of the chains' Night records |
| With no request | Spends, from the nullifier file's 7 bytes | Where a chain goes, from the spend file's 4 bytes (the walk) |

`umbra-sync` syncs one wallet on the Mac. The mnemonic is read from an environment
variable (`PSS_MNEMONIC_A` by default) and is never printed or written; the wallet's data is kept in memory, or in a
folder with `--storage`:

```sh
swift build -c release --product umbra-sync
(set -a; . <a file that sets PSS_MNEMONIC_A>; set +a; .build/release/umbra-sync --server http://127.0.0.1:10540 --padding full --out reading.json)
```

The options are `headless-sync.ts`'s: `--env`, `--syncs`, `--wait`, `--history`, `--genesis`, `--start-date`,
`--calls`, `--short`, `--no-dust`; and `--storage DIR`, `--scan metal|cpu` (the scan on the Mac's GPU, the default, or
on the CPU's threads; see "The scan on the GPU" below), `--scan-threads N`, and `--at TIME`, the time the view values
the Dust at (by default when the view is made).

`scripts/compare-web-wallet.sh` syncs one wallet with `umbra-sync` and then with the web wallet's `headless-sync.ts`
through `scripts/stand-in-server.mjs`, which pins the server's state at one height H (it answers the request for the
server's height with H, and the routes as of H as they were then, the Dust spend file and generation roots held from
the pin) so both read the same height, and compares the two readings field by field and the requests phase by phase
(`compare-web-wallet.mjs`). What the Dust is worth depends on the time: the web wallet's chains are valued with its own
functions at `umbra-sync`'s time (`dust-value-at.mts`), and at a second time when a chain still gains.
`scripts/failure-cases.sh` (not brought to the routes by height yet) ran a stored wallet through the stand-in while it
answered another genesis, `412`, a height that left the window, closed every connection, or closed the Dust routes
alone, and checked the reason is reported and both halves unchanged.

Measured on 2026-12-02 (UTC) against a local Preprod server of UmbraDB `96998ed9` (an M4 Max), padding `pow2`:

| Run | Requests | PIR calls | Up | Down |
|---|---|---|---|---|
| First sync, wallet A (`SyncLiveTests`) | 25 | 5 | 2.49 MB | 5.71 MB |
| Second sync, wallet A, a few seconds later | 17 | 5 | 341.7 kB | 99.7 kB |
| First and second sync, the web wallet's at the same height (`compare-web-wallet.sh`) | 25; 17 | 5 | 2.49 MB | 5.71 MB |
| An update that finds nothing, the WebSocket down (each 10 s) | 9 | 0 | 0 | the files' new bytes |
| An update at a missed height, finding nothing | 8 | 0 | 0 | the files' new bytes |
| In step with the WebSocket, a minute of heights | 0 | 0 | 0 | 0 |

A first sync: the server's height, the 7 files as of it, the 2 manifests of that height, 8 blocks of masks,
`generation-paths`, the 5 calls, the ledger parameters. A second sync: the height, every file's tail (a `416` when it
did not grow; the chunk of `spends` still filling, `spends-chunks`), the 2 manifests, the masks that changed, the 5
calls, the parameters. Every request but the server's height and the parameters names T; none reads the latest
manifest. Both test wallets' readings (every coin field, the balances, the Dust chains and their value at two times)
equal the web wallet's at the same height (`compare-web-wallet.sh`, the web wallet at `24d3685`), and those before the
change: wallet A 28 coins (19 spent), wallet B 16 coins (none spent), Dust 50,000 in 2 chains each. The requests are
the web wallet's but one: `generation-paths` as of T carries the manifest's `etag` in `If-Match` here (the
specification's FR-011), none there; the phases are named apart (the web wallet's `· check` phases). Not measured: a phone, and a
wallet with a Night spent or a chain that moved between two syncs (neither test wallet has one).

### Updates between syncs, and following new heights

A sync, which reads the manifests and the masks and makes the PIR calls whatever the scan found, runs when the wallet's
user asks (in the app: opening or unlocking the wallet, Incremental Sync, Full Sync, Sync now, Resync, Save Changes and
Sync). No sync runs on a schedule. Every other update runs the same path (`Wallet.update`), per module, both at once,
every file at one target height T:

1. every file's missing bytes as of T (a topic message in step brought them already);
2. the scan for the wallet's own entries, the spends the new nullifier entries show, the change log's entries of its
   Night records, and whether a Dust chain waits for a check (it moved in spend entries the last sync did not walk, or
   its last check left a coin unread). What is found shows as incoming;
3. the manifest of T, only when a private read is due;
4. the masks that changed and the calls at T, only when a private read is due: what a sync sends, padded as always.

A private read is due once something waits and the wallet's delay (`WalletOptions.readDelay`, in blocks, 0 by default:
at once) has passed since the oldest of it was found: a candidate keeps the height it was found at (T), and
`Wallet.heightSeen` is the latest height the wallet knows (the topic's frames, the answers' `X-Umbra-Height`, the
target heights). The same delay applies whichever way the bytes came. With nothing found an update sends no manifest,
mask or call, so the server sees calls only after an update that found something. A half's private read is made once
an update; both halves read privately when it is due.

The path runs for a topic message in step (its bytes are step 1), a return after a minute away (the app), a missed
height, and about every 10 seconds while the WebSocket is down. `Follow.swift` ports the web wallet's `Follow`: one
WebSocket to the server (`ws://` for `http://`), subscribed to `mod-shielded.generations` and `mod-dust.generations`.

- A message applies only when its height follows the height the files are at (`Wallet.filesAt`: an update's T, then
  each message applied). Its bytes are appended to the files held, in place, and compared with the wallet's keys on
  the device: a new output of the wallet's is a candidate, shown as incoming; a spend of one of its coins shows at
  once. Nothing is sent unless something found is due for its private read, at the height the messages left the files
  at (the group roots and the spend file's bytes, which a message does not carry, are read as of it first). One at or
  below the files' height is already held.
- A missed height with the socket up (a message past the next one, or one while out of step): an update at the
  height of the latest such message, with no request for the server's height; after it every file is at that height,
  in step. The WebSocket connected again, or an unreadable frame: an update at the server's height.
- The socket down (it opens again 3 seconds after it closed, and nothing is replayed): an update at the server's height
  about every 10 seconds.
- In step with the socket up and nothing due: nothing is sent at all.

Messages that arrive while the wallet works (a sync, an update) wait for its end and are then taken by the same rule.
The files a message grew are saved with the wallet's state within 30 seconds (the spend file only by a read of it: a
message's spend entries stay in memory). The socket's record keeps its state, its counts (frames, gaps, updates while
down and to get in step) and the last 50 frames, each message's entry sizes and what became of it.

The wallet is not an actor: a follower and its wallet are driven from their owner's actor (the app's model), which
runs the syncs and the follower's work in its line of requests and tells the follower of each sync. A frame whose
messages break the topic's schema is unreadable and counted as a gap, where the web wallet would throw part way
through it.

`TopicTests` checks the path against a stand-in `mod-shielded` whose files grow with the fixture chain (it serves every
file and its manifest as of each height published, `409` above it, `410` below its window, names its committed height
in `X-Umbra-Height`, and serves no masks, so a private read shows as the manifest of the height and a masks request):
an update that finds nothing (the server's height, every file as of it), one at a missed height (every file as of it,
no height asked), a height ahead asked again until published, a height gone moving every file to the refusal's latest,
five moves at most, a range hit and a topic hit read at once at a delay of 0 and only after the delay above it; and it
ports the web wallet's own test of its follower (`test/follow.test.ts`): in step nothing; after a gap every file as of
the message's height; with the socket cut the server's height and every file as of it; back, the same, then nothing;
no manifest, mask or call, no sync. `FollowLiveTests` follows a real server through the system's WebSocket when
`UMBRA_FOLLOW_SERVER` names it: heights applied with no request at all while in step, and a sync after them passes (the
files the messages extended hash to the answers' `ETag`).

```sh
UMBRA_FOLLOW_SERVER=http://127.0.0.1:10540 swift test --filter FollowLiveTests
```

### The scan on the GPU

The scan of the commitments file runs on the GPU through Metal (`Sources/UmbraWallet/MetalScan.swift`), as the web
wallet runs its scan on WebGPU (`src/scan/gpu.ts`): the 32-bit-limb kernels and their Swift host of
[ios-shielded-umbra-sync](https://github.com/midnight-experiments/ios-shielded-umbra-sync) (`Metal/PssScanW32.msl` and
`Metal/MetalScanner.swift`, copied at its commit `dcaf0d3`, each file opening with where it comes from; the kernels are
generated there by a script that needs code that repository does not hold, so the generated file is what is copied).

- **Compiled at run time**: the kernels' source is a resource of `UmbraWallet`, named `.msl` so that no build compiles
  it (this Xcode has no offline Metal compiler), and compiled with `MTLDevice.makeLibrary(source:)` as Metal Shading
  Language 3.0, the newest an iOS 16 device has. The app compiles it at launch, off the main thread, when Config
  chooses Metal; `umbra-sync` before it opens the wallet. Nothing in the copied host needs more than iOS 16 or macOS
  13, so neither an availability guard nor a higher deployment target was needed.
- **Checked before it is used**: a known scan (UmbraDB's fixture chain, 15 entries, a public test secret; from the Rust
  repository's `scan/webgpu/self-test.ts`) runs on the GPU and its matches are compared; other matches, and the GPU is
  not used.
- **The CPU's cores otherwise**, with the reason in the scan's name, which Details shows: no Metal device, kernels that
  do not compile, a known scan with other matches, the app not in the foreground (iOS refuses GPU work from the
  background; the app tells the scan of every change of its scene), or a GPU scan that throws (a command buffer
  refused because the app left the foreground in the middle of it, a lost device). A fallback never fails the sync.
  Every match, whichever scan found it, is confirmed with the CPU kernel, one test a match.
- **The secret**: the GPU needs the encryption secret key's scalar, which the Rust library keeps. Its one binding that
  gives a secret, `WalletKeys.gpuScanSecret()`, hands a copy for one scan: the scan zeroes it after the call (and the
  digits made from it), never stores, logs or sends it, and releases the GPU's buffers, which hold the products of the
  last chunk's points and the secret. The scalar finds and reads the wallet's shielded coins; it cannot spend them. The
  copies the bindings make on the way are freed without being zeroed.
- **Config** chooses Metal (the default) or the CPU's cores; `umbra-sync --scan metal|cpu`, `metal` by default.

```sh
swift test --filter MetalScanTests                                   # the files of 16,384 and 70,000 entries, the fallbacks
UMBRA_SCAN_LARGE=1 swift test -c release -Xswiftc -enable-testing --filter MetalScanTests   # and 1,000,000, 2,000,000
UMBRA_SCAN_SERVER=http://127.0.0.1:10540 swift test --filter MetalScanLiveTests   # PSS_MNEMONIC_A or _B in the environment
```

`MetalScanTests` compares the Metal scan's matches with the CPU scan's on UmbraDB's scan vectors and on made-up files:
a pool of 112 points the ledger accepts, random 4-byte tags, the wallet's matches placed at known positions, and every
few hundred entries an entry of zeros, random bytes, one of the four points of small order, or a pool point plus the
point of order 2, 24 of these given their own value's 4 bytes so that the GPU's subgroup check must refuse them. It
also checks the known scan against the vectors, the binding's scalar against `scan.json`, and each fallback. Each
comparison prints a `SCAN-MEASURE` line. `MetalScanLiveTests` syncs a test wallet from a server and scans the file it
holds with both.

Measured on 2026-12-01 (UTC), an Apple M4 Max: **the Mac's and the simulator's figures, both on the Mac's GPU, not a
phone's.** Every comparison gave the Metal scan the CPU scan's matches.

| Made-up file, entries (matches) | Mac, Metal | Mac, CPU 8 threads | Simulator, Metal | Simulator, CPU 8 threads |
|---|---|---|---|---|
| 16,384 (11) | 0.98 µs an entry | 48.43 µs ¹ | 1.10 µs | 46.71 µs ¹ |
| 70,000 (38) | 0.78 µs | 18.24 µs | 0.82 µs | 16.91 µs |
| 1,000,000 (475) | 0.69 µs (686 ms) | 13.44 µs (13.4 s) | 0.70 µs (704 ms) | 12.44 µs (12.4 s) |
| 2,000,000 (940) | 0.69 µs (1.37 s) | 13.66 µs (27.3 s) | 0.71 µs (1.41 s) | 12.06 µs (24.1 s) |

¹ Two pieces of 8,192 entries: two threads at work. Release builds; Metal the best of three calls up to 70,000
entries, one call above. The simulator's are the package's tests on the "iPhone 17" simulator (iOS 26.3).

- **Both test wallets' commitments file** from the local Preprod server (76,102 entries): wallet A 27 matches, wallet
  B 15, the Metal scan's equal to the CPU scan's (Mac: 0.71 µs an entry against 16.2). `umbra-sync --scan metal` and
  `--scan cpu`: the coins, the balances and the Dust chains equal; a first sync of wallet A 534 ms with Metal (the scan
  66 ms) against 1.76 s with the CPU (the scan 1.29 s); wallet B 338 ms against 1.59 s.
- **The app on the simulator** (Release build, wallet A): a first sync 544 ms with Metal (the scan 71 ms) against
  1.76 s with the CPU (the scan 1.25 s), the coins stored equal to each other and to `umbra-sync`'s; wallet B's first
  sync 408 ms (the scan 72 ms), its coins equal to `umbra-sync`'s. Measure the scan: Metal 1.19 µs at 75,000 entries,
  0.82 at 250,000, 0.69 at 1,000,000; the CPU's threads 16.75 µs at 75,000, with the same matches as Metal (16 for
  wallet A, 3 for wallet B).
- **The kernels' compile time**: the app's first launch 1,079 ms (the source 706 ms, the pipelines 373 ms), a later
  launch 11 ms; a salted source (what a first launch pays) 392 ms on the Mac and 371 ms in the simulator's test host,
  2 to 6 ms once Metal's cache holds them; the known scan 8 to 16 ms.
- **Memory**: the app's peak (`phys_footprint_peak`) during wallet A's first sync with Metal at its first launch 76.0
  MB (84.1 MB with the CPU scan in the earlier measurement). In the simulator the GPU's private buffers may live on the
  Mac's side and not count in the app's footprint; on a phone they do (unified memory, about 22 MB a chunk of 32,768
  entries).
- **Not measured**: a phone (the plan's task 7.4: the microseconds an entry, the compile time at a first launch, the
  watchdog, a scan when the app leaves the foreground); a GPU scan that fails in the middle (the simulator does not
  refuse GPU work in the background, so the fallback after a failed command buffer was not exercised; a scan asked for
  in the background was); an iOS 16 device.

## The app: UmbraDB PIR Wallet

`App/` is the iOS app over `UmbraWallet`: the web wallet's screens ([umbra-web-client](https://github.com/midnight-experiments/umbra-web-client),
`src/ui/main.ts`) in native SwiftUI, in the same content and order. A wallet is created (24 new words, shown once) or
restored from its mnemonic (12 to 24 words) or a 32-byte Zswap seed in hex; a phrase that is not a valid BIP-39 mnemonic
is refused before anything is derived. The secret is kept in this device's Keychain only (readable while the device is
unlocked, never synchronized, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), so the next launch opens the wallet with no
words typed; what a sync reads is kept in Application Support, excluded from backups, so the next sync reads only what is
new. Logout, after a confirmation, deletes the Keychain entry and everything synced for the wallet, from every server,
and returns to the first screen; Config's settings stay.

- **Wallet** (on the brand's blue): the Dust total, its chains on a tap (a wallet opened from a Zswap seed says instead that
  it has no Dust key); one row a shielded token, its coins one line each,
  a coin's position, spend, path and commitment on a tap; "Read where coins were spent". A wallet with nothing synced
  yet (just opened, after Full Sync's drop, or moved to a server or a configuration that keeps nothing) shows its
  first sync instead of balances of nothing: "Syncing", a bar of the phases done of those a first sync runs (18 with
  Dust, 9 without: each half's files, scan, manifest, masks, calls, then the ledger's parameters; the bar only moves
  forward), the phases under way in words ("Reading the commitments file; Reading the Dust files", "Scanning for this
  wallet's coins"…: the two halves run at once) and which of them it is. A first sync whose shielded half fails shows
  its reason and Try again, and no bar. A later sync leaves the balances on the screen. Coins the scan found and no
  sync has confirmed show in a banner, "N incoming coins", with when an update reads them privately ("in 3 blocks", or
  at the next update) and Sync now, which reads them at once.
- **The tab bar**: Wallet, Receive, Send, Details and Config while a wallet is open; Wallet, Details and Config with no
  wallet open. Receive (the three addresses, each with Copy) and Send open their sheets over the screen shown, from any
  screen: the screen does not change and the entry is never selected. VoiceOver reads their names, then "Opens the
  Receive sheet over this screen" (or Send); iOS still calls every entry of a tab bar a tab, and the app cannot
  change that.
- **Details** (light): sections that start folded, their headers alone (a tap opens or closes one; each stays as it was
  left while the app runs, and all are folded again at a launch and when a wallet is opened). At the top, always, the
  last full sync and the last incremental sync, each with its duration and time in the header (or "None yet" inside),
  phase by phase (requests, PIR calls, bytes up and down, time), its log and every request the server received; a
  sync that runs shows its phases in the section of its kind, under the header of the last one and "Syncing…". The
  wallet keeps its last 60 reports in memory and, apart from them, its last full sync's and its last incremental
  sync's, which it also saves with its data (`reports.plist` beside the wallet's state, about 10 kB for a full sync of
  24 requests and an incremental one of 11, written when a sync of either kind ends): a full sync stays at the top
  however many syncs came after it, and both show at a launch before its own sync ends. Data of an earlier build (no
  file), a file that cannot be read or one of another format show "None yet". Logout and Full Sync delete the file
  with the rest. Under them the last update, kept in memory: the last incremental update between syncs, named apart
  from them ("update", or "update, read privately" when it read what it found), its time, phases and requests. Then the WebSocket (its state in
  the header): since when, its address and topics, the heights received, the characters received, the heights the
  files are at, whether they are in step, the gaps, the updates made while it was down and to get back in step, the
  delay before a private read ("at once" at 0), the last 4 frames with what became of each and a sheet of all 50, Stop WebSocket and
  Resync; the tables' sizes and what is held; the scan: which ran last ("metal (…)", or "cpu (8 threads), Metal not
  used: …" with the reason), how the Metal kernels were compiled and checked at this launch, and a measurement of each
  scan; the ledger parameters; the earlier syncs, the read of where coins were spent and the updates among them by
  their own names: the last 4, and "See all N syncs", a sheet of every one.
- **Config** (dark): the Preprod servers, two buttons that put an UmbraDB server's address in its field (Public, the
  default, and This Mac); the UmbraDB server, the proof server and the node, each with a Test that asks the address as
  typed whether it answers (and sends nothing of the wallet); the network and the genesis expected; the start date, the scan
  of the commitments file (Metal, or the CPU's cores), the padding of the PIR calls, keeping synced data, the following
  of new heights, the delay in blocks before what an update found is read privately (0, the default: "Read what is
  found at once"); Save Changes and Sync ("Save Changes" with no wallet open) and Restore Default Settings, each on a
  row of its own; Logout, which asks first: the wallet's words (or its Zswap seed) are needed to open it again.
- **The status at the top of every screen**: a dot (green while new heights arrive and apply, amber while the socket
  connects or the files are put in step, beating during a sync the screens started) and the height the files are at.
  A tap opens a popover, a list of rows: Last sync (when it ended, in UTC, and how long it took; "Not synced yet" before
  the first; the steps under way while one runs), KB up and KB down (what the last sync sent and received, in kilobytes
  of 1,000 bytes), WebSocket enabled (Yes, connected or connecting, while new heights are followed; No otherwise),
  Files ("In step with the WebSocket", "Being put in step", "Tails read every 10 s", "Read by syncs only"), Files' last
  height, Incoming (the coins the scan found that no sync has confirmed) and Last update (when, its requests and PIR
  calls, what it brought down); a problem's message; then three buttons a row wide:
  Incremental Sync, Full Sync (it deletes what is synced for the wallet on this device, from every server, keeps the
  key, reads everything again and follows again if it followed; no confirmation) and Details. Both sync buttons are
  disabled while a sync runs. The popover is 340 points wide (an iPhone 13's screen is 390) and as tall as its list,
  up to the screen's height less 220 points, where it scrolls: at the accessibility text sizes each row puts its value
  under its name. On iOS 16.0 to 16.3 it is a sheet (not seen here: no simulator of them). On iOS 26
  the system draws a bubble around it: the label has 6 points of its own before the dot and 5 after the height, so
  the dot and the last digit are each about 10 points from the bubble's edge (measured on the "iPhone 17" simulator for
  seven and eight digits, the "–" before a first sync, each kind of dot, the three screens and the largest text size).
  The beat is the dot's opacity, computed from the clock on each frame inside its 10 points; it is not an animation, so
  no change of the bar's layout is carried and repeated by it. Not checked on iOS 16 to 18, where there is no bubble
  (no simulator of them here).

**When the app reads what** (on by default: following new heights, and a delay of 0). A sync runs when the user asks:
opening the wallet (at launch from the Keychain, Restore, Create), Incremental Sync and Full Sync, Sync now on the
incoming banner, Resync, Save Changes and Sync; and when the device was locked while the app was away
(`protectedDataWillBecomeUnavailable`), the return counts as unlocking the wallet and syncs. Every other update is the
incremental path above: a return after a minute or more away (`AppModel.returnAfterSeconds`), a height the WebSocket
missed, every 10 seconds while it is down, a topic message in step; what it finds shows as incoming and is read after
Config's delay. The socket closes when the app leaves the foreground and opens again on return. Stop WebSocket closes it
until Resync, which syncs and opens it again. Opening Send starts no sync here, as Send's sheet sends nothing.

Not built yet: **sending** (the Send sheet checks the token, the address and the amount, and shows the coins the
transfer would spend and the change; Send now cannot be pressed and says so; nothing is proved, signed or submitted).
Unshielded tokens are not read. While the app is not active a plain cover hides the screen, so the system's snapshot
of it never shows words.

### Run it

Needs `Frameworks/` (as for the tests below: `scripts/test.sh`, or the Rust repository's `scripts/build-ios.sh` and the
two copies it makes) and XcodeGen (`brew install xcodegen`). Config starts from the public Preprod servers, over TLS:
UmbraDB at `https://preprod-umbradb.zkdojo.com` and the node at `wss://preprod-rpc.zkdojo.com`, and no proof server, as
the app does not send (`App/project.yml`, `UMBRA_DEFAULT_*`, `UMBRA_PUBLIC_*`). So a wallet syncs with no address typed,
on a simulator or a phone. Config's Preprod servers offer this Mac's UmbraDB server in one tap (This Mac,
`http://127.0.0.1:10540`, `UMBRA_LOCAL_SERVER`; 127.0.0.1 is the Mac, so a phone cannot reach it), then Save; Public
puts the public one back. Plain HTTP is allowed to local addresses only (`NSAllowsLocalNetworking`). Someone else runs
the public servers: the UmbraDB server sees what any UmbraDB server sees (Details says what); the node is reached only
by Config's Test, as the app submits nothing.

```sh
xcrun simctl boot "iPhone 17"
scripts/app.sh                         # XcodeGen, a Debug build, install and launch on the booted simulator
CONFIGURATION=Release scripts/app.sh   # the same in Release
```

The words of a test wallet can reach the Restore field without being typed (and so without a keyboard's or a test's
record of them): put them on the simulator's pasteboard from a variable, inside the command, and press the field's
Paste; the app empties the pasteboard once it has pasted. Simulator.app should not be running meanwhile: it copies the
simulator's pasteboard to the Mac's.

```sh
sh -c 'printf %s "$WORDS" | xcrun simctl pbcopy booted'    # WORDS set from a secrets file, never on a command line
```

### UI tests

```sh
SIMULATOR=<UDID of a booted simulator> scripts/ui-test.sh tests
```

It builds the app and its tests once (`build-for-testing`), starts `scripts/stand-in-server.mjs` on a free port above
10000 in front of the server (`UPSTREAM`, default `http://127.0.0.1:10540`; it only reads from it, records every
request it received, relays the topics' WebSocket and sends a made-up frame after each height's: the same frame again,
text that is not JSON, a topic of no wallet's module, a type the wallet does not know, a height 1,000 ahead; none
appends a byte to a wallet's files, though the gap and the unreadable frame put the files out of step, so the wallet
puts them in step by an update that reads every file as of one height; its control routes let a test mark its log,
hold a request, close a module's requests (by a path's start, or a regular expression over it), count the requests
received, cut the WebSocket or turn the made-up frames off while the test runs), and runs thirty-four tests. No test syncs from the public servers or tests them: a test
that opens a live wallet first types the stand-in's address in Config.

| Test | What it checks |
|---|---|
| `testCreateNewWallet` | through the stand-in: Create new wallet shows 24 words, the wallet syncs, "I saved them" hides them, Logout brings the first screen back |
| `testRestoreWallet` | through the stand-in: Restore's field, Back; a phrase whose checksum fails refused with the field emptied and nothing opened; an empty field; the BIP-39 test phrase of zero entropy opened and synced, its one spent coin shown, and its shielded address equal to `umbra-sync`'s |
| `testEachScreen` | the fixture wallet: the Dust total, the tokens, the status and its popover, Details (the last full sync's phases and requests, the scan measured, the parameters, each section opened), Config's fields and buttons (the public server and node, no proof server), Receive's three addresses |
| `testDetailsFolded` | the fixture wallet: every section of Details folded at launch, the last full sync, the last incremental one and the last update at the top in that order ("None yet" in the second and third), each opened and closed by a tap on its header; after six more syncs the last incremental at the top, the last 4 earlier syncs and "See all 5 syncs", whose sheet lists the 5; a section left open stays open after a visit to another screen; all folded again after a wallet is opened and at a new launch |
| `testFirstSyncProgress` | through the stand-in, a first sync held 12 s at the commitments file and 12 s at the ledger parameters: "Syncing", the bar and "Reading the commitments file…" at the first hold, a larger bar and "Reading the ledger's parameters" at the second, then the balances and no bar |
| `testFirstSyncFailsThenTryAgain` | through the stand-in, every shielded request closed without an answer: "The first sync failed", its reason, Try again and no bar; once the requests answer, Try again syncs and the balances show |
| `testReceiveAndSendInTheTabBar` | the tab bar: Wallet, Details and Config with no wallet open; with the fixture wallet, Wallet, Receive, Send, Details and Config; each sheet opened on the first tap from each of the three screens, twice in a row, and after it closes the same screen shown and selected, Receive and Send never selected; Logout takes the two entries away |
| `testTokenRows` | the fixture wallet: a token's balance and counts, its coins, a coin's position, path and spend height, the Dust chains |
| `testSendForm` | the fixture wallet: each refusal of the form in the web wallet's words (no address, not an address, another kind of address, the wallet's own, a bad amount, more than can be sent, a coin waiting for a sync), Max, the review's coins and change, Send now disabled |
| `testAddressTests` | Config's three Tests against this Mac's server (This Mac tapped), the local proof server and the node (`NODE`, default the Preprod node), and against a port where nothing listens |
| `testPreprodServerChoice` | Config starts from the public server (chosen), the public node and no proof server; one tap on This Mac puts the local server in the field, Save keeps it over a new launch, an address typed is neither, one tap on Public puts the public one back; no wallet is open, so neither server is asked anything |
| `testWebSocketCard` | through the stand-in: the public test phrase follows its topics; the WebSocket card (Connected, the heights, the last 4 frames), the sheet of every frame with what became of each (applied, already held, unreadable, another topic, a gap), Stop WebSocket, and Resync connecting again; its screenshots go to `OUT/shots/` |
| `testPendingBannerWhileFollowing` | the fixture wallet with a made-up following (`-UmbraUITestFixtureFollowing`) and a delay of 5 blocks: "1 incoming coin", "an update reads its amount privately in 3 blocks", and the status's popover "Yes, connected" with the following's height |
| `testSaveAndSyncEachPadding` | through the stand-in, keeping synced data off: each padding policy chosen with the wallet open, Save Changes and Sync, a first sync each time and the policy in Details' figures; a new launch opens the wallet from the Keychain and reads everything again |
| `testStartDate` | the date map read at the first sync with a start date, fewer bytes read; with the date off, every file from its start |
| `testDefaults` | what Save Changes keeps over a new launch, and Restore Default Settings bringing the defaults back (the public server and node, no proof server), kept too |
| `testConfigButtons` | Save Changes (no wallet) and Save Changes and Sync (the fixture wallet) above Restore Default Settings, each on a row of its own and as wide as it; Logout, and neither of the two buttons it replaced |
| `testLogout` | through the stand-in: the public test phrase synced from two servers (the stand-in, and the same as `localhost`) has two stores in the app's folder; Logout asks first (Cancel leaves the wallet open), then shows the first screen with no file of the wallet left; a new launch opens no wallet and keeps Config's settings; the same words open the wallet with a first sync |
| `testReadWhereCoinsWereSpent` | the public phrase's spent coin: "height not read yet", then the height the nullifier table's PIR call reads; in Details the read is an earlier sync by its own name, neither the last full nor an incremental sync |
| `testZswapSeedWallet` | a made-up Zswap seed: a shielded-only wallet that says it has no Dust key, has the shielded address alone (`umbra-sync`'s), follows the shielded topic alone, and never reads `mod-dust` |
| `testCopyButtons`, `testNewWordsCopy` | each Copy of Receive, and a new wallet's words, pasted back on the Restore screen equal to what was shown (the words open the same wallet) |
| `testUpdateOnReturnAfterAMinute` | not following: back from the background within a minute, nothing read; after more than a minute an update, and as the public phrase's scan finds nothing, only the server's height and the files' tails as of it (no manifest, mask or call), no sync, and Details' last update |
| `testBackgroundDuringSync` | the background entered while the stand-in holds a request of Incremental Sync, following and not: the wallet ends synced, unchanged, and following again when it followed |
| `testSyncFailsWhileFollowing` | the stand-in closing every Dust request while the wallet follows: Incremental Sync fails in Details, the wallet keeps what it showed and keeps following, and the next Incremental Sync passes |
| `testNoRequestWithoutTheUser` | through the stand-in, its made-up frames off: the public test phrase (nothing found) in step for a minute (heights applied, no request), the WebSocket cut for a minute (updates: the server's height and every file's tail as of it), back (the same, then nothing for 30 s); no manifest, mask or call, no sync (SC-006 of the ETag project) |
| `testStatusPopover` | the fixture wallet: the popover's eight rows against the fixture ("HH:MM:SS UTC, 1.37 s", 482.7, 3,218.7, No, Read by syncs only, 3,652,800, None, None yet: the last update); Incremental Sync makes an incremental sync, Full Sync a full one (the first among the earlier syncs), the wallet still open; Details opens the Details screen |
| `testStatusPopoverAtRest` | the fixture wallet's made-up following, at the default and the largest accessibility text size, on the Wallet, Details and Config screens: "Yes, connected", "In step with the WebSocket", the following's height, "1 coin" incoming, every row and button inside the popover (scrolled to at the largest size), the popover 340 points wide |
| `testStatusPopoverDuringASyncAndAProblem` | through the stand-in, not following, at both text sizes and on the three screens: a sync held at its shielded manifest (both sync buttons disabled, "Asking the server what it holds" in Last sync), then every Dust request closed (the problem's message, the buttons enabled) |
| `testSyncSectionsAfterARelaunch` | through the stand-in: a full sync and an incremental one; a new launch whose own sync the stand-in holds; both headers read with their durations and times, equal to those before, while that sync waits (the saved reports' size written to `CHECKS/saved-reports.txt`) |
| `testFullSyncKeepsTheKey` | through the stand-in, following: Full Sync makes a new full sync that reads the commitments file again and follows again; a new launch opens the wallet from the Keychain |
| `testMetalScanAndTheChoiceInConfig` | through the stand-in: the first sync scanned on Metal, Details naming it and the kernels' preparation; the measurement of both scans with the same matches; the CPU chosen in Config scanning the next sync, and kept at the next launch |
| `testMetalFallbacksOnTheScreen` | no Metal device, then a known scan with other matches (the Debug build's `-UmbraMetalTest no-device` and `check-fails`): each sync scanned on the CPU, its reason in Details, the coin found |
| `testAScanInTheBackgroundIsTheCPUs` | the stand-in holding the commitments file's read while Home is pressed: the scan comes in the background and is the CPU's, "the app was not in the foreground" in Details; back in the foreground, Incremental Sync scans on Metal |

The **fixture wallet** (`-UmbraUITestFixture`, Debug builds only) opens with the keys of the public BIP-39 test phrase
and shows made-up coins, chains and a made-up sync report; it sends no request. It exists because a token's rows and
the Send form need coins, and the test wallets' words may not be typed by a test. `-UmbraUITestReset` (Debug builds
only) deletes the Keychain entry, the configuration and the stored data at launch. `-UmbraMetalTest no-device` and
`-UmbraMetalTest check-fails` (Debug builds only) take the Metal device away or give the known scan other matches.
`-UmbraUITestDot <danger|busy|live|waiting|off>`, `-UmbraUITestBeat <opacity>` and `-UmbraUITestHeight <height>` (Debug
builds only) set the status's dot, hold its beat at one opacity and show another height, for screenshots of each. A
Release build has none of them.

`scripts/ui-test.sh tour` takes a screenshot of each screen of the fixture wallet (`ScreenTour.swift`), into
`OUT/shots/`, to look at what was built.

### Screens

The "iPhone 17" simulator, iOS 26.3, on 2026-12-01. 05 to 15 and 26 are the fixture wallet's (made-up coins, Debug
build), taken by `scripts/ui-test.sh tour` after Receive and Send moved into the tab bar (task 7.0.7 of the plan); 15
and 36 again after Config's buttons changed (task 7.0.10); 09 to 12, 37 and 38 again after Details' sections started
folded (task 7.0.11); 08 again, and 39 to 42 by the status's UI tests (39 and 40 the fixture wallet's, 41 and 42
the public test phrase's through the stand-in), after the status's popover became a list (task 7.0.12); 43 by a UI
test after the two sync reports were saved (task 7.0.13); 34
and 35 are the public test phrase's first sync through the stand-in server, held and failed by UI tests (task 7.0.8).
The others are by hand, Release build: wallet A of the plan's tests (its addresses, coins and balances are public chain
data) against the local Preprod server; the new wallet's words are those of a wallet made for the screenshot and thrown
away; the following (20 to 25) is wallet B's; 27 to 30 are wallet A's with the Metal scan (task 7.0.5), and 31 to 33
wallet A's from the public Preprod servers (task 7.0.6). Those taken by hand with a wallet open (04, 19 to 22, 24, 25, 27 to 33)
are from before task 7.0.7: Receive and Send show there as two buttons above the tab bar, where the tab bar now holds
them.

| | | |
|---|---|---|
| <img src="docs/app/01-first-screen.png" width="230" alt="The first screen: Create new wallet, Restore wallet, the server's line"> | <img src="docs/app/02-restore.png" width="230" alt="Restore: the field, OK, Back, Paste"> | <img src="docs/app/03-invalid-phrase.png" width="230" alt="A phrase whose checksum fails: refused, nothing derived"> |
| The first screen: Create new wallet, Restore wallet, the server's line | Restore: the field, OK, Back, Paste | A phrase whose checksum fails: refused, nothing derived |
| <img src="docs/app/04-new-words-thrown-away.png" width="230" alt="A new wallet's 24 words, shown once (a wallet made for this screenshot and thrown away)"> | <img src="docs/app/05-wallet.png" width="230" alt="The Wallet screen: the Dust total and one row a token; the tab bar with Receive and Send"> | <img src="docs/app/06-token-coins.png" width="230" alt="A token's coins, and a coin's position, path and commitment"> |
| A new wallet's 24 words, shown once (a wallet made for this screenshot and thrown away) | The Wallet screen: the Dust total and one row a token; the tab bar with Receive and Send | A token's coins, and a coin's position, path and commitment |
| <img src="docs/app/07-dust-chains.png" width="230" alt="The Dust chains"> | <img src="docs/app/08-status.png" width="230" alt="The status's popover: Last sync, KB up, KB down, WebSocket enabled, Files' last height; Incremental Sync, Full Sync, Details"> | <img src="docs/app/09-details.png" width="230" alt="Details at the start: every section folded, the last full and incremental syncs at the top"> |
| The Dust chains | The status's popover: five rows, then Incremental Sync, Full Sync and Details | Details at the start: every section folded, the last full sync and the last incremental one at the top |
| <img src="docs/app/10-details-total.png" width="230" alt="Details: the last full sync open, phase by phase, its total"> | <img src="docs/app/11-details-requests.png" width="230" alt="Details: the requests the server received"> | <img src="docs/app/12-details-scan-parameters.png" width="230" alt="Details: the scan measured, the ledger parameters"> |
| Details: the last full sync open, phase by phase, its total and its log | Details: the requests the server received, and what the server sees | Details: the scan measured, the ledger parameters |
| <img src="docs/app/13-config.png" width="230" alt="Config: the Preprod servers and the addresses"> | <img src="docs/app/14-config-sync.png" width="230" alt="Config: the network, the start date, the scan, the padding"> | <img src="docs/app/15-config-wallet.png" width="230" alt="Config: Save Changes and Sync, Restore Default Settings, this wallet, Logout"> |
| Config: the Preprod servers and the addresses | Config: the network, the start date, the scan, the padding | Config: Save Changes and Sync and Restore Default Settings on two rows; this wallet, Logout |
| <img src="docs/app/16-receive.png" width="230" alt="Receive: the addresses with Copy"> | <img src="docs/app/17-send-form.png" width="230" alt="Send: the form refusing more than can be sent"> | <img src="docs/app/18-send-review.png" width="230" alt="Send: the review, its coin and change, Send now disabled"> |
| Receive: the addresses with Copy | Send: the form refusing more than can be sent | Send: the review, its coin and change, Send now disabled |
| <img src="docs/app/19-second-launch.png" width="230" alt="The second launch's incremental sync in Details"> | <img src="docs/app/20-following-status.png" width="230" alt="Wallet B following: the status, a following sync"> | <img src="docs/app/21-websocket-card.png" width="230" alt="The WebSocket card: connected, a sync every 5 blocks"> |
| The second launch's incremental sync in Details | Wallet B following: the status, a following sync | The WebSocket card: connected, a sync every 5 blocks |
| <img src="docs/app/22-websocket-frames.png" width="230" alt="The card's last 4 frames, applied"> | <img src="docs/app/23-websocket-sheet.png" width="230" alt="The sheet of every frame"> | <img src="docs/app/24-websocket-stopped.png" width="230" alt="Stop WebSocket: stopped, Resync"> |
| The card's last 4 frames, applied | The sheet of every frame | Stop WebSocket: stopped, Resync |
| <img src="docs/app/25-syncs-after-return.png" width="230" alt="Back from the background: a sync, then the socket"> | <img src="docs/app/26-pending-banner-fixture.png" width="230" alt="The banner of a coin seen and not fetched, due in 3 blocks (the fixture wallet's made-up following)"> |  |
| Back from the background: a sync, then the socket | The banner of a coin seen and not fetched, due in 3 blocks (the fixture wallet's made-up following) |  |
| <img src="docs/app/27-details-first-sync-metal.png" width="230" alt="Details: a first sync scanned on Metal, 544 ms, the scan 71 ms"> | <img src="docs/app/28-details-scan-metal.png" width="230" alt="Details: the last scan on Metal, its kernels compiled at the first launch and checked"> | <img src="docs/app/29-details-scan-measured.png" width="230" alt="Details: the scan measured on Metal and on the CPU's threads, the same matches"> |
| Details: a first sync scanned on Metal, 544 ms, the scan 71 ms | Details: the last scan on Metal, its kernels compiled at the first launch and checked | Details: the scan measured on Metal and on the CPU's threads, the same matches |
| <img src="docs/app/30-config-scan.png" width="230" alt="Config: the scan of the commitments file, Metal or the CPU"> | <img src="docs/app/31-config-preprod-servers.png" width="230" alt="Config: the Preprod servers, Public chosen; the Tests of the public server and node pass"> | <img src="docs/app/32-details-first-sync-public.png" width="230" alt="Details: the first sync from the public server, 7.60 s, 24 requests"> |
| Config: the scan of the commitments file, Metal or the CPU | Config: the Preprod servers, Public chosen; the Tests of the public server and node pass | Details: the first sync from the public server, 7.60 s, 24 requests |
| <img src="docs/app/33-following-public-wss.png" width="230" alt="Details: a following sync from the public server, the WebSocket at wss://"> | <img src="docs/app/34-first-sync-progress.png" width="230" alt="A first sync held at the Dust files: Syncing, the bar at half, Reading the Dust files, step 10 of 18"> | <img src="docs/app/35-first-sync-failed.png" width="230" alt="A first sync whose Dust requests failed: its reason and Try again"> |
| Details: a following sync from the public server, the WebSocket at `wss://` | A first sync held at the Dust files: "Syncing", the bar at half, the phase under way, step 10 of 18 | A first sync whose Dust requests failed: its reason and Try again |
| <img src="docs/app/36-logout-confirmation.png" width="230" alt="Logout's confirmation: the key and what was synced are deleted; the words open the wallet again"> | <img src="docs/app/37-details-earlier-syncs.png" width="230" alt="Details: the last 4 earlier syncs and See all 5 syncs"> | <img src="docs/app/38-details-all-syncs.png" width="230" alt="The sheet of every earlier sync"> |
| Logout's confirmation: the key and what was synced are deleted; the words (or the Zswap seed) open the wallet again | Details: the last 4 earlier syncs, newest first, and "See all 5 syncs" | The sheet of every earlier sync |
| <img src="docs/app/39-status-largest-text.png" width="230" alt="The status's popover at the largest accessibility text size: each value under its name"> | <img src="docs/app/40-status-largest-text-end.png" width="230" alt="The same popover scrolled to its end: the three buttons"> | <img src="docs/app/41-status-during-a-sync.png" width="230" alt="The popover during a held sync: the step under way, both sync buttons disabled"> |
| The status's popover at the largest accessibility text size: each value under its name (the fixture's following) | The same, scrolled to its end: the three buttons a row wide | During a sync held by the stand-in: the step under way, both sync buttons disabled |
| <img src="docs/app/42-status-problem.png" width="230" alt="The popover after a sync failed: the problem's message"> | <img src="docs/app/43-details-after-relaunch.png" width="230" alt="Details at a launch, its own sync held: the last full and incremental syncs read from the saved reports"> |  |
| After a sync whose Dust requests were closed: the problem's message, on Config | Details at a launch while its own sync is held: the last full and incremental syncs from the saved reports, "Syncing…" under the second |  |

### What was measured

On 2026-12-01 (UTC), the "iPhone 17" simulator (iOS 26.3) on an Apple M4 Max, the Release build, against a local
Preprod server:

- **Wallet A's reading equals `umbra-sync`'s**: the app at height 3,653,577 and `umbra-sync` at 3,653,581 showed the same
  five tokens with the same balances and the same counts of coins and spent coins (27 coins, 18 spent), the same Dust
  total (50,000) and the same two chains (positions, fees paid, values), the same addresses, and the coin opened the same
  position and commitment.
- **First sync** in the app: 24 requests, 5 PIR calls, 2.49 MB up, 5.61 MB down, 1.76 s, of which the scan of 76,098
  entries 1.23 s on 8 threads (16.35 µs an entry measured in Details). `umbra-sync` at the near height: 24 requests,
  2.49 MB up, 5.61 MB down.
- **Second launch**: the wallet opened from the Keychain with no words typed; its sync, 30 heights later, 17 requests,
  341.7 kB up, 145.3 kB down (2.6 % of the first), 222 ms.
- **Remove key**: the app's row in the simulator's Keychain database (protection class `aku`, this device only, not
  synchronized, written at the open) went from 1 to 0; a launch after it showed the first screen and opened nothing;
  the synced data stayed until Forget synced data.
- **Logout** (task 7.0.10, by UI test through the stand-in, Debug build): the public test phrase synced from two servers
  (the stand-in, and the same as `localhost`) held 32 files in two stores of the wallet; after Logout, 0 files of it
  in the app's folder, and a launch after it showed the first screen and opened nothing; the same words opened the
  wallet with a first sync. (Remove key and Forget synced data, above, were the two buttons Logout replaced.)
- **Following new heights**, wallet B, 05:03 to 05:11 UTC: with a sync at every height, 20 heights in two minutes, 0
  gaps, one sync a frame (151 to 315 ms, 5 PIR calls, 251.3 kB up, 50 to 98 kB down; the files come by the socket,
  so a following sync reads none); most frames find their height already held, because each sync reads a manifest
  that already holds the next height. With a sync every 5 heights, 16 heights, 0 gaps, 27 of 32 messages applied,
  4 syncs where every height took 17. Stop WebSocket left no connection to the server; Resync synced and connected
  again; leaving the foreground closed the socket, and the return synced (209 ms, 98.3 kB down) and connected again.
- **The UI tests**: 18 of 18 passed (`scripts/ui-test.sh tests`), and the fixture wallet's screen tour.
- **The app's size**, Release, arm64, with the Rust library linked: 5.59 MB for a device (3.08 MB with its symbols
  stripped), 5.60 MB for the simulator (3.09 MB stripped).
- **No secret outside the Keychain**: after the syncs, neither test wallet's words (a whole mnemonic, or three of its
  words in a row) nor its key bytes (the BIP-39 seed, the BIP-32 keys of its three roles, the coin secret key, the
  bytes the encryption and Dust secret keys are made from) were found in the app's container, the simulator's data,
  the device log or the UI tests' result bundles.

**Before the phone** (the plan's task 7.0, 2026-12-01, the same simulator and Mac; these figures are the simulator's,
a process of the Mac, not a phone's):

- **Memory, wallet A, Release build** (`footprint` on the app's process every 0.45 s): 57.5 MB on the Restore screen;
  the process's peak 84.1 MB during the first sync, 76 MB after it; then five minutes of following at every height with
  the Wallet screen in view: 63.9 to 77.6 MB, 64.7 MB the median, no growth over the five minutes (the peak, 97.1 MB, was
  reached in the first seconds of following and not passed). Drawing Details with its 60 syncs and scrolling it raised
  the footprint to 90 MB, and a second first sync after Forget synced data peaked at 117.9 MB: the screens' own memory
  is in these figures and was not measured apart.
- **Wallet A's first sync by phase** (1.73 s, 24 requests, 5 PIR calls, 2.49 MB up, 5.63 MB down): the scan of 76,098
  entries 1.24 s on 8 threads, the Dust chains' check 179 ms, reading the coins 94 ms, the paths 81 ms, the files 18 ms
  (3.17 MB) and 24 ms (1.96 MB), every other phase 20 ms or less. The scan measured in Details: 16.50 µs an entry. A
  following sync: 124 to 201 ms, 5 PIR calls, 341.7 kB up, 61.5 to 115.3 kB down.
- **Each padding policy chosen in Config** (the public test phrase, keeping synced data off, Save and sync with the wallet
  open): the app's requests equal `umbra-sync --padding`'s for all five, every PIR call the same padded count and bytes
  (`full` 8.04 MB up, `pad8` 2.01 MB, `pad4` 1.01 MB, `pow2` 251.3 kB, `none` 40.2 kB in one call).
- **By UI test** (above): the start date, Defaults, keeping synced data off, each Copy, Read where coins were spent, a
  wallet from a Zswap seed (found then: the Wallet screen said nothing of its Dust; it now says it has no Dust key), the
  sync on return after a minute, the background entered while a sync waits for an answer, and a sync that fails while
  following (the wallet keeps what it showed and keeps following; the next sync reads what was missed).
- **By hand**: the app switcher showed the privacy cover in the app's card, not the balances; a new wallet's words left
  the pasteboard between 100 and 130 seconds after Copy; nothing of either test wallet's words or key bytes was found in
  the app's container, the simulator's data or the app's log lines after the runs.
- **Seen on the simulator, not built for**: the simulator did not suspend the app within 25 s in the background, so a
  held sync finished there; a phone suspends an app, which is for the phone's run. An app's Keychain entry outlives the
  app: installed again, the app opened the last wallet with no words (the plan's question Q8).

**The public Preprod servers** (the plan's task 7.0.6, 2026-12-01, the same simulator and Mac, the Release build;
**the simulator's figures over this Mac's connection**, not a phone's or a phone network's):

- With no address typed, Config's Tests passed against the public addresses: the UmbraDB server in 1.33 s (genesis as
  expected, both modules, the topics' WebSocket subscribes), the node in 792 ms ("Midnight Preprod", genesis as
  expected, its finalized height).
- Wallet A restored with the defaults synced from `https://preprod-umbradb.zkdojo.com`, and `umbra-sync` from the local
  server right after read the same at the same height: the 28 coins stored equal field by field, and the Wallet
  screen's balances and counts equal token by token. The same after one tap on This Mac and Save and sync: a first sync
  from the local server, its 28 coins equal to `umbra-sync`'s and to the public server's.

| | First sync | A following sync (a sync at every height) |
|---|---|---|
| Public server | 7.60 s, 24 requests, 5 PIR calls, 2.49 MB up, 5.65 MB down | 1.62 to 2.21 s, 5 PIR calls, 341.7 kB up, 61.5 to 98.3 kB down |
| Local server | 820 ms, 24 requests, 5 PIR calls, 2.49 MB up, 5.65 MB down | 156 to 266 ms, 5 PIR calls, 341.7 kB up, 61.5 to 76.4 kB down |

The bytes are the same; the time is the round trips, 150 to 400 ms each to the public server from here (its first sync:
the files 1.02 and 1.25 s, the Dust chains' check 1.79 s, the scan 106 ms on Metal).

- Following the public server for 5 minutes 41 seconds over `wss://preprod-umbradb.zkdojo.com`: 56 heights, 22.2 kB, 0
  gaps, a sync at every height. One frame was applied; the others found their height already held, because each sync
  (about 2 s against this server) had read the height before its frame came. Against the local server, whose syncs take
  about 200 ms, about half the frames were applied.
- Not measured: the public servers from a phone or over a phone network; a sync interval other than every height
  against them; how long the public server keeps a socket open (the longest here was the 5 minutes 41 seconds above).

Not measured: a phone (the plan's phase 7, tasks 7.1 to 7.5) and sending (phase 8); a coin arriving while the app
follows (a coin sent to a test wallet from the web wallet, which shows in the app within two heights, is left to whoever
runs it: nothing is sent by these tests); an app suspended by iOS in the middle of a request.

### On a phone

A phone reaches the public Preprod servers over TLS, so it needs no relay and nothing listens on the Mac's local
address: the app starts from them. `scripts/run-device.sh` builds the Release app for a phone, signed automatically with
the team (which registers the app's identifier, `local.umbradb.pir-wallet`, with that team), installs it with `xcrun
devicectl` and launches it:

```sh
DEVELOPMENT_TEAM=<team identifier> scripts/run-device.sh
```

It passes nothing secret: a wallet's words are pasted or typed on the phone. `SERVER` and `NODE` set the addresses
Config starts from (the public ones by default), `PROVER` the proof server (none by default). `scripts/run-device.sh
build-unsigned` builds for a phone with no signing, which shows the project builds for one (that build cannot be
installed). Config's This Mac (`127.0.0.1`) is the simulator's: a phone cannot reach it.

`scripts/lan-relay.mjs` stays for a phone that should sync from a server on the Mac instead: it forwards every HTTP
request and every WebSocket upgrade (the topics' socket of the following) to one target, the server's API, bodies
unchanged; the admin port (10541) is refused as a target. It listens on the address and port it is given, `127.0.0.1`
by default; on the Mac's local address the server's routes (public chain data) are readable from the local network
until it is stopped, and the server's address is then typed in Config on the phone. It is not used with the public
servers. The first time the app reaches the local network iOS asks for it, with the text of
`NSLocalNetworkUsageDescription`.

Checked on 2026-12-01, with nothing listening on any address but `127.0.0.1` and nothing signed: the relay on
`127.0.0.1` refused the admin port as a target, and carried the app on the simulator (wallet A, Release build): a first
sync whose 24 requests equal `umbra-sync`'s straight to the server to the byte (2,492,392 bytes up, 5,630,292 down,
the same five PIR calls; `scripts/compare-app-requests.mjs --first-sync` over the relay's `--log`), then two minutes of
following through it (the topics' WebSocket at `ws://127.0.0.1:<port>`, a sync a height, each 341,720 bytes up as the
app's Details showed). `scripts/run-device.sh build-unsigned` built the Release app for a phone (arm64, iOS 16.0, not
signed, `NSLocalNetworkUsageDescription` in its Info.plist), and `SERVER` set its default server. The public servers
from the app on the simulator are under "What was measured". **Not done yet:** a signed build, an install and a run on
a phone (the plan's tasks 7.1 to 7.5).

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
