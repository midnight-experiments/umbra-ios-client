# The library

The Swift package (`Package.swift`) holds three libraries and a command-line tool; the app (`App/`) is built on them.
Its tests are in [tests.md](tests.md), its figures in [measured.md](measured.md).

| Part | Path | What it holds |
|---|---|---|
| `PsClient` | `Sources/PsClient/ps_client.swift` (generated, not committed), `Frameworks/ps_clientFFI.xcframework` (built, not committed) | The bindings of the Rust library: the IPIR+SP client, the wallet's keys, the scan, the ledger's functions, the transfer's draft and the prover |
| `UmbraClient` | `Sources/UmbraClient/` | UmbraDB's private-sync client library in Swift. It depends on nothing else in the package |
| `UmbraWallet` | `Sources/UmbraWallet/` | The wallet over `UmbraClient` and the Rust library: HTTP and its meter, the PIR reader and its padding, storage, the scan, the shielded and Dust syncs, the unshielded outputs, the following of new heights, the transfer, the node's client, the prover |
| `umbra-sync` | `Sources/umbra-sync/` | One sync of a wallet on the Mac, its reading written as JSON |

## PsClient

The Rust library of
[universal-gpu-reinspire-client](https://github.com/midnight-experiments/universal-gpu-reinspire-client) (`mobile/`),
built as one static library a platform (iPhone, simulator and Mac, arm64) with its UniFFI Swift bindings.
`scripts/build-library.sh` builds it with the feature `prover` and copies `Frameworks/` and
`Sources/PsClient/ps_client.swift` in. For distribution the XCFramework would be zipped into a release asset and named
with `.binaryTarget(url:checksum:)`; that is not done.

```swift
import PsClient
let client = try PsClient(rows: rows, cols: cols, masks: masks)
let request = try client.request(row: 42)                     // send request.bytes()
let row = try client.decode(request: request, answer: answer)  // u16 little-endian cells
```

In a checkout with no `Frameworks/`, `UMBRA_WITHOUT_PS_CLIENT=1` leaves `PsClient` and everything built on it out of
the package, so `UmbraClient` and its tests build with nothing else (`scripts/test-client.sh` sets it).

## UmbraClient

What a wallet computes from the manifests, the public files and the PIR answers, ported file by file from UmbraDB's
TypeScript (each file names its source): the table layer (profile, shapes, placement, cells, capacity, the manifest,
calls, refusals, routes, changes), the record formats (shielded, Dust spends and first coins, the date map, LEB128), the
file `ETag`, the topics' messages, the ledger parameters, the Merkle paths with the tree hash given by the caller, the
IPIR+SP sizes and the masks file. Its tests run UmbraDB's client vectors, copied into `vendor/umbradb/` by
`scripts/vendor-umbradb-vectors.sh` from one UmbraDB commit (`vendor/umbradb/COMMIT`, now `07fe2633`, the first with
the routes and topics named by area). A sync module's name (`mod-shielded`, `mod-dust`, `SyncModule`'s raw value) is its
identity in a manifest's checks and a file's `ETag`; its routes and its topic are under its area (`SyncModule.area`:
`/shielded/…` and `shielded.generations`, `/dust/…` and `dust.generations`), and the ledger parameters are
`/chain/parameters`. What only the ledger computes
(the tree hash, Dust coins derived from a record or a spend) is asserted by `UmbraWallet`'s tests, with the Rust
library.

## UmbraWallet: a sync

