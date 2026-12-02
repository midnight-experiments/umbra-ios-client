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
| `Sources/UmbraWallet/Send/` | a transfer, ported from the web wallet's `src/send/` and `src/wallet.ts`: the coins and their paths, the Dust coin that pays and its paths, the Rust library's `draftTransfer` (see "Sending" below); the node's client; the root against the node, the node's verdict and the submission, with a time for a node that does not answer (`Sending.swift`); the transfers sent, their marks on the coins and their settling after a sync (`SentTransfer.swift`); the Send form's fixed address book and the entries a wallet is offered (`AddressBook.swift`) |
| `scripts/transfer-web-wallet.mts`, `compare-transfer.*`, `draft-web-wallet.mts`, `prove-transfer.mts` | the web wallet's answers for a synthetic chain of made-up keys (`TransferTests`' fixture); a wallet's transfers drafted by `umbra-sync --draft` and by the web wallet's own code, compared; the made-up wallet's transfers proved by a local proof server and judged by a native ledger verifier |
| `scripts/stand-in-node.mjs`, `node-web-wallet.mts`, `compare-node.sh` | a stand-in Midnight node on `127.0.0.1` (JSON-RPC over a WebSocket; it takes nothing further; a made-up chain's root, the transactions it is sent kept for a verifier, and ways to refuse, expire a root or not answer, for the Send sheet's UI tests); the web wallet's node client on a recorded metadata (`NodeTests`' fixture) and against the stand-in; the two clients compared over real sockets |
| `App/project.yml` | the iOS app "UmbraDB PIR Wallet" and its UI tests, generated with XcodeGen into `App/UmbraWalletApp.xcodeproj` (not committed) |
| `App/UmbraWalletApp/` | the app: its model (an actor that owns the wallet), the Keychain store, the configuration, and the web wallet's screens in SwiftUI |
| `App/UmbraWalletAppUITests/` | the UI tests (against a stand-in server, and with a fixture wallet), and a screenshot tour of the fixture wallet |
| `App/icon/make-icon.swift` | draws the app's icon |
| `scripts/app.sh`, `scripts/ui-test.sh` | build, install and launch the app on a simulator; run its UI tests |
| `scripts/compare-app-requests.mjs` | the app's requests, as the stand-in or the relay recorded them, against an `umbra-sync` reading: the same routes, and each PIR call's padded count and bytes |
| `scripts/run-device.sh`, `scripts/lan-relay.mjs` | build, install and launch the app on an iPhone (it reaches the public Preprod servers); a relay to a server on the Mac for a phone on the local network (HTTP and the topics' WebSocket, the API port only), not needed with the public servers and not used |
| `docs/app/` | a screenshot of each of the app's screens |
| `Sources/UmbraWallet/Prover/` | the prover in the app (see "The prover" below): the proving material's store (`MaterialStore`), the requests to the Rust library's prover (`Prover`), and the two synthetic test transactions it can prove (`TestTransactions/`, made-up keys) |
| `scripts/build-library.sh` | builds the Rust library with the feature `prover` and copies `Frameworks/` and `Sources/PsClient/ps_client.swift` in (`scripts/test.sh` calls it) |
| `scripts/stand-in-material.mjs`, `test-material.sh`, `app-proofs.sh` | a stand-in source of the proving material on `127.0.0.1` (a file missing, cut short, shorter, with another hash); the store's and the prover's tests against it on the Mac; the test transactions the app proved on a simulator, read out for a verifier |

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

A sync or an update whose task is cancelled (the app's Logout) stops at its next request (URLSession ends a request
under way when its task is cancelled, and it is not sent again), at its next wait (before a read refused `409
height-ahead` is asked again, or a server not ready, or a request sent again after a closed connection), or at the end
of the CPU scan's piece under way (8,192 entries a thread; a Metal pass under way ends, and is not run again on the
CPU). Each half it interrupted goes back to what it held before that pass, as for a failure, and no report is kept or
saved; `Wallet.sync` then throws `CancellationError` (a failure stays in its report, never thrown). What is not
stopped: a call into the Rust library under way (a piece of the scan, a PIR answer's decoding) ends first.
`ClosableStorage` is a store a caller closes for good: from then on every call is refused, and the close waits only
for a write already under way; the app's Logout closes the wallet's before it deletes the wallet's files.
`CancelTests` (no server): a sync cancelled while a file's read is held throws `CancellationError` within a second, the
store byte for byte as before and no report kept, and the next update reads from there; an update cancelled keeps no
report; a sync cancelled in a 30-second wait after a `409` ends at once; the CPU scan stops after the pieces under way;
a closed store refuses every call after the write under way lands.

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

### Sending: a transfer up to the unproved transaction

`Sources/UmbraWallet/Send/` is the first step of the web wallet's `draftTransfer` (`src/send/transfer.ts`): Swift
gathers what a shielded transfer takes from the wallet's last sync, and the Rust library's `draftTransfer` builds the
unproved transaction with the ledger crate (`midnight-ledger-v9` 1.0.2, the prover's release), as the web wallet builds
it with the ledger's package. Nothing is proved, signed or sent here: the Send sheet calls it as its Build step (see
"Sending from the app").

- **`transferInputs(_:now:)`** (`Wallet`), all of it public: the coins of the token that can be spent now (`spendable`),
  the ones that pay the amount (`chooseCoins`: the smallest that holds it, or the largest first), each one's commitment
  checked and its path to the last sync's root (`coinPath`, from the manifest, the full groups' roots and the coin's
  group record, with no request); the most valuable Dust chain that can pay now (`feeChains`), its coin, Night record,
  both paths and the roots they lead to (`dustFee`), its declared time with at least a minute left of the grace period;
  the ledger parameters the last sync read; the time. A refusal is in the web wallet's words.
