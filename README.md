# umbra-ios-client

UmbraDB PIR Wallet: an iOS wallet for Midnight that syncs its shielded tokens and Dust from an
[UmbraDB](https://github.com/midnightntwrk/umbradb) server by private information retrieval, and proves its transfers on
the phone.

<img src="docs/wallet.png" width="300" alt="The Wallet screen of a synced Preprod test wallet: the Dust total, the shielded tokens, the height at the top right">

- **Private sync**: the wallet downloads the same public files as every wallet, finds its own coins on the device, and
  reads their records through padded PIR calls; the server never learns which coins are the wallet's.
- **Proofs made on the phone**: a transfer is proved by the Midnight ledger's own prover inside the app; no secret key
  leaves the device.
- **Experimental**: built and tested on Midnight's Preprod network, not audited, not for real funds.

## What it does

| | |
|---|---|
| Create or restore | 24 new words shown once, or a wallet restored from its mnemonic (12 to 24 words) or a 32-byte Zswap seed in hex. The words are hidden as dots until the eye shows them, and are kept in the Keychain only |
| Private sync | Shielded tokens and Dust synced from an UmbraDB server, every file read at one block height; new heights followed over the server's WebSocket |
| Unshielded tokens | NIGHT and other unshielded tokens, read by the wallet's unshielded address and followed over the same WebSocket. On from the first sync, until the switch of the Wallet screen's Unshielded tokens section turns it off: a read names that address to the server |
| Receive | The shielded, unshielded and Dust addresses, each with Copy |
| Send | A shielded token to a shielded address, typed or picked from the address book, or NIGHT or another unshielded token to an unshielded address while their reading is on; reviewed, proved on the device and submitted to a Midnight node |
| Details | Each sync phase by phase with every request the server received, the WebSocket, the scan, the ledger parameters, the transfers sent, the prover |
| Config | The servers, the network, the start date, the scan, the padding of the PIR calls, the following of new heights; Logout |

| | | | |
|---|---|---|---|
| <img src="docs/app/05-wallet.png" width="180" alt="The Wallet screen: the Dust total and one row a shielded token"> | <img src="docs/app/44-send-review.png" width="180" alt="Send's review: the coins spent, the proofs it takes on this device, the proving material"> | <img src="docs/app/10-details-total.png" width="180" alt="Details: the last full sync phase by phase and its total"> | <img src="docs/app/13-config.png" width="180" alt="Config: the UmbraDB server, the Midnight node and the proving material, each with its default"> |
| Wallet | Send's review | Details | Config |

Every screen is in [docs/screens.md](docs/screens.md).

## Quick start

Needs a Mac with Apple silicon, Xcode 26, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
and [rustup](https://rustup.rs). The Rust library is built from its own repository, cloned beside this one:

```sh
git clone https://github.com/midnight-experiments/universal-gpu-reinspire-client
git clone https://github.com/midnight-experiments/umbra-ios-client
(cd universal-gpu-reinspire-client/mobile && rustup toolchain install)   # the toolchain and iOS targets it names
cd umbra-ios-client
scripts/build-library.sh
```

`scripts/build-library.sh` builds the library with its prover (`RUST_CLIENT` names another clone) and copies the two
build outputs in: `Frameworks/ps_clientFFI.xcframework` and `Sources/PsClient/ps_client.swift`. Neither is committed.

**On the simulator**: `scripts/app.sh` generates the Xcode project, builds the app (Debug), installs it on a booted
simulator and launches it.

```sh
xcrun simctl boot "iPhone 17"
scripts/app.sh                                        # SIMULATOR names another simulator, by name or UDID
CONFIGURATION=Release scripts/app.sh
```

**On an iPhone** (connected, unlocked, trusted, in Developer Mode): `scripts/run-device.sh` builds the Release app,
signs it automatically with the team given (which registers the identifier `local.umbradb.pir-wallet` with that team),
installs it and launches it.

```sh
DEVELOPMENT_TEAM=<team identifier> scripts/run-device.sh
```

**The default servers** are public Preprod servers, over TLS, so a wallet syncs with no address typed:

| | Default |
|---|---|
| UmbraDB server | `https://preprod-umbradb.zkdojo.com` |
| Midnight node | `wss://preprod-rpc.zkdojo.com` |
| Proving material | `https://srs.midnight.network/` |

**The server's revision**: the app asks UmbraDB's routes and topics by area, as UmbraDB serves them from `07fe2633`
on: `/shielded/…`, `/dust/…`, `/unshielded/…`, `/chain/parameters`, and the topics `shielded.generations`,
`dust.generations` and `unshielded.changes`. A server that does not serve one of the three modules answers its routes
`404`: the app shows that part as not served and syncs the others. An earlier server, which named the routes by module
(`/mod-shielded/…`, `mod-shielded.generations`), answers every one of them `404`, so each part shows as not served and
nothing is synced from it. Synced data kept on the device from before stays valid.

A server of one's own is typed in Config, or set as a build's default (`SERVER` and `NODE` of
`scripts/run-device.sh`; `UMBRA_DEFAULT_SERVER` and `UMBRA_DEFAULT_NODE` in `App/project.yml`). Plain HTTP is allowed
to local addresses only. UmbraDB's
[reaching-a-server.md](https://github.com/midnightntwrk/umbradb/blob/main/docs/private-sync/reaching-a-server.md) says
how to run a server.

## How the privacy works

A sync reads every file at one block height T. The server answers three kinds of request:

- **Public files**, the same bytes for every wallet: the commitments and nullifier files, the Dust spend file, the
  first-coins map, the Merkle trees' group roots, the manifests. The wallet reads each from the bytes it already holds
  to the end, checks it against the server's `ETag` and the manifest, and scans it on the device: the scan of the
  commitments file with the wallet's key finds its coins, the nullifier file shows which are spent, the Dust spend file
  shows where each Dust chain goes. None of this sends anything of the wallet.
- **PIR calls** for the records the wallet needs (its coins, their Merkle paths, its Dust records): each call holds
  encrypted requests the server cannot read, the wallet's own padded with dummies to a count Config sets.
- **The WebSocket** of new heights, the same two topics for every wallet.

What the server learns from the private sync: the address and times of the requests, the heights read, how far into
each file the wallet already held (at a first sync with a start date, about that date), and how many requests each PIR
call carried (the padding hides the exact count, except with `none`). An update between syncs that finds nothing sends no PIR call, so a
call after an update shows that something was found; Config's delay moves that read later. What it does not learn: the
wallet's keys, its shielded and Dust addresses, which coins and records are the wallet's, its shielded and Dust
balances, and whom it pays. The unshielded tokens, read beside it, are another matter: the next paragraph.

**Unshielded tokens are not read privately.** An unshielded address and its outputs are public on chain, and UmbraDB
serves them by address: `GET /unshielded/outputs?address=…`, `GET /unshielded/changes?address=…&since=…` and the topic
`unshielded.changes`, filtered by address, each name the wallet's unshielded address in the clear. The wallet reads
them from its first sync, until the switch of the Wallet screen's Unshielded tokens section turns that off. While it is
on, the server learns the wallet's unshielded address in the clear, and with it that the device at this network
address, making these private-sync requests at these times, holds that address and its public outputs. It learns
nothing more of the shielded tokens or the Dust: none of them is in those requests. A wallet created, or restored from
its words, names its unshielded address at its first sync, before the switch can be reached; one restored from a Zswap
seed has no unshielded address. Turned off, the wallet asks nothing about the address from then on, and no request
names any address of the wallet; the server keeps what it learned. The switch stays as it is set over Restore Default
Settings and a move to another server at Save Changes; Logout puts it back on, so the next wallet opened reads its
unshielded tokens from its first sync.

The wallet's secret (its mnemonic or Zswap seed) is kept in this device's Keychain only, readable while the device is
unlocked and never synchronized (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`). What a sync reads is public chain
data, kept in Application Support and excluded from backups. Logout deletes both. While the app is not active a plain cover
hides the screen, so the system's snapshot of it shows nothing.

UmbraDB's [private-sync documents](https://github.com/midnightntwrk/umbradb/blob/main/docs/private-sync/README.md)
describe the files, the calls and what each one reveals.

## Configuration

Config's settings are kept in the app's user defaults; Save Changes applies them (with a wallet open, Save Changes and
Sync), and Restore Default Settings brings the defaults back. Nothing in them is secret.

| Setting | Default | What it does |
|---|---|---|
| UmbraDB server (base URL) | `https://preprod-umbradb.zkdojo.com` | The private-sync server. Test asks it, as typed, whether it answers |
| Midnight Node RPC | `wss://preprod-rpc.zkdojo.com` | Where a transfer's root is checked and the transfer submitted. Empty: nothing can be sent. Test as above |
| Proving material (base URL) | `https://srs.midnight.network/` | Where the prover's 12 public files are downloaded from |
| Network | Preprod | Preprod, Preview, Mainnet or Undeployed: the addresses' prefix, and the genesis it brings |
| Genesis expected | Preprod's | A manifest that names another genesis is refused. Empty takes the server's |
| Wallet's start date | Off | A first sync reads the files from that day (UTC) on. Off reads every file from its start |
| Scan of the commitments file | Metal | Metal: the GPU, after a known scan passed on it; the CPU's cores when it cannot be used, with the reason in Details. CPU: the CPU's cores only |
| Padding of the PIR calls | `pow2` | `full` (always 32 requests), `pad8` (8 or 32), `pad4` (4, 16 or 32), `pow2` (the next power of two), `none` (the exact count) |
| Keep what is synced | On | The synced files kept on the device (never the key), so the next sync reads only what is new |
| Follow new heights | On | The server's WebSocket of new heights, while the app is in the foreground |
| Read what is found after N blocks | 0 | The delay before an update reads privately what it found; 0 reads it at once |

Whether the wallet reads its unshielded tokens is set on the Wallet screen, on by default, and saved with these
settings; Restore Default Settings and a move to another server leave it as it is, and Logout puts it back on. The
prover's thread count is set in Details, Prover. Logout, in Config under the wallet's identifier, asks first, stops
what runs, and deletes the wallet's key and everything synced for it; the settings stay.

## How it is built

A Swift package of three libraries and a command-line tool, and an iOS app on them:

- **`PsClient`**: the generated bindings of the Rust library of
  [universal-gpu-reinspire-client](https://github.com/midnight-experiments/universal-gpu-reinspire-client): the
  IPIR+SP client, the wallet's keys, the scan, the ledger's functions, the transfer's draft and the prover. One static
  library a platform (iPhone, simulator and Mac, arm64).
- **`UmbraClient`**: UmbraDB's private-sync client library, ported to Swift: the table layout, the manifest, the
  record formats, the date map, the Merkle paths, the IPIR+SP sizes.
- **`UmbraWallet`**: the wallet, ported from the web wallet
  ([umbra-web-client](https://github.com/midnight-experiments/umbra-web-client)): the shielded and Dust syncs, the
  following of new heights, the scan on Metal or the CPU, storage, the transfer, the node's client and the prover.
  `umbra-sync` runs one sync of a wallet on the Mac and writes its reading as JSON.
- **The app** (`App/`): SwiftUI screens, the Keychain store and the configuration, over `UmbraWallet`.

| Path | What |
|---|---|
| `Package.swift` | The package: `PsClient`, `UmbraClient`, `UmbraWallet`, `umbra-sync` and their tests |
| `Sources/PsClient/`, `Frameworks/` | The Rust library's bindings and XCFramework, copied in by `scripts/build-library.sh` (not committed) |
| `Sources/UmbraClient/` | UmbraDB's private-sync client library in Swift |
| `Sources/UmbraWallet/` | The wallet: `Sync/`, `Follow.swift`, `MetalScan.swift`, `Storage/`, `Send/`, `Prover/` |
| `Sources/umbra-sync/` | The Mac command line |
| `App/project.yml` | The app and its UI tests for XcodeGen; the generated `App/UmbraWalletApp.xcodeproj` is not committed |
| `App/UmbraWalletApp/` | The app: `Model/` (the wallet's model, the Keychain store, the configuration, the transfer) and `Views/` |
| `App/UmbraWalletAppUITests/` | The UI tests and the screen tour |
| `Tests/` | The package's tests; `Tests/UmbraWalletTests/Fixtures/` holds recorded and made-up data only |
| `vendor/umbradb/` | UmbraDB's private-sync test vectors, their licence and the commit they come from |
| `scripts/` | Building, running, the tests, and the stand-in servers the tests use |
| `docs/` | [library.md](docs/library.md), [measured.md](docs/measured.md), [tests.md](docs/tests.md), [screens.md](docs/screens.md), `app/` (the screenshots) |
| `LICENSE-APACHE`, `LICENSE-MIT`, `NOTICE` | The two licences, and what the repository holds or links of others |

[docs/library.md](docs/library.md) describes each part: a sync step by step, updates and following, the scan on the
GPU, the transfer, the node's client and the prover.

## Sending and proving

Send takes a shielded token, an address (typed, pasted or picked from the address book) and an amount (a dot or a
comma as its decimal separator). Opening Send starts a sync, and Review waits for it; the review shows the coins the
transfer spends, the change, the root it states, and the proofs it takes on this device. **Send now** then runs:

1. **Sync**, only when the last sync is more than 3 minutes old;
2. **Build**: the coins and their Merkle paths, the payment and the change, the fee in Dust from the most valuable
   Dust chain that can pay now, as an unproved transaction;
3. **Root against the node**: the node's genesis is the wallet's, and its Zswap root at the last sync's block is the one
   the coins' paths lead to;
4. **Prove**, on the device: one proof a coin spent, one a new coin, one for the Dust spend;
5. **Node's verdict**, asked without submitting;
6. **Submit**, followed into a block and to finality.

Each step shows its state and its time. A node that does not answer within 20 seconds fails its step. A root that
expired is said, and the transfer is synced, built and proved again, twice at most. A proof cannot be stopped: Cancel
discards its result. The coins spent show "sent, not seen yet" until a sync sees them spent, and the transfer's record
stays in Details, Transfers sent.

**An unshielded transfer** (NIGHT or another unshielded token, offered while the Wallet screen's switch has the wallet
read them; Send never turns it on) goes to an unshielded address, with no address book. It spends the outputs no
transfer sent is spending, the smallest that holds the amount or else the largest first, each signed with the wallet's
unshielded key. Three steps differ: **Chain against the node** compares the genesis alone, since no shielded path is
involved; **Prove** makes one proof, the Dust spend's; **Check**, after it, is the ledger's check of the finished
transaction (the Rust library's `checkWellFormed`, as the web wallet checks it), before the node is asked. A NIGHT
transfer of several outputs that costs more to dismiss than the ledger allows is refused earlier, by the draft at
Build, before any proof: under Preprod's parameters a transfer can spend one output with change, or two without. The
outcome gives the draft's reason, which says what one transfer can send, and nothing is proved or submitted; the Check
stays as the last guard. The outputs spent show "sent, not seen yet" until a read of the unshielded routes sees them
spent, or finds them unspent past the transfer's limit.

**The proving material** is 12 public files (29.9 MB): the Zswap spend and output circuits, the Dust spend circuit and
their parameters. The review downloads them once from Config's source, each checked against the SHA-256 the ledger
expects; they stay in Application Support, excluded from backups, and Logout leaves them. Before a proof the app checks
the memory iOS reports for it and refuses below 570 MiB, the prover's peak on an iPhone 13.

**What leaves the device**: to the node, its genesis and root questions and the proved transaction (for its verdict,
then the submission); to the material's source, the requests for its 12 files; to the UmbraDB server, the sync's
requests. The unproved transaction holds the secret keys the proofs need: it is never written or sent, and is cleared
when the proof ends.

## Measured

On an Apple M4 Max; no figure is from a phone yet.

- **A first sync** of the Preprod test wallet A: 25 requests, 5 PIR calls, 2.49 MB up, 5.71 MB down; a second sync a
  few seconds later, 17 requests (`umbra-sync` on the Mac against a local server, 2026-12-02).
- **The scan on the GPU**: 0.70 µs an entry with Metal against 12.44 µs on 8 CPU threads, a file of 1,000,000 entries
  ("iPhone 17" simulator, 2026-12-01).
- **A transfer on Preprod**, 1 pssUSD from test wallet A to test wallet B: 4 proofs in 3.03 s on 8 threads, finalized
  18.84 s after the submission ("iPhone Air" simulator, Debug build, 2026-12-02).

Every figure, with its date and device: [docs/measured.md](docs/measured.md).

## Tests

The package's tests run on the Mac with `swift test` (`scripts/test-client.sh` for `UmbraClient` alone, with nothing
built first) and on a simulator with `scripts/test.sh`; they check the Swift code against UmbraDB's vectors and the web
wallet's own answers. Scripts compare `umbra-sync` with the web wallet against a real server, request by request and
coin by coin. The app's UI tests (`scripts/ui-test.sh`) run against stand-ins of the UmbraDB server, the Midnight node
and the proving material's source, all on `127.0.0.1`. No test types a test wallet's words. Each kind of test, the
stand-ins and the table of UI tests: [docs/tests.md](docs/tests.md).

## Known issues

- **Experimental**: tested on Preprod only, not audited, and not measured on a phone since sending was added.
- **The hidden words field empties itself** at the first key typed after it takes the keyboard again (iOS does this for
  every secure field): words typed in two goes, or after a look with the eye, are lost at the second go. Pasting is not
  affected.
- **At the largest accessibility text sizes** the Restore screen's row of OK, Back and Paste is wider than the screen.
- **Deleting the app leaves the wallet's key in the Keychain**: installed again, the app opens that wallet with no
  words typed, and with the default settings, as the settings go with the app: it reads the unshielded tokens from that
  first sync, even if the switch was off before. Logout deletes the key.

## Related repositories

| Repository | What it holds |
|---|---|
| [universal-gpu-reinspire-client](https://github.com/midnight-experiments/universal-gpu-reinspire-client) | The Rust library this app links: the IPIR+SP client, the keys, the scan, the ledger's functions, the prover |
| [umbra-web-client](https://github.com/midnight-experiments/umbra-web-client) | The web wallet, whose sync, screens and transfer this app ports |
| [umbra-android-client](https://github.com/midnight-experiments/umbra-android-client) | Android: the same Rust client, over its library |
| [ios-shielded-umbra-sync](https://github.com/midnight-experiments/ios-shielded-umbra-sync) | The earlier iOS app, where the Metal scan comes from |
| [umbradb](https://github.com/midnightntwrk/umbradb) | UmbraDB: the server, the private-sync documents and the test vectors |

## Licence

Licensed under either of Apache License, Version 2.0 ([`LICENSE-APACHE`](LICENSE-APACHE)) or MIT license
([`LICENSE-MIT`](LICENSE-MIT)) at your option.

Two parts are derived from Apache-2.0 work and are licensed under Apache-2.0 only: `Sources/UmbraClient/` (a port of
UmbraDB's private-sync client) and the two files of `Sources/UmbraWallet/Metal/`. [`NOTICE`](NOTICE) names them and
what else the repository holds or links of others.

Unless you explicitly state otherwise, any contribution intentionally submitted for inclusion in this work by you, as
defined in the Apache-2.0 license, shall be dual licensed as above, without any additional terms or conditions.