`Wallet` syncs as the web wallet ([umbra-web-client](https://github.com/midnight-experiments/umbra-web-client)) syncs,
every file at one block height T. The shielded half and the Dust half run at the same time, each reading its files at
the same time. A half whose sync fails goes back to what it held, in memory and in storage
(`Storage/SyncJournal.swift`); the other half's result stands.

| Step | Shielded (`mod-shielded`, under `/shielded`) | Dust (`mod-dust`, under `/dust`) |
|---|---|---|
| The target height T | A topic message's height, or the server's height: the `X-Umbra-Height` of a `416` to a range no file reaches; never below a height the wallet saw or holds its files at | The same T |
| The files as of T, at the same time | `commitments`, `nullifiers` and the group roots of `paths`: from the bytes held to the file's end (a first sync from byte 0, or from the date map's pointer when a start date is set). T is stored with the files | The first-coins map and its change log, the commitment tree's group roots, `spends` from the chunk holding its next entry |
| T refused | `409 height-ahead`: asked again after 1, 2, 4, 8, then every 10 s. `410`: every file read again as of the `latest` the refusal names, at most 5 times; a new chain or era starts the half again | The same |
| The files checked (`Sync/FileCheck.swift`) | A copy held from byte 0 hashes, with the genesis, the era, the module and the name, to T's `ETag`; a difference appends nothing and the file is read whole again. A first sync checks against the manifest of T | The same, `spends` included; `generation-paths` against the manifest's `etag` |
| On the device | The scan of the new commitment entries (Metal, or the CPU's threads): every match is a candidate; every coin's nullifier against the new nullifier entries | The map against the Dust public key; the change log's entries of the wallet's own Night records |
| The manifest of T | `GET /shielded/<T>/manifest`, its genesis and era checked; never the latest manifest | The same; the generation tree's group roots as of T |
| Masks | The blocks served of `commitments` and `paths` at T; a returning wallet only the blocks that changed | The same for `paths`, `first-coins`, `generation-paths` |
| PIR calls, padded, at T | `commitments`: the candidates' records, each settled by decrypting the coin and recomputing its commitment. `paths`: the groups of the coins without a full record | `first-coins`: the candidates' records. `paths`: the group of every coin the walk reached. `generation-paths`: the chains' Night records |
| A call refused | `503 server-busy`: the same call sent again at T after `Retry-After` (2 s without one, 10 at most) and up to as much again at random; refused 11 times, the half fails and the report says the server is busy. `503 height-busy`: every file read again as of the latest height, as after a `410` | The same |
| With no request | Spends, from the nullifier file's 7 bytes an entry | Where a chain goes, from the spend file's 4 bytes an entry (the walk) |

Padding (Config, `umbra-sync --padding`): a call's requests to a table are the wallet's rows, then dummies up to a
count; the server sees the count, never which rows. `full` sends 32 always; `pad8` 8 or 32; `pad4` 4, 16 or 32; `pow2`
(the default) the next power of two, at least 1; `none` the exact count, and no call with nothing to read.

A module the server does not serve is left out, and the others sync: `Wallet.served` is false for a sync module whose
file route answers `404` to the read of the server's height (`shielded/file/commitments`, `dust/file/spends`), and the
view carries it. Any other `404` of a served module is its half's error.

A sync or an update whose task is cancelled (the app's Logout) stops at its next request, at its next wait, or at the
end of the CPU scan's piece under way (8,192 entries a thread); a Metal pass or a call into the Rust library under way
ends first. Each half it interrupted goes back to what it held, no report is kept, and `Wallet.sync` throws
`CancellationError`. `ClosableStorage` refuses every call once closed; Logout closes the wallet's store before it
deletes the wallet's files.

## umbra-sync

One sync of one wallet on the Mac, its reading written as the web wallet's headless sync (`headless-sync.ts`) writes
it (`{ view, reports }`). The mnemonic is read from an environment variable (`--env`, `PSS_MNEMONIC_A` by default)
and is never printed or written; the wallet's data is kept in memory, or in a folder with `--storage`.

```sh
swift build -c release --product umbra-sync
.build/release/umbra-sync --server https://preprod-umbradb.zkdojo.com --padding pow2 --out reading.json
```

The variable must be set in the environment beforehand, from a file and never on the command line. The options are
`headless-sync.ts`'s (`--env`, `--syncs`, `--wait`, `--history`, `--genesis`, `--start-date`, `--calls`, `--padding`,
`--short`, `--no-dust`, `--out`) and `--storage DIR`, `--scan metal|cpu` (Metal by default), `--scan-threads N`,
`--at TIME` (the time the Dust is valued at), `--network NAME` (the network of the wallet's addresses, `preprod` by
default), `--unshielded` (the unshielded outputs read too, and their line printed as `headless-sync.ts` prints it),
`--follow SECONDS` (the topics followed for that long after the syncs), and `--draft auto|TYPE:AMOUNT`, `--to`, `--now`,
`--draft-out`, which draft transfers up to the unproved transaction and write only their figures and lengths.

## Updates between syncs, and following new heights

A sync reads the manifests and the masks and makes the PIR calls whatever the scan found. It runs only when the person
asks: opening the wallet (at launch, Restore, Create), Incremental Sync, Full Sync, Sync now, Resync, Save Changes and
Sync, opening Send; and on return to an app that was locked while away. Every other update runs `Wallet.update`, both
modules at once, every file at one target height T:

1. every file's missing bytes as of T (a topic message in step brought them already);
2. the scan for the wallet's own entries, the spends the new nullifier entries show, the change log's entries of its
   Night records, and whether a Dust chain waits for a check. What is found shows as incoming;
3. only when a private read is due: the manifest of T, the masks that changed and the calls, padded as a sync's.

A private read is due once something waits and the wallet's delay (`WalletOptions.readDelay`, Config's delay in blocks,
0 by default) has passed since it was found. With nothing found an update sends no manifest, mask or call.

`Follow.swift` keeps one WebSocket to the server (`ws://` for `http://`, `wss://` for `https://`), subscribed to
`shielded.generations` and `dust.generations`:

- **A message in step** (its height follows the files' height): its bytes are appended to the files held and compared
  with the wallet's keys on the device; nothing is sent unless a private read is due.
- **A missed height**, with the socket up: an update at the height of the latest message, with no request for the
  server's height. A socket opened again, or an unreadable frame: an update at the server's height.
- **The socket down**: it opens again 3 seconds after it closed, nothing is replayed, and an update at the server's
  height runs about every 10 seconds.
- **In step with nothing due**: nothing is sent at all.

The files a message grew are saved with the wallet's state within 30 seconds. The socket's record keeps its state, its
counts and its last 50 frames. In the app the socket closes when the app leaves the foreground; on return after a minute
or more an update runs, and the socket opens again. Stop WebSocket closes it until Resync.

## Unshielded outputs

A port of the web wallet's unshielded part (`src/net/unshielded.ts`, `src/sync/unshielded.ts`), in
`Net/UnshieldedClient.swift` and `Sync/Unshielded.swift`. It runs only with `WalletOptions.unshielded` on (off by
default: every request names the wallet's unshielded address) and for a wallet with an unshielded key (not one opened
from a Zswap seed).

| | |
|---|---|
| Routes | `GET /unshielded/outputs?address=` (every output of the address) and `GET /unshielded/changes?address=&since=` (those created or spent above a height), both paged by `cursor` and asked with `limit=1000`, the longest page the server gives, both answering `{height, hash, outputs, nextCursor}`. The address is Bech32m text of the wallet's network; heights and values are decimal strings |
| A read | With nothing held: every page of `outputs` as of the first page's height, then `changes` since that height. With rows held: `changes` since the height held. A read is applied and saved only when every page came, each is of the route's shape and of the first page's height and hash, no row is above that height, and no row contradicts another or a row held (another type, value or creation for the same output, or a spend taken back or moved); otherwise (a malformed answer, a cursor that repeats, `since-above-height` too) the rows stay as they were. A later read may add a spend to an output held |
| In a sync | After the two halves, as a phase `unshielded` of the same report. It passes or fails alone: its failure is `SyncReport.unshielded.error` and the view's `problem`, never the sync's error. A `404` is "not served" (`served` false), not an error |
| State | `{address, height, hash, outputs}` with a mark per output a transfer of this wallet spends (`sentIn`), the third, optional member of the wallet's record (`wallet.plist`). A record written before it loads without it |
| Whether an output generates Dust | Each row keeps `registeredForDustGeneration` (spec 00105, Decision 11): `true` or `false`, none where the server gives null (it has no `core-dust-generations`) or nothing; another value refuses the row. A row that does not say (a frame's, a server's without the module) never takes the flag held away, as it never takes the block time away. A row stored before the flag was kept has none |
| In a report | The request's path shows `unshielded/outputs?address=…` with `&since=N` or `&cursor=…` after it: neither the address nor the cursor |
| The view | `WalletView.unshielded`: the address, `served`, `problem`, the height, the outputs, a balance per token type (the sum of the rows with no spent height, and of those no transfer sent spends), the topic's state, the last read. NIGHT is the token type of 64 zeros |

Following (`Follow.swift`): once the socket is open the wallet sends a second subscription,
`{"type":"subscribe","topics":{"unshielded.changes":{"address":["mn_addr…"]}}}`, after the one for the two
`generations` topics (none of those for a module the server does not serve). The acknowledgements are told apart by the
topics they name. A `height` frame carries the frame's own height and hash, and a message for the address only when one
of its outputs was created or spent:

- **A frame in step** (its height follows the rows' height): the rows it names are applied, and the height moves; a
  frame at or under the rows' height is ignored. Nothing is sent.
- **A frame that cannot be placed or applied**: out of step; without a height, a hash or a list of messages; with two
  messages for the address; with an incomplete or unreadable message; or naming an output created twice, or the spend
  of an output not held or already spent. It applies nothing, and one read of `changes` follows. So does a socket
  opened again. Frames that arrive during a read wait for it; a read asked for while one runs is made after it.
- **The topic refused** (an `error` frame), or **the socket down**: a read of `changes` about every 10 seconds. After
  a read that failed the next one waits that long too.
- **A server that does not serve the module**: no subscription for the address and no read between syncs; each sync
  asks once, and a sync that finds it served sends the subscription.

The follower's state changes only on its owner's actor: `Follow.work(isolation:)` runs there, and a sync's read is taken
up by the follower when the sync ends (`synced()`). A sync asks again for a sync module an earlier sync found served,
so a server that drops one is seen at the next sync.

## The scan on the GPU

The scan of the commitments file runs on the GPU through Metal (`Sources/UmbraWallet/MetalScan.swift`), as the web
wallet runs its scan on WebGPU. The 32-bit-limb kernels and their Swift host are copied from
[ios-shielded-umbra-sync](https://github.com/midnight-experiments/ios-shielded-umbra-sync) (`Metal/PssScanW32.msl`,
`Metal/MetalScanner.swift`; each file says where it comes from).

- **Compiled at run time**: the kernels' source is a resource named `.msl` so no build compiles it, compiled with
  `MTLDevice.makeLibrary(source:)` as Metal Shading Language 3.0. The app compiles it at launch, off the main thread,
  when Config chooses Metal.
- **Checked before use**: a known scan (UmbraDB's fixture chain, 15 entries, a public test secret) runs on the GPU and
  its matches are compared; with other matches the GPU is not used.
- **The CPU's cores otherwise**, with the reason in the scan's name, which Details shows: no Metal device, kernels that
  do not compile, a failed known scan, the app not in the foreground (iOS refuses GPU work in the background), or a GPU
  scan that throws. A fallback never fails the sync. Every match, whichever scan found it, is confirmed with the CPU
  kernel.
- **The secret**: the GPU needs the encryption secret key's scalar, which the Rust library keeps.
  `WalletKeys.gpuScanSecret()` hands a copy for one scan; the scan zeroes it after the call, never stores, logs or sends
  it, and releases the GPU's buffers. The scalar finds and reads the wallet's shielded coins; it cannot spend them. The
  copies the generated bindings make on the way are freed without being zeroed.

## A transfer, up to the unproved transaction

`Sources/UmbraWallet/Send/` ports the web wallet's `draftTransfer` (`src/send/transfer.ts`). Swift gathers what a
shielded transfer takes from the wallet's last sync, all of it public, and the Rust library's `draftTransfer` builds
the unproved transaction with the ledger crate (`midnight-ledger-v9` 1.0.2, the prover's release).

- **`transferInputs(_:now:)`**: the coins of the token that can be spent now, the ones that pay the amount
  (`chooseCoins`: the smallest that holds it, or the largest first), each coin's commitment checked and its path to the
  last sync's root (no request); every Dust chain that can pay now, those worth 0 included, in ascending generation
  index (`feeChains`), each with its coin, Night record, both paths and their roots (`dustFee`), with at least a minute
  left of the grace period; the ledger parameters the last sync read. A refusal is in the web wallet's words.
- **`draft(_:now:)`**: the Rust library's `draftTransfer`, then each spend's nullifier checked against the coin's. The
  library chooses which chains pay as midnight-wallet does (spec 00105, F1): the smallest worth more than 0 first, a
  retry largest first when those run out. The result, a `DraftedTransfer`, holds the review (the coins spent, the
  payment's and the change's commitments, the root, the fee and its passes, the chains that pay it in the order taken
  with what each pays, the end of the grace period) and the unproved transaction.
- **The unproved transaction is a secret**: its proofs' inputs hold the coin and Dust secret keys. `DraftedTransfer`
  hands its bytes out only inside `withTransaction { … }`, never writes them, and zeroes them at `clear()` or when
  released. The secret keys stay in the Rust library's `WalletKeys`.
- **The fee moves a little with the randomness**: the ledger draws new nonces for every build, and a value whose
  encoding is a byte shorter shifts the transaction's size and the fee. Two builds of one transfer can differ in the
  fee by a few thousandths of a percent.
- **The amount** is read with a dot or a comma as its decimal separator; a comma typed in the Send form shows as a dot.
- **Every coin synced before the draft** (spec 00105, Decision 8). A sync reads one padded call to each group table
  (`paths`, `generation-paths`): a coin or Dust chain whose group did not fit waits for a later sync, and a chain whose
  Night record a topic message rewrote has no generation path for it. Such a coin still counts in what the Send form
  allows. Before each draft (a transfer, a NIGHT transfer, a dApp's fee), however recent the last sync, the wallet
  checks the coins the transfer chooses and every Dust chain that can pay, a chain found and not checked yet included,
  or the Dust half itself while no private read of it passed (`notSynced`); while something is not synced at its
  module's last sync, it runs a sync in which that module's tables read every group missing, in as many padded calls as
  they take (`syncFor`; a transfer's step **Paths**), and checks again. At most 3 such syncs, failed or not, and none
  for a module the server does not serve. Only then does it refuse (`NotSynced`), naming each coin (by position) or
  chain (by generation index), why, and the last sync's failure; a dApp's page is told how many, not which
  (`NotSynced.forPage`). The app makes the last check and the draft in one request of the wallet's line, the follower's
  messages held from the first sync to the draft's end (`WalletModel.draftSynced`). A dApp's fee is drafted first with
  the wallet as it is (`draftDappBalanceBeforeSync`): while something is not synced, with no chain offered, so that a fee
  the Dust the transaction carries pays whole (Decision 6) takes none and needs no sync; only a fee that takes a chain
  waits for the syncs and is drafted again, as the web wallet's `draftBalance`. When those syncs leave something not
  synced, the fee is priced once more against the carried Dust alone, under the parameters the syncs read, before the
  refusal stands (`draftDappFeeSyncing`). A `NotSynced` stands only when something is still not synced once the
  messages held during the syncs are applied, and a transfer's step **Paths** counts its syncs against step **Build**'s
  bound of 3.
- **A dApp's fee allowance** (spec 00105, Decisions 10 and 11). A Dust registration in a dApp's transaction may let its
  NIGHT pay part of the fee. The library counts that NIGHT from this wallet's unshielded rows (`nightOutputs`: every
  unspent NIGHT row, its block time to the millisecond, or the draft's time when it has none, so it generated nothing,
  and its flag), at the draft and at the check before the hand-back, from the same rows (`DraftedDappBalance.night`).
  It refuses `InvalidRequest`, in the web wallet's words, an allowance of another key, one whose NIGHT the rows hold
  without the flag, and one above what the NIGHT generated (a row not held counts 0). Only the library knows which
  NIGHT a transaction registers, so before the draft the connector finds which rows without a block time or a flag the
  draft counts (`countsNightOf`: a draft with those rows' flags left out refuses for the flag) and reads what they lack
  (`Wallet.readNightRows`: `changes` above the lowest of them, every page, only those two fields taken). A read that
  fails refuses `InternalError` in the web wallet's words: the creation time of the NIGHT when a counted row has no
  block time, else whether it generates Dust. After a refusal above what the NIGHT generated, the wallet reads its
  unshielded rows once more and drafts again only if they changed (`draftConnectorDappFee`); both drafts' syncs count
  against one bound of 3.
- **A dApp's transaction too slow to dismiss** (spec 00105, Decision 13). The library's draft prices the whole as it
  will be sealed and refuses `InvalidRequest`, in its own words, one that would take longer to dismiss than the ledger
  allows for its size ("this transaction would take X to dismiss, more than the Y the ledger allows for its size"),
  before anything is approved or proved. The app passes the refusal to the page as the draft's others.

## The node's client

`Sources/UmbraWallet/Send/Node.swift` ports the web wallet's `src/send/node.ts`: JSON-RPC over one WebSocket
(`NodeConnection`), the chain's genesis, the node's Zswap root after a block (`zswapRootAt`), the unsigned extrinsic
`Midnight.send_mn_transaction(bytes)` with its indexes read from the node's metadata (`extrinsicFor`; `Metadata.swift`
reads metadata of versions 14 and 15 as far as that needs), the node's verdict before submission (`nodeVerdict`:
`TaggedTransactionQueue_validate_transaction`, which takes nothing), and the submission followed into a block and to
finality (`submitTransaction`). The refusals are in the web wallet's words.

## The prover

`Sources/UmbraWallet/Prover/` proves a transfer on the device with the ledger's own prover (`midnight-ledger` tag
`ledger-9.1.0.2`), compiled natively in the Rust library (`prove(unproven:material:threads:)`, the feature `prover`).
It stands where the web wallet posts the unproved transaction to a proof server; nothing leaves the device.

- **The proving material** (`MaterialStore`): the 12 public files a shielded transfer with its Dust fee needs (the Zswap
  spend and output circuits, the Dust spend circuit, the parameters for 2^13 to 2^15 rows; 29.9 MB), each with the
  SHA-256 the ledger expects. Downloaded once from Config's source (`https://srs.midnight.network/` by default), each
  written under a temporary name, checked (status, size, SHA-256) and only then moved into place, in Application
  Support (`ProvingMaterial/`), excluded from backups. Every file is checked again before use; a file whose hash fails
  is deleted so the next download fetches it again. Logout leaves the material: it is public and the same for every
  wallet.
- **A request** (`Prover`): one at a time, off the main thread, in the order made. It takes a `DraftedTransfer` (or a
  test transaction) and gives the proved, bound transaction and its hash, or an error with only the library's fixed
  reasons. It records the proofs' time, the threads (Details; by default the processor count, at most 8), the process's
  peak memory and the room iOS reported.
- **Cancelling**: a waiting request ends at once; a proof under way cannot be stopped, so its result is discarded.
- **The background**: each proof asks iOS for time to end (`beginBackgroundTask`).
- **Memory**: a failed allocation ends the app, so a request is refused, with the reason, when iOS reports less than
  570 MiB of room for the app (the process's peak while proving on an iPhone 13). A simulator reports 0, read as "not
  reported".
- **The unproved transaction** is reached only inside `withTransaction`, and its holder is cleared when the request
  ends. The Rust library zeroes the buffer it is handed. Not zeroed: the copy the generated bindings write before the
  call, and the ledger's own structures.
- **Two test transactions** (`TestTransactions/`, made-up keys, public): a Zswap transfer of 3 proofs and a Dust spend
  of 1, proved from Details, Prover. Their proved bytes are written to the app's Documents (`prover-tests/`) for a
  verifier outside the app; a transfer's transaction is never written anywhere.

## After a transfer, and the address book

`Sources/UmbraWallet/Send/SentTransfer.swift` keeps each transfer sent: recipient, token, amount, fee, the
transaction's hash, the node's verdict, the blocks that took it, the coins spent and the change, the reason of a
failure. The record is kept with the wallet's data (`transfers.json`; Logout deletes it) and listed in Details,
Transfers sent. The coins it spends show "sent, not seen yet" until a sync, or an update that reads privately, sees
them spent. A transfer the node refused or dropped takes its marks off at once; one that never reaches a block frees
its coins once the chain can no longer take its Dust spend (`goodUntil`).

`Sources/UmbraWallet/Send/AddressBook.swift` is the Send form's fixed address book: Wallet Alice, Wallet Bob and Wallet
Charlie, three Preprod shielded addresses, each one constant. A wallet is offered the entries of its own network whose
address is not its own; with none left the button is not shown. Nothing is added, changed or removed in the app.

## Where the files are

| Path | What |
|---|---|
| `Package.swift` | The package: `PsClient`, `UmbraClient`, `UmbraWallet`, `umbra-sync` and their tests |
| `Sources/PsClient/`, `Frameworks/` | The Rust library's bindings and XCFramework, copied in by `scripts/build-library.sh` (not committed) |
| `Sources/UmbraClient/` | UmbraDB's private-sync client library in Swift |
| `Sources/UmbraWallet/` | The wallet: `Sync/`, `Follow.swift`, `MetalScan.swift`, `Metal/`, `Storage/`, `Send/`, `Prover/`, `Connector/` |
| `Sources/umbra-sync/` | The Mac command line |
| `App/project.yml` | The app and its UI tests for XcodeGen; the generated `App/UmbraWalletApp.xcodeproj` is not committed |
| `App/UmbraWalletApp/` | The app: `Model/` (the wallet's model, the Keychain store, the configuration, the transfer), `Views/` and `Connector/` (the dApps) |
| `App/UmbraWalletAppUITests/` | The UI tests and the screen tour |
| `Tests/` | The package's tests; `Tests/UmbraWalletTests/Fixtures/` holds recorded and made-up data only |
| `vendor/umbradb/` | UmbraDB's private-sync test vectors, their licence and the commit they come from |
| `scripts/` | Building, running, the tests, and the stand-in servers the tests use |
| `LICENSE-APACHE`, `LICENSE-MIT`, `NOTICE` | The two licences, and what the repository holds or links of others |