- **`draft(_:now:)`** (`Wallet`) or `draftTransfer(keys:inputs:)`: the Rust library's `draftTransfer`, then each
  spend's nullifier checked against the coin's. It gives a `DraftedTransfer`: the review (the coins spent, the payment's
  and the change's commitments, the root, the fee and its rounds, the chain that pays, the end of the grace period, the
  intent's end) and the unproved transaction.
- **The unproved transaction is a secret**: the inputs of its proofs hold the coin secret key and the Dust secret key,
  which the prover needs. `DraftedTransfer` hands its bytes out only inside `withTransaction { … }`, never writes them,
  and zeroes them at `clear()` or when it is released; the copies the bindings make on the way are freed without being
  zeroed. The secret keys stay in the Rust library's `WalletKeys`.
- **The fee depends a little on the randomness**: the ledger draws new nonces and commitments' randomness for every
  build, a value whose encoding comes out a byte shorter shifts the transaction's size, and the fee follows it. Two
  builds of the same transfer (the app's and the web wallet's, or the app's twice) can differ in the fee by a few
  thousandths of a percent, and in the fee's rounds.
- The Send sheet shows the coins of `chooseCoins`, the choice the transfer makes.

```sh
swift test --filter TransferTests      # the web wallet's answers for a synthetic chain of made-up keys
cd <web wallet clone> && node --import tsx <this repository>/scripts/transfer-web-wallet.mts <web wallet clone> \
  <this repository>/Tests/UmbraWalletTests/Fixtures          # writes the fixture again from the web wallet's code
NAME=PSS_MNEMONIC_A TO=<a shielded address> OUT=<folder> PORT=<free port above 10000> WEB_WALLET=<web wallet clone> \
  scripts/compare-transfer.sh                               # the mnemonic in NAME's variable, set by the caller
UMBRA_TRANSFER_RUNS=<folder> swift test --filter TransferTests/testTransferInputsAndReviewEqualTheWebWallets
node --import <web wallet>/node_modules/tsx/dist/esm/index.mjs scripts/prove-transfer.mts --web-wallet <clone> \
  --ledger <@midnightntwrk/ledger-v9 1.0.2 package folder> --runs <folder> \
  --state Tests/UmbraWalletTests/Fixtures/transfer-state.bin --prove http://127.0.0.1:<proof server port> \
  --verifier <a native ledger verifier>
```

- `TransferTests` replays `Fixtures/transfer-web-wallet.json`, written by `scripts/transfer-web-wallet.mts` with the web
  wallet's own functions: a synthetic chain built with the web wallet's ledger package from made-up keys (the Rust
  library's own reference chain, the same labels and seeds; its ledger state is `Fixtures/transfer-state.bin`), what the
  wallet's last sync would hold of it, 20 coin choices (the web wallet's own test cases among them), 3 fee-coin choices
  (chains more and less valuable than the wallet's, of equal value, waiting, paying a transfer sent, paths of another
  height or missing, a coin made after the block) and 9 transfers, each with what it took and its review (the ledger's
  randomness a fixed stream there) or its refusal.
- `scripts/compare-transfer.sh` drafts one wallet's transfers with `umbra-sync --draft auto` (cases picked from its
  coins: one coin with and without change, two coins or more, every coin, one more than they hold) and with the web
  wallet's own code (`scripts/draft-web-wallet.mts`), both through `stand-in-server.mjs --pin`, so both read one
  height and the same parameters, at the same time; `compare-transfer.mjs` compares what each took field by field and
  the reviews. Nothing is proved or sent, and of each unproved transaction only its length is written.
- `scripts/prove-transfer.mts` takes the made-up wallet's transactions that `TransferTests` wrote, reads them with the
  prover's ledger package, has a proof server prove them through the web wallet's own `proofServer`, and has a native
  ledger verifier (the ledger crate with `proof-verifying`) judge each proved transaction and copies with one byte
  changed. A test wallet's transaction is never given to it.

Measured on 2026-12-01 (UTC), an Apple M4 Max:

- **The synthetic chain**: `TransferTests` passed, 5 tests. Every coin choice and fee-coin choice equal to the web
  wallet's; for the 6 transfers drafted, what Swift took equal to what the web wallet took, field by field, and the
  review equal in every figure but the two new commitments, the fee within 0.0032 % (5 of 6 equal to the speck); the 3
  refusals in the same words.
- **Wallets A and B**, against the local Preprod server at heights 3,660,514 and 3,660,517, each sending to the other:
  wallet A 10 cases (8 drafted, 2 refused alike), 1,506 values and checks equal, the fee within 0.0019 %; wallet B 8
  cases (6 drafted, 2 refused alike), 1,132 values and checks equal, every fee equal to the speck. Up to 4 coins in a
  transfer, values past 2^64.
- **Proved and verified**: the 6 transactions Swift assembled for the made-up wallet were read by
  `@midnightntwrk/ledger-v9` 1.0.2 (the same bytes written back, well formed against the synthetic state with balancing
  enforced), proved by a local proof server 9.0.0 in 1.7 to 3.9 s (3 to 5 proofs), and accepted and applied by a native
  ledger verifier; the 48 copies with one byte changed were all refused.
- **Not measured here**: a transfer proved in the app (see "Sending from the app") or on a phone; a test wallet's
  transfer proved anywhere (its unproved transaction is never given to a server).
- **The app's size**, Release, arm64, with the library that builds the transaction linked (each static library 18.5
  MB, was 11.4): 12.53 MB for a phone (8.08 MB with its symbols stripped), 12.43 MB for the simulator (7.99 MB
  stripped), against 5.59 MB (3.08 MB) before.

### The node's client

`Sources/UmbraWallet/Send/Node.swift` ports the web wallet's `src/send/node.ts`, function for function, for the
transfer's checks and its submission: JSON-RPC over one WebSocket (`NodeConnection`, over the follower's socket), the
chain's genesis, the node's Zswap root after a block (`zswapRootAt`, a second reading of the root a spend states), the
unsigned extrinsic `Midnight.send_mn_transaction(bytes)` of version 4 with its indexes read from the node's metadata
(`extrinsicFor`; `Metadata.swift` reads metadata of versions 14 and 15 as far as that needs, as the web wallet's
`@polkadot-api/substrate-bindings` reads it), the node's verdict before submission (`nodeVerdict`:
`TaggedTransactionQueue_validate_transaction`, which takes nothing), and the submission followed into a block and to
finality (`submitTransaction`). The refusals are in the web wallet's words. Nothing in the app calls it yet, and nothing
here has submitted anything to a real node.

```sh
swift test --filter NodeTests     # the recorded Preprod metadata and the web wallet's answers on it; a socket stood in for
OUT=<folder> PORT=<free port> UNREACHABLE=<another free port> WEB_WALLET=<web wallet clone> \
  [PREPROD=wss://preprod-rpc.zkdojo.com SERVER=http://127.0.0.1:10540] scripts/compare-node.sh
cd <web wallet clone> && node --import tsx <this repository>/scripts/node-web-wallet.mts <web wallet clone> fixture \
  --metadata Tests/UmbraWalletTests/Fixtures/preprod-metadata.bin --transaction Tests/UmbraWalletTests/Fixtures/transfer-proved.bin \
  --out Tests/UmbraWalletTests/Fixtures/node-web-wallet.json     # writes the fixture again (paths from this repository)
```

- `NodeTests` reads `Fixtures/preprod-metadata.bin` (`state_getMetadata` of the public Preprod node, recorded on
  2026-12-01: version 14, spec version 2001100) and compares with the web wallet's answers on it
  (`Fixtures/node-web-wallet.json`): the Midnight pallet (5) and its `send_mn_transaction` call (0), the extrinsic of a
  made-up wallet's proved transaction (`Fixtures/transfer-proved.bin`, public) byte for byte, the verdicts, SCALE
  compact integers and refusals in its words. Over a socket stood in for, it checks the connection (answers out of
  order, a refusal, a socket that closes, one that never opens) and a submission through each ending.
- `scripts/compare-node.sh` starts `scripts/stand-in-node.mjs` on `127.0.0.1` (the recorded metadata, made-up blocks
  and roots; the path of the address chooses how it answers a validation and a submission: accepted, refused at once,
  invalid, dropped, usurped, retracted then finalized, no finality, notifications before the answer, a closed socket),
  runs the web wallet's client against it, then `NodeLiveTests`, which makes the same calls over the system's WebSocket
  and compares every result. With `PREPROD` and `SERVER`, both also read the public node: its genesis, its Zswap root at
  the server's latest height against the server's manifest, and the extrinsic from its live metadata. Nothing is
  validated or submitted on the public node.

Measured on 2026-12-01 (UTC): `NodeTests` passed, 8 tests. `scripts/compare-node.sh` passed: in each of the stand-in's
8 ways of answering, Swift's results equal the web wallet's, a closed connection and a port where nothing listens give
the same words, and the stand-in received the same 89 requests from each client, whose 16 extrinsics were one. The
public Preprod node's genesis is Preprod's, its Zswap root at the local server's latest height (3,660,620) is that
manifest's root, and the extrinsic built from its metadata equals the web wallet's. The app's Send sheet uses this client
(see "Sending from the app"). **Not done**: a submission to a real node (each one on Preprod needs an explicit yes); a
node's verdict on a real transaction.

### The prover

`Sources/UmbraWallet/Prover/` proves a transfer on the device with the ledger's own prover, the code a proof server
runs (`midnight-ledger` tag `ledger-9.1.0.2`), compiled natively in the Rust library (`prove(unproven:material:threads:)`,
the library's feature `prover`, which `scripts/build-library.sh` builds). It stands where the web wallet posts the
unproved transaction to a proof server (`src/send/prove.ts`); nothing leaves the device. It proves the Send sheet's
transfers and the test transactions of Details' Prover section, one request at a time.

- **The proving material** (`MaterialStore`): the 12 public files a shielded transfer with its Dust fee needs (the
  Zswap spend and output circuits, the Dust spend circuit, the parameters for 2^13 to 2^15 rows; 29.95 MB), as the Rust
  library lists them with the SHA-256 the ledger expects (`provingMaterialFiles`). They are downloaded once from Config's
  source, Midnight's data provider `https://srs.midnight.network/` by default, each written under a temporary name,
  checked (status, size, SHA-256) and only then moved into place, with where it came from recorded (`origins.json`).
  They stay in Application Support (`ProvingMaterial/`), excluded from backups, so a later launch downloads nothing.
  Before use every file is read and checked again (and once more by the library); a file missing, cut short, of another
  size or with another hash is named, and one whose hash fails is deleted so the next download fetches it again.
- **A request** (`Prover`): an identifier and a state (waiting, proving, done, failed, cancelled); it takes a
  transfer's `DraftedTransfer` (or a test transaction) and gives the proved, bound transaction and its hash
  (`transactionHash`, the ledger package's `transactionHash()`, which the web wallet marks a transfer's spent coins
  with), or an error that carries only the library's fixed reasons, never the prover's own text. It records the
  proofs' time, the threads, the process's peak memory during them and the room iOS reported for the app.
- **One request at a time**, off the main thread, in the order made: the prover's thread pools are one for the process.
  The thread count is a setting (Details), by default the processor count, at most 8.
- **Cancelling**: a waiting request ends at once; a proof under way cannot be stopped (the native prover has no way
  to), so its result is discarded when it ends and the next request proves as usual.
- **The background**: each proof asks iOS for time to end (`beginBackgroundTask`), so leaving the app does not suspend
  it at once.
- **Memory**: a failed allocation ends the whole app, so before a proof the room iOS reports for the app
  (`os_proc_available_memory`) is read and the request refused, with the reason, below 570 MiB (the process's peak on
  an iPhone 13). A simulator reports 0, read as "not reported", and is not refused.
- **The unproved transaction is a secret** (its proofs' inputs hold the coin and Dust secret keys). The prover reaches it
  only inside `withTransaction`, keeps no copy, and clears the holder (zeroing it) when the request ends, whatever the
  outcome. The Rust library zeroes the buffer it is handed and its own copy once the ledger has read the transaction.
  What is not zeroed: the copy the generated Swift bindings write before the call, and the ledger's own structures,
  freed when the proof ends.
- The two test transactions are phase 1's synthetic Zswap transfer (3 proofs) and Dust spend (1 proof) of project
  00068 (made-up keys, public). Since they are public, the app writes each proved result to its Documents folder
  (`prover-tests/`, with a line of figures in `proofs.jsonl`) for a verifier outside the app; a transfer's transaction
  is never written anywhere.

```sh
swift test --filter ProverTests                       # the requests, with a stand-in proving function
MATERIAL=<folder of the 12 files> OUT=<folder> scripts/test-material.sh   # the store and the real prover, on the Mac
SIMULATOR=<UDID> OUT=<folder> scripts/app-proofs.sh fetch                 # what the app proved, for a verifier
```

Measured on 2026-12-01 (UTC), an Apple M4 Max shared with other runs, the "iPhone Air" simulator (iOS 26.3.1):

- `ProverTests` 10 of 10, `MaterialStoreTests` 2 of 2; `scripts/test-material.sh`: `MaterialStoreLiveTests` 6 of 6 (a
  full download and a second launch that asks nothing; a file missing, cut short, shorter, with another hash, changed
  on the device: each named and none of it kept) and `ProverLiveTests` (the Zswap transfer in 3.90 s and the Dust spend
  in 0.36 s on the Mac with 4 threads).
- In the app on the simulator: the material from a stand-in on `127.0.0.1` in 0.1 to 0.3 s, and once from the data
  provider in 10.4 s; the Zswap transfer in 2.9 s and the Dust spend in 0.26 s with 8 threads, 12.5 s and 1.13 s with
  1; the app's peak 472 to 719 MiB (the material and the earlier proof's memory included). With one thread and Home
  pressed as the proofs started, both ended in the background, at the foreground's speed.
- Every proved transaction read out (2 from the Mac, 14 from the app) was accepted and applied by a native ledger verifier
  outside the app (`midnight-ledger-v9` 1.0.2 with `proof-verifying`), and each copy with one byte changed in a proof,
  or at 64 places spread over the transaction, refused; each hash the app showed equals `@midnightntwrk/ledger-v9`
  1.0.2's `transactionHash()` on the same bytes.
- **The app's size**, Release, arm64, with the prover linked: 21.67 MB for a phone (14.68 MB with its symbols
  stripped), 21.55 MB for the simulator (14.56 MB stripped), against 12.53 MB (8.08 MB) before it.
- **Not measured here**: a phone (the room iOS reports, and the times, are a phone's to give); a proof refused for
  too little room outside the tests; the app suspended without the background time asked for.

### Sending from the app

The Send sheet sends a shielded token: after the review, **Send now** runs the web wallet's steps in its order
(`reviewSend`, the draft's `finish`, `submitSend`), each shown with its state, its time and what it found
(`App/UmbraWalletApp/Model/TransferModel.swift`):

1. **Sync**, only when the wallet's last sync is more than 3 minutes old or read no ledger parameters (the web wallet's
   `SYNC_FRESH_MS`). Opening Send starts a sync already (specification 00072, FR-013: the sheet says so while it runs,
   and a failure with its reason), and Review waits for it; this step runs when that sync failed, or the sheet stayed
   open over 3 minutes. The parameters are not stored between launches: the fee is priced and the Dust spend dated from
   a sync this recent.
2. **Build**: the coins and their paths, the payment and the change, the fee in Dust (`Wallet.draft`, in the wallet
   model's line of requests): the unproved transaction, held only by its `DraftedTransfer`.
3. **Root against the node**: the node's genesis is the wallet's, and its Zswap root after the last sync's block is the
   root the coins' paths lead to.
4. **Prove**, on this device, by the app's one prover: one proof a coin spent, one a new coin (the payment, the change),
   one for the Dust spend. A proof cannot be stopped: Cancel says it is still ending, and its result is discarded.
5. **Node's verdict**, asked without submitting (`TaggedTransactionQueue_validate_transaction`).
6. **Submit**: the coins and the Dust chain it spends are marked as sent as soon as the node takes it (its first status),
   and it is followed into a block and to finality.

The web wallet's "Check" step between the proofs and the verdict (the ledger package's `wellFormed` against a blank
state) is not ported: the Rust library has no binding for it, and the node's verdict checks the same and more. Two
additions for a phone: a node that gives no answer within 20 s fails its step with that reason (for a submission, until
its first status: the node may still take it, and the record says so); and **a root that expired** (the node's verdict
naming, by the ledger's codes, an unknown Zswap root, a Dust spend out of its window or an intent past its time to live
(`Custom 241`, `171`, `242`, `228`), or the Dust spend's time passed before the submission) is said, and the transfer is
synced, built and proved again, twice at most.

The review says what sending takes on this device: the number of proofs and a time for them from the last proof made
here (kept over launches), or "not measured on this device yet"; when the proving material is missing it says so and
downloads it from Config's source; Send now needs the material and a node. While a transfer runs the sheet cannot be
closed, so a second one cannot start.

**The amount** (`Sources/UmbraWallet/Send/Amount.swift`): a phone's decimal pad shows the region's decimal separator, a
comma in many regions and no dot. A comma typed or pasted is written as a dot in the field (`amountTyped`), and an
amount is read with one dot or one comma as its decimal separator (`amountUnits`). No separator of thousands is read:
"1,5" is one and a half, and text with more than one separator is refused.

**The address book** (`Sources/UmbraWallet/Send/AddressBook.swift`): beside the field "To (a shielded address)" a button
opens a fixed list of named addresses that comes with the app (Wallet Alice, Wallet Bob and Wallet Charlie, Preprod;
each address one constant of `AddressBook`); a choice puts the
whole address in the field. A wallet is offered the entries of its own network whose address is not its own
(`addressBookEntries`); with none left the button is not shown. Nothing is added, changed or removed in the app.
Tested on 2026-12-02: `AddressBookTests` 6 of 6 on the Mac; `testAddressBook` on "iPhone Air" at the default and at a
large accessibility text size (the fixture wallet on Preprod offered the three entries; the transfer fixture, of
network `local-test`, no button).

**After a transfer** (`Sources/UmbraWallet/Send/SentTransfer.swift`, the web wallet's `SentTransfer` and
`#settleSent`): the record (recipient, token, amount, fee, the transaction's hash, the node's verdict, the blocks that took
it, the coins spent and the change, the reason of a failure) is kept with the wallet's data (`transfers.json` under its
prefix: Logout deletes it with the rest) and listed in Details, "Transfers sent". The coins it spends show "sent, not
seen yet" until a sync, or an update that reads privately, sees them spent (the transfers sent are settled after each
run that passed with its private read, as the web wallet's `#run` does); the change is a coin of the wallet's that sync finds. A transfer the node refused
or dropped takes its marks off at once; one that never reaches a block frees its coins once the chain can no longer take
its Dust spend (`goodUntil`), and its record says so.

**Tested with a transfer fixture and a stand-in node.** In Debug builds `-UmbraUITestTransferFixture` opens a live
wallet holding the last sync of a made-up chain (`Tests/UmbraWalletTests/Fixtures/transfer-web-wallet.json`, the
web wallet's own synthetic chain of `TransferTests`, network `local-test`, bundled in Debug builds only), dated at that
chain's time; its sync reads no server and makes the height that holds each transfer arrive (its coins spent, its change
a new coin). `scripts/ui-test.sh` with `SEND=1` starts `scripts/stand-in-node.mjs` for it on 127.0.0.1 (that chain's
genesis and root; it keeps what it is sent, and sends nothing anywhere). A real node is not reached by any test.

```sh
swift test --filter SentTransferTests      # the records, the marks, settling, Full Sync's drop, the expired verdicts
swift test --filter AddressBookTests       # the address book: its entries, the own address and other networks left out
SIMULATOR=<UDID> MATERIAL=<folder of the 12 files> SEND=1 OUT=<folder> scripts/ui-test.sh tests
```

Measured on 2026-12-01 (UTC), the "iPhone Air" simulator (iOS 26.3.1) on an Apple M4 Max shared with other runs:

- `SentTransferTests` 8 of 8 on the Mac; the seven sending UI tests pass (their rows in "UI tests" below), and five of
  them again at a large accessibility text size (`TEXT_SIZE=UICTContentSizeCategoryAccessibilityL`: accepted, refused,
  the node not answering, the material missing, a cancel during the proofs), their screens read.
- A transfer of 2 coins with change, 5 proofs: Build 54 ms, the root against the node 18 ms, Prove 4.00 s with 8 threads
  (17 s with 1), the node's verdict 46 ms, Submit 197 ms to "finalized in block 1,001" (the stand-in's answers).
- **Verified outside the app**: every transaction the stand-in received in these tests (for a verdict or a submission)
  was accepted and applied by a native ledger verifier (`midnight-ledger-v9` 1.0.2 with `proof-verifying`) against the
  made-up chain's state, and each of 64 copies with one byte changed refused; the hash the app showed equals
  `@midnightntwrk/ledger-v9` 1.0.2's `transactionHash()` on the bytes the stand-in received.

Measured again on 2026-12-02 (UTC), the same simulator, after the change that reads every file at one height (the
servers' new file `ETag`, syncs on request only) was merged under sending:

- The seven sending UI tests pass again, and the sync opening Send starts makes the transfer's own Sync step
  unnecessary (it ran only after an expired root). A transfer of 2 coins with change: Build 47 ms, the root 40 ms,
  Prove 3.98 s with 8 threads, the verdict 32 ms, Submit 200 ms. The 12 transactions the stand-in received were
  accepted and applied by the native verifier, 64 of 64 corrupted copies of each refused, every submitted hash equal
  to the app's.
- `testOpeningSendSyncs`: the sync opening Send starts is a sync at one height (17 requests: the height, the 8 files and
  both manifests as of it, 5 calls, the parameters), with no latest manifest; a failed one is said on the sheet.
- `scripts/compare-transfer.sh`, test wallet A against the web wallet that reads by height (`umbra-web-client`
  `24d3685`), both at the stand-in's pinned height 3,670,483: 10 cases, 8 drafted and 2 refused alike, 1,506 values
  and checks equal, the fee within 0.0019 %.
- The whole UI suite once (`SEND=1`, the material's stand-in; 6,304 s): 45 tests, 43 passed, 1 skipped by design (the
  download from Midnight's data provider), 1 failed: `testAddressTests`, whose Test of this Mac's proof server on
  `127.0.0.1:10573` found nothing listening. Of the stand-in server's 1,957 requests, none to a module's latest manifest
  by a sync or an update (the two there are the script's readiness check and the read of where coins were spent).
  The 12 transactions the stand-in node kept in it verified as above.
- By hand, test wallet A against this Mac's server with no node set: the first sync (25 requests at 3,670,546, the
  balances as before), Send opened and its sync (137 ms, 18 requests at 3,670,549), the review of 1 pssUSD to test
  wallet B (one coin of 100, change 99, the root of 3,670,549, 4 proofs "not measured on this device yet", the
  material missing, Send now disabled), then closed: nothing proved, nothing sent.

One transfer on Preprod from the same simulator, on 2026-12-02 (UTC): test wallet A to test wallet B, the Debug app,
this Mac's server and the node `wss://preprod-rpc.zkdojo.com`:

- 1 pssUSD: one coin of 100 spent (position 69,420), change 99, the root of height 3,672,975 (the sync opening Send
  made). The proving material downloaded from the review (12 files, 30.9 MB on disk). Send now: Build 56 ms, the root
  against the node 1.12 s, Prove 3.03 s (4 proofs, 8 threads, 18.5 kB), the node's verdict 1.18 s ("the node would take
  it now"), Submit 18.84 s to "finalized in block 3,672,993" (4.6 s to the block). Hash
  `3c735564630cad92729737a12bd3343d1a070f876bc84b4e4cb0c16ee823269f`.
- The fee, 385,524,859,401,903 specks (0.3855 DUST) from Dust chain 1052, equals the drafts of the same transfer by
  `umbra-sync` and by the web wallet at height 3,672,939. The app wrote it as "0.000000 DUST" in the Build step's note
  and in Transfers sent; a fee under 1 DUST now keeps its digits ("0.385524 DUST", `dustText`).
- Test wallet B, read with `umbra-sync`: pssUSD 400 to 401, one new coin of 1 at position 76,119. Test wallet A, in the
  app: an update that read privately showed the coin of 100 spent and the change of 99 at position 76,118 (pssUSD
  3,850 to 3,849) and settled Transfers sent ("A sync saw its coins spent").
- **Not tested**: a phone; a refusal, an expired root or a silence from a real node (the stand-in's only); a transfer
  that never reaches a block until its `goodUntil` passes, in the app (the library's settling of it is a Mac test); the
  review's estimate against a phone's proof times.

## The app: UmbraDB PIR Wallet

`App/` is the iOS app over `UmbraWallet`: the web wallet's screens ([umbra-web-client](https://github.com/midnight-experiments/umbra-web-client),
`src/ui/main.ts`) in native SwiftUI, in the same content and order. A wallet is created (24 new words, shown once) or
restored from its mnemonic (12 to 24 words) or a 32-byte Zswap seed in hex; a phrase that is not a valid BIP-39 mnemonic
is refused before anything is derived. On Restore wallet the words show as dots, as in a password field, each time the
screen opens, and the eye at the field's corner shows them and hides them again, keeping what was typed or pasted (a
paste while they are hidden stays hidden). Hidden, the field is one line high whatever it holds; shown, it starts one
line high and grows a line at a time with the words up to 120 points at the default text size (scaled with the text
size as the font's line is), then the words scroll inside it; OK, Back and Paste sit under it and move with it. The hidden field is marked as a one-time code, the one type with which the
keyboard offers no password to fill it (seen on the simulator, not on a phone), and nothing offers to save it (the app
has no associated domain); as in any password field, iOS empties it at the first key typed after it takes the keyboard
again.
The secret is kept in this device's Keychain only (readable while the device is
unlocked, never synchronized, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`), so the next launch opens the wallet with no
words typed; what a sync reads is kept in Application Support, excluded from backups, so the next sync reads only what is
new. Logout, after a confirmation, deletes the Keychain entry and everything synced for the wallet, from every server,
and returns to the first screen; Config's settings stay. It is offered whatever runs: a sync or an update under way is
stopped with no server waited for (its requests, its waits, its scan, the topics' socket), and nothing of it is shown or
written after the deletion. A Restore right after it starts once the stopped work has ended.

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
  their own names: the last 4, and "See all N syncs", a sheet of every one; last, the prover (below).
- **Config** (dark): the UmbraDB server (the public Preprod server by default; a server of one's own is typed there) and
  the Midnight Node RPC (the public Preprod node by default), each with a Test that asks the address as typed whether
  it answers (and sends nothing of the wallet); no proof server, as a transfer is proved on the device; the network and
  the genesis expected; the start date, the scan of the commitments file (Metal, or the CPU's cores), the padding of the
  PIR calls, keeping synced data, the following of new heights, the delay in blocks before what an update found is read
  privately (0, the default: "Read what is found at once"); Save Changes and Sync ("Save Changes" with no wallet open)
  and Restore Default Settings, each on a row of its own; Logout, offered whatever runs, which asks first (and says,
  while a sync runs, "Syncing stops now, with no server waited for"): the wallet's words (or its Zswap seed) are needed
  to open it again.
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
incoming banner, Resync, Save Changes and Sync, opening Send; and when the device was locked while the app was away
(`protectedDataWillBecomeUnavailable`), the return counts as unlocking the wallet and syncs. Every other update is the
incremental path above: a return after a minute or more away (`AppModel.returnAfterSeconds`), a height the WebSocket
missed, every 10 seconds while it is down, a topic message in step; what it finds shows as incoming and is read after
Config's delay. The socket closes when the app leaves the foreground and opens again on return. Stop WebSocket closes it
until Resync, which syncs and opens it again. Opening Send syncs as opening the wallet does (not while another request
runs): the sheet says so while the sync runs and gives a failure's reason, and Review waits for it.

**The prover** (Details, the last section, folded as the others): the proving material (how many of its 12 files are
held, where they came from, Download with its progress, Delete), the threads a proof takes, and "Prove the test
transactions", which proves the two synthetic transactions and shows each one's state, time, threads, the app's peak
memory, the room iOS reported and the hash; a proof under way can be cancelled (its result is discarded when it ends).
Config holds the material's source (Proving material, by default `https://srs.midnight.network/`) with the other
addresses. Logout leaves the material on the device: it is public, the same for every wallet, and kept in its own
folder of Application Support (`ProvingMaterial/`), outside the wallet's.

**Sending** (the Send sheet, see "Sending from the app"): the form and its review (the coins spent and the change, the
proofs the transfer takes and their time on this device, the proving material and the node it needs), then Send now:
each step with its state and time, the node's verdict, the submission, and the outcome; the transfers sent in Details
("Transfers sent"), their coins shown as sent until a sync, or an update that reads privately, sees them spent.
Unshielded tokens are not read. While the app is not active a plain cover hides the screen, so the system's snapshot
of it never shows words.

### Run it

Needs `Frameworks/` (as for the tests below: `scripts/test.sh`, or the Rust repository's `scripts/build-ios.sh` and the
two copies it makes) and XcodeGen (`brew install xcodegen`). Config starts from the public Preprod servers, over TLS:
UmbraDB at `https://preprod-umbradb.zkdojo.com` and the node at `wss://preprod-rpc.zkdojo.com` (`App/project.yml`,
`UMBRA_DEFAULT_SERVER`, `UMBRA_DEFAULT_NODE`); the app has no proof server, as it proves on the device. So a wallet
syncs with no address typed, on a simulator or a phone. A server of one's own is typed in Config's UmbraDB server
field, then Save (on the simulator this Mac's is `http://127.0.0.1:10540`; a phone cannot reach the Mac's
127.0.0.1), or set as a build's default (`SERVER` of `scripts/run-device.sh`). A configuration saved by an earlier
build, which held a proof server's address and maybe this Mac's server, loads with its server; the proof server's
address is not read. Plain HTTP is allowed to local addresses only (`NSAllowsLocalNetworking`). Someone else runs
the public servers: the UmbraDB server sees what any UmbraDB server sees (Details says what); the node is reached by
Config's Test and by a transfer, which sends it the proved transaction (its verdict, then the submission) and nothing of
the wallet's secrets.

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
received, cut the WebSocket or turn the made-up frames off while the test runs), and runs fifty tests: with
`MATERIAL` (a folder holding the proving material) it starts a second stand-in, `scripts/stand-in-material.mjs`, the
prover's tests download from (without it they are skipped), with `MATERIAL_PUBLIC=1` the one that downloads from
Midnight's data provider runs too, and with `SEND=1` a stand-in node, `scripts/stand-in-node.mjs`, for the sending
tests (without it they are skipped; with `TEXT_SIZE` they run the app at that text size). No test syncs from the
public servers or tests them: a test that opens a live wallet first types the stand-in's address in Config.

| Test | What it checks |
|---|---|
| `testCreateNewWallet` | through the stand-in: Create new wallet shows 24 words, the wallet syncs, "I saved them" hides them, Logout brings the first screen back |
| `testRestoreWallet` | through the stand-in: Restore's field, Back; a phrase whose checksum fails refused with the field emptied and nothing opened; an empty field; the BIP-39 test phrase of zero entropy opened and synced, its one spent coin shown, and its shielded address equal to `umbra-sync`'s |
| `testRestoreWordsHidden` | the fixture wallet and the public test phrase: Restore's words hidden at each opening (a secure field, its value dots), the eye showing and hiding them with the text kept, Back emptying the field, a paste while hidden staying hidden and equal to the phrase once shown, OK from the hidden state opening the wallet, a paste while shown, no Passwords offer while typing in either state and no alert or sheet after OK; the box one line high while hidden (empty or holding the phrase) and while shown and empty, a line higher at each line of words typed while shown, at its cap of 120 points with the phrase and no higher with more; at every step the eye at the box's top trailing corner with the same frame, the field ending before it, OK, Back and Paste directly under the box; at `AccessibilityL` and `AccessibilityXXXL`, one line hidden and shown empty, a line more once the words wrap, the cap scaled as the line |
| `testEachScreen` | the fixture wallet: the Dust total, the tokens, the status and its popover, Details (the last full sync's phases and requests, the scan measured, the parameters, each section opened), Config's two addresses (the public server and node) and their Tests, Receive's three addresses |
| `testDetailsFolded` | the fixture wallet: every section of Details folded at launch, the last full sync, the last incremental one and the last update at the top in that order ("None yet" in the second and third), each opened and closed by a tap on its header (the Prover section last among them); after six more syncs the last incremental at the top, the last 4 earlier syncs and "See all 5 syncs", whose sheet lists the 5; a section left open stays open after a visit to another screen; all folded again after a wallet is opened and at a new launch |
| `testFirstSyncProgress` | through the stand-in, a first sync held 12 s at the commitments file and 12 s at the ledger parameters: "Syncing", the bar and "Reading the commitments file…" at the first hold, a larger bar and "Reading the ledger's parameters" at the second, then the balances and no bar |
| `testFirstSyncFailsThenTryAgain` | through the stand-in, every shielded request closed without an answer: "The first sync failed", its reason, Try again and no bar; once the requests answer, Try again syncs and the balances show |
| `testReceiveAndSendInTheTabBar` | the tab bar: Wallet, Details and Config with no wallet open; with the fixture wallet, Wallet, Receive, Send, Details and Config; each sheet opened on the first tap from each of the three screens, twice in a row, and after it closes the same screen shown and selected, Receive and Send never selected; Logout takes the two entries away |
| `testTokenRows` | the fixture wallet: a token's balance and counts, its coins, a coin's position, path and spend height, the Dust chains |
| `testSendForm` | the fixture wallet, its sync held 8 s: opening Send starts a sync, said on the sheet, and Review pressed during it waits and then checks the form; each refusal of the form in the web wallet's words (no address, not an address, another kind of address, the wallet's own, a bad amount, more than can be sent, a coin waiting for a sync), Max, the review's coins and change, Send now disabled while the proving material is missing, and the review saying so |
| `testAddressBook` | the fixture wallet (Preprod): the address book's button beside the address, labelled; its list, the three entries in order, each its name and its address shortened; a choice replacing what the field held with the whole address, a second choice replacing the first, Close leaving it; the review reached with Wallet Bob's address and with Wallet Charlie's; the transfer fixture (network `local-test`, no entry of it): no button. With `TEXT_SIZE` the app runs at that text size |
| `testSendAccepted` | with `SEND` and `MATERIAL`, the transfer fixture: the review's estimate ("not measured on this device yet") and the material missing, downloaded from the review; Send now: build, the root against the node, prove (5 proofs), the node's verdict and submit, each seen running and done; "Accepted: finalized in block 1,001" and the hash; the coins spent "sent, not seen yet"; the record in Details' Transfers sent; the fixture's sync: the coins spent, the change a new coin; the record and the coins over a new launch; none after Full Sync, nor after Logout. The transaction the stand-in received is kept for a verifier outside the app |
| `testSendRefused` | the node takes the transaction, then reports it invalid: refused, no coin marked, the record refused with the reason; then refused by the node's verdict: nothing submitted, no record |
| `testSendNodeDoesNotAnswer` | a node that answers nothing (the root's step fails after 5 s), a port where nothing listens (unreachable), a node that never answers the submission (no coin marked; the record "no answer") |
| `testSendProofFails` | `-UmbraUITestProverRoom 400`: the room iOS reports below what a proof needs; the proof refused with the reason, nothing submitted, no coin marked, no record |
| `testSendNeedsTheMaterial` | the material's source missing a file: the download from the review stops naming it, Send now stays disabled; from the good source, enabled |
| `testSendCancelDuringProof` | one thread; Cancel while the proofs run: "a proof cannot be stopped, so it is still ending"; cancelled, nothing submitted, no coin marked; the next transfer is accepted, after which the review times a transfer's proofs from that last proof |
| `testSendExpiredRoot` | the node's verdict names an unknown Merkle root once: said, then a new sync, a new build and new proofs, and accepted; two verdicts asked, one submission |
| `testOpeningSendSyncs` | through the stand-in, the public phrase (no coin to send): opening Send starts a sync, said on the sheet while the shielded manifest of its height is held 4 s; the stand-in received one manifest by height and no latest manifest; with every shielded request failing, the failure and its reason on the sheet |
| `testAddressTests` | Config's two Tests against this Mac's server (typed) and the node (`NODE`, default the Preprod node), and against a port where nothing listens; no proof server's field or Test |
| `testConfigAddresses` | Config starts from the public server and node, the node's field named "Midnight Node RPC"; no choice of servers and no proof server; a server typed and saved is kept over a new launch; a configuration an earlier build saved (with a proof server's address, this Mac's server and following off), handed to the app as the saved value through the launch's arguments, loads with no error and keeps its server and settings; no wallet is open, so no server is asked anything |
| `testWebSocketCard` | through the stand-in: the public test phrase follows its topics; the WebSocket card (Connected, the heights, the last 4 frames), the sheet of every frame with what became of each (applied, already held, unreadable, another topic, a gap), Stop WebSocket, and Resync connecting again; its screenshots go to `OUT/shots/` |
| `testPendingBannerWhileFollowing` | the fixture wallet with a made-up following (`-UmbraUITestFixtureFollowing`) and a delay of 5 blocks: "1 incoming coin", "an update reads its amount privately in 3 blocks", and the status's popover "Yes, connected" with the following's height |
| `testSaveAndSyncEachPadding` | through the stand-in, keeping synced data off: each padding policy chosen with the wallet open, Save Changes and Sync, a first sync each time and the policy in Details' figures; a new launch opens the wallet from the Keychain and reads everything again |
| `testStartDate` | the date map read at the first sync with a start date, fewer bytes read; with the date off, every file from its start |
| `testDefaults` | what Save Changes keeps over a new launch, and Restore Default Settings bringing the defaults back (the public server and node), kept too |
| `testConfigButtons` | Save Changes (no wallet) and Save Changes and Sync (the fixture wallet) above Restore Default Settings, each on a row of its own and as wide as it; Logout, and neither of the two buttons it replaced |
| `testLogout` | through the stand-in: the public test phrase synced from two servers (the stand-in, and the same as `localhost`) has two stores in the app's folder; Logout asks first (Cancel leaves the wallet open), then shows the first screen with no file of the wallet left; a new launch opens no wallet and keeps Config's settings; the same words open the wallet with a first sync |
| `testLogoutDuringAHeldSync` | through the stand-in, not following: the public test phrase synced (its files on disk), then Incremental Sync held 60 s at the commitments file; Logout offered, its confirmation saying "Syncing stops now", the first screen within 5 s with no file of the wallet left, the request still held at the stand-in; still no file 5 s after its release; a new launch opens no wallet; the same words open the wallet with a full sync |
| `testLogoutWithTheServerDown` | through the stand-in: the public test phrase synced and following, then every request closed without an answer and the topics' socket refused; Incremental Sync, then Logout at once: the first screen within 5 s, no file of the wallet left, none 5 s later; a new launch opens no wallet; with the server back, the same words open the wallet with a full sync |
| `testReadWhereCoinsWereSpent` | the public phrase's spent coin: "height not read yet", then the height the nullifier table's PIR call reads; in Details the read is an earlier sync by its own name, neither the last full nor an incremental sync |
| `testZswapSeedWallet` | a made-up Zswap seed: a shielded-only wallet that says it has no Dust key, has the shielded address alone (`umbra-sync`'s), follows the shielded topic alone, and never reads `mod-dust` |
| `testCopyButtons`, `testNewWordsCopy` | each Copy of Receive, and a new wallet's words, pasted back on the Restore screen and shown with its eye, equal to what was shown (the words open the same wallet) |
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
| `testProveTheTestTransactions` | with `MATERIAL`: Config's proving material set to the stand-in source, Details' Prover opened, Prove disabled without the material, the 12 files downloaded, then the two test transactions proved, each done with its time, threads, the app's peak memory, the room reported and its hash; the proved bytes stay in the app's Documents for `scripts/app-proofs.sh` |
| `testAProofGoesOnInTheBackground` | with `MATERIAL`: one thread, Home pressed as the proofs start and the app brought back 20 s later; both done (the app's `proofs.jsonl` says when each ended) |
| `testMaterialFromTheDataProvider` | only with `MATERIAL_PUBLIC=1`: the material from the default source, `https://srs.midnight.network/`, once, then the test transactions proved with it |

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
folded (task 7.0.11); 13 again after Config lost its choice of Preprod servers and its proof server (task 7.0.15); 15
again after Logout's text changed, and 54 by a UI test, Logout's confirmation during a held sync (task 7.0.16); 08
again, and 39 to 42 by the status's UI tests (39 and 40 the fixture wallet's, 41 and 42
the public test phrase's through the stand-in), after the status's popover became a list (task 7.0.12); 43 by a UI
test after the two sync reports were saved (task 7.0.13); 44 to 49 by the sending UI tests on "iPhone Air" (the transfer
fixture's made-up chain and the stand-in node; project 00068, phase 5); 50 and 51 on 2026-12-02 after Restore's words
became hidden by default (task 7.0.14), and again the same day after its field grew with its words (task 7.0.21), the
public test phrase typed, taken with `xcrun simctl io … screenshot` while a UI test held the screen (XCUITest's own screenshots leave a secure field's content and its keyboard out); 52 and 53 by
`testAddressBook` on "iPhone Air" on 2026-12-02 (the fixture wallet; project 00068, task 5.4); 34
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
| <img src="docs/app/13-config.png" width="230" alt="Config: the UmbraDB server and the Midnight Node RPC, each with Test"> | <img src="docs/app/14-config-sync.png" width="230" alt="Config: the network, the start date, the scan, the padding"> | <img src="docs/app/15-config-wallet.png" width="230" alt="Config: Save Changes and Sync, Restore Default Settings, this wallet, Logout and what it stops"> |
| Config: the UmbraDB server and the Midnight Node RPC, each with Test | Config: the network, the start date, the scan, the padding | Config: Save Changes and Sync and Restore Default Settings on two rows; this wallet, Logout and what it stops |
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
| <img src="docs/app/30-config-scan.png" width="230" alt="Config: the scan of the commitments file, Metal or the CPU"> | <img src="docs/app/31-config-preprod-servers.png" width="230" alt="Config as it was in task 7.0.6: the Preprod servers, Public chosen; the Tests of the public server and node pass"> | <img src="docs/app/32-details-first-sync-public.png" width="230" alt="Details: the first sync from the public server, 7.60 s, 24 requests"> |
| Config: the scan of the commitments file, Metal or the CPU | Config as it was in task 7.0.6 (its Preprod servers' choice and proof server were removed in task 7.0.15): Public chosen; the Tests of the public server and node pass | Details: the first sync from the public server, 7.60 s, 24 requests |
| <img src="docs/app/33-following-public-wss.png" width="230" alt="Details: a following sync from the public server, the WebSocket at wss://"> | <img src="docs/app/34-first-sync-progress.png" width="230" alt="A first sync held at the Dust files: Syncing, the bar at half, Reading the Dust files, step 10 of 18"> | <img src="docs/app/35-first-sync-failed.png" width="230" alt="A first sync whose Dust requests failed: its reason and Try again"> |
| Details: a following sync from the public server, the WebSocket at `wss://` | A first sync held at the Dust files: "Syncing", the bar at half, the phase under way, step 10 of 18 | A first sync whose Dust requests failed: its reason and Try again |
| <img src="docs/app/36-logout-confirmation.png" width="230" alt="Logout's confirmation: the key and what was synced are deleted; the words open the wallet again"> | <img src="docs/app/37-details-earlier-syncs.png" width="230" alt="Details: the last 4 earlier syncs and See all 5 syncs"> | <img src="docs/app/38-details-all-syncs.png" width="230" alt="The sheet of every earlier sync"> |
| Logout's confirmation: the key and what was synced are deleted; the words (or the Zswap seed) open the wallet again | Details: the last 4 earlier syncs, newest first, and "See all 5 syncs" | The sheet of every earlier sync |
| <img src="docs/app/39-status-largest-text.png" width="230" alt="The status's popover at the largest accessibility text size: each value under its name"> | <img src="docs/app/40-status-largest-text-end.png" width="230" alt="The same popover scrolled to its end: the three buttons"> | <img src="docs/app/41-status-during-a-sync.png" width="230" alt="The popover during a held sync: the step under way, both sync buttons disabled"> |
| The status's popover at the largest accessibility text size: each value under its name (the fixture's following) | The same, scrolled to its end: the three buttons a row wide | During a sync held by the stand-in: the step under way, both sync buttons disabled |
| <img src="docs/app/42-status-problem.png" width="230" alt="The popover after a sync failed: the problem's message"> | <img src="docs/app/43-details-after-relaunch.png" width="230" alt="Details at a launch, its own sync held: the last full and incremental syncs read from the saved reports"> |  |
| After a sync whose Dust requests were closed: the problem's message, on Config | Details at a launch while its own sync is held: the last full and incremental syncs from the saved reports, "Syncing…" under the second |  |
| <img src="docs/app/44-send-review.png" width="230" alt="Send's review: the coins and change, the proofs it takes on this device, the proving material missing with its download"> | <img src="docs/app/45-send-proving.png" width="230" alt="Send now under way: Build and the root done, Prove running"> | <img src="docs/app/46-send-accepted.png" width="230" alt="Accepted: finalized in block 1,001; each step with its time; the hash"> |
| Send's review on the transfer fixture: the coins and the change, the 5 proofs it takes on this device (not measured here yet), the proving material missing and its download | Send now under way: Build and the root against the node done, Prove running, Cancel | Accepted, finalized in block 1,001 (the stand-in node), each step with its time, the transaction's hash |
| <img src="docs/app/47-wallet-sent-not-seen.png" width="230" alt="The Wallet screen: the two coins spent shown sent, not seen yet"> | <img src="docs/app/48-details-transfers-sent.png" width="230" alt="Details: Transfers sent, the record finalized at height 1,001"> | <img src="docs/app/49-send-cancelling.png" width="230" alt="Cancel during the proofs: the proof cannot be stopped, it is still ending"> |
| The Wallet screen after it: the two coins spent "sent, not seen yet" until a sync sees them spent | Details' Transfers sent: the token and amount, the recipient, the fee, the height, the coins and the change, the hash | Cancel during the proofs: a proof cannot be stopped, so it is still ending; its result is discarded and nothing is submitted |
| <img src="docs/app/50-restore-words-hidden.png" width="230" alt="Restore: the public test phrase typed, hidden as dots on one line, the eye at the field's corner, the keyboard with no Passwords offer"> | <img src="docs/app/51-restore-words-shown.png" width="230" alt="Restore: the same phrase shown after a tap of the eye, the field grown to its cap"> |  |
| Restore wallet, the public test phrase typed: the words hidden as dots on one line (as at each opening), the eye at the field's corner, the keyboard with nothing offered above its keys | The eye tapped: the same words shown, the field grown to its cap (120 points) with the rest of the words to scroll to, the eye crossed out; OK, Back and Paste under it |  |
| <img src="docs/app/52-send-address-book.png" width="230" alt="Send: the address book's button beside the field To"> | <img src="docs/app/53-send-address-book-list.png" width="230" alt="The address book: Wallet Alice, Wallet Bob and Wallet Charlie, each with its address shortened"> |  |
| Send: the address book's button beside the field "To (a shielded address)" | The address book: each entry's name and its address shortened; a choice puts the whole address in the field |  |
| <img src="docs/app/54-logout-during-sync.png" width="230" alt="Logout's confirmation while a sync is held: Syncing stops now, with no server waited for"> | | |
| Logout's confirmation while an Incremental Sync is held by the stand-in: "Syncing stops now, with no server waited for", Save Changes and Sync and Restore Default Settings disabled, "Syncing…" under them | | |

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
- **Logout while a sync runs** (task 7.0.16, by UI tests through the stand-in, Debug build): an Incremental Sync held
  60 s at the commitments file's read, the wallet's 17 files on disk: Logout offered, its confirmation saying "Syncing
  stops now", the first screen 2.78 s after the tap on Logout (as XCUITest measures it, its own waits included), 0
  files of the wallet while the request was still held, 0 files 5 s after its release, and no request from the app
  after Logout (the stand-in's log); with every request closed and the topics' socket refused (the Incremental Sync
  tapped before had failed by then), the first screen 1.74 s after the tap, 0 files then and 10 s later, and no request
  or socket upgrade after Logout. In both, a new launch opened no wallet and the same words opened it with a full sync. Not
  measured: a phone; a Metal pass or a PIR call under way at Logout (each ends first).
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
  screen's balances and counts equal token by token. The same after Config's This Mac (a button of that time, gone
  since task 7.0.15) and Save and sync: a first sync from the local server, its 28 coins equal to `umbra-sync`'s and
  to the public server's.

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
Config starts from (the public ones by default). `scripts/run-device.sh build-unsigned` builds for a phone with no
signing, which shows the project builds for one (that build cannot be installed). This Mac's server at `127.0.0.1` is
the simulator's: a phone cannot reach it.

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

The XCFramework is built with the Rust library's feature `prover` (`scripts/build-library.sh`, which `scripts/test.sh`
calls): the app's prover needs it.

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
