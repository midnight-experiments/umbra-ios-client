# umbra-ios-client

UmbraDB PIR Wallet: an iOS wallet for Midnight that syncs its shielded tokens and Dust from an
[UmbraDB](https://github.com/midnightntwrk/umbradb) server by private information retrieval, and proves its transfers on
the phone.

<img src="docs/wallet.png" width="300" alt="The Wallet screen of a synced Preprod test wallet: the Dust total, the shielded tokens, the height at the top right">

- **Private sync**: the server never learns which coins are the wallet's.
- **Keys in the Keychain only**: the wallet's words stay in this device's Keychain, never synchronized and never sent.
- **Proofs made on the phone**: a transfer is proved by the Midnight ledger's own prover inside the app; no secret key
  leaves the device.
- **Unshielded tokens by address**: read from a server that serves them, until a switch turns that off. That read is
  not private: it names the address, which is public on chain.
- **A dApp's wallet**: a dApp's page opened in the app reaches the wallet through the DApp Connector API 4.1.0.
- **Experimental**: built and tested on Midnight's Preprod network, not audited, not for real funds.

## What it does

| | |
|---|---|
| Create or restore | 24 new words shown once, or a wallet restored from its mnemonic or a Zswap seed |
| Private sync | Shielded tokens and Dust, read at one block height and followed as new blocks arrive |
| Unshielded tokens | NIGHT and other unshielded tokens, read by the wallet's unshielded address |
| Receive | The shielded, unshielded and Dust addresses |
| Send | A shielded or an unshielded token to an address: reviewed, proved on the device, submitted to a Midnight node |
| Details | Each sync request by request, the scan, the transfers sent, the prover |
| Config | The servers, the network and the sync's settings; the dApps' addresses; Logout |
| dApps | A dApp's page opened in the app, with the connection and each transaction approved in the app |

| | | | |
|---|---|---|---|
| <img src="docs/app/05-wallet.png" width="180" alt="The Wallet screen: the Dust total and one row a shielded token"> | <img src="docs/app/44-send-review.png" width="180" alt="Send's review: the coins spent, the proofs it takes on this device, the proving material"> | <img src="docs/app/10-details-total.png" width="180" alt="Details: the last full sync phase by phase and its total"> | <img src="docs/app/13-config.png" width="180" alt="Config: the UmbraDB server, the Midnight node and the proving material, each with its default"> |
| Wallet | Send's review | Details | Config |

Every screenshot is in [docs/screens.md](docs/screens.md); the dApps screens have none yet.

## Quick start

Needs a Mac with Apple silicon, Xcode 26, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
and [rustup](https://rustup.rs). The app runs on iOS 16 or later. The Rust library is built from its own repository,
cloned beside this one:

```sh
git clone https://github.com/midnight-experiments/universal-gpu-reinspire-client
git clone https://github.com/midnight-experiments/umbra-ios-client
(cd universal-gpu-reinspire-client/mobile && rustup toolchain install)   # the toolchain and iOS targets it names
cd umbra-ios-client
scripts/build-library.sh             # builds the Rust library and copies it in
xcrun simctl boot "iPhone 17"
scripts/app.sh                       # builds the app, installs it on the booted simulator and launches it
```

On an iPhone (connected, unlocked, trusted, in Developer Mode):

```sh
DEVELOPMENT_TEAM=<team identifier> scripts/run-device.sh
```

The defaults are public Preprod servers, so a wallet syncs with no address typed. [docs/running.md](docs/running.md)
covers the build's outputs, a Release build, the default addresses and a server of one's own.

## Configuration

Settings are changed on the Config screen and kept in the app's user defaults. The ones changed first:

| Setting | Default | What it does |
|---|---|---|
| UmbraDB server | `https://preprod-umbradb.zkdojo.com` | The private-sync server |
| Midnight Node RPC | `wss://preprod-rpc.zkdojo.com` | Where a transfer is checked and submitted |
| Proving material | `https://srs.midnight.network/` | Where the prover's 12 public files are downloaded from |
| Network | Preprod | Preprod, Preview, Mainnet or Undeployed |
| Wallet's start date | Off | A first sync reads the files from that day on |
| Padding of the PIR calls | `pow2` | The count each PIR call is padded to with dummy requests |

Every setting: [docs/configuration.md](docs/configuration.md).

## UmbraDB server configuration

The UmbraDB server the app reads from needs these modules in its configuration:

| Module | Needed for |
|---|---|
| `mod-shielded` | Shielded tokens |
| `mod-dust` | Dust, and so the fee of any transfer |
| `core-ledger-parameters` | The ledger parameters |
| `mod-unshielded` | Unshielded tokens; optional |

A part whose module the server lacks shows as not served, and the rest still syncs.
[docs/server.md](docs/server.md) lists the routes and topics the app uses, and UmbraDB's
[reaching-a-server.md](https://github.com/midnightntwrk/umbradb/blob/main/docs/private-sync/reaching-a-server.md) says
how to run a server.

## How the privacy works

The wallet downloads the same public files as every wallet, finds its own coins on the device, and reads their records
through PIR calls: encrypted requests the server cannot read, padded with dummies.

- **The server learns** the address and times of the requests, the heights read, how much of each file the wallet
  already held, and the padded count of each PIR call.
- **The server does not learn** the wallet's keys, its shielded and Dust addresses, which coins are the wallet's, its
  shielded and Dust balances, or whom it pays.
- **Unshielded tokens are not read privately**: reading them names the wallet's unshielded address to the server, until
  the switch of the Wallet screen's Unshielded tokens section turns that off.

Each kind of request and what it reveals: [docs/privacy.md](docs/privacy.md).

## Sending

Send takes a token, an address and an amount. The review shows the coins the transfer spends, the change and the
proofs it takes on this device. Send now then builds the transfer with its fee in Dust, checks its root against the
node, proves it on the device, asks the node's verdict and submits it. The first transfer downloads the proving
material once: 12 public files, 29.9 MB. Each step, an unshielded transfer, and what leaves the device:
[docs/sending.md](docs/sending.md).

## dApps

Config's last section lists the dApp addresses added there, and a tap opens one in a modal over the app. The page
finds the wallet in `window.midnight`, as the DApp Connector API 4.1.0 describes it. The user approves the connection
and each transaction in the app, and a dApp's circuits are proved on the device. The methods, the limits and what ends
a session: [docs/dapps.md](docs/dapps.md).

## How it is built

A Swift package of three libraries and a command-line tool, and a SwiftUI app on them: `PsClient` (the bindings of the
Rust library of
[universal-gpu-reinspire-client](https://github.com/midnight-experiments/universal-gpu-reinspire-client)),
`UmbraClient` (UmbraDB's private-sync client library in Swift), `UmbraWallet` (the wallet, ported from the
[web wallet](https://github.com/midnight-experiments/umbra-web-client)) and `umbra-sync` (one sync on the Mac, written
as JSON). [docs/library.md](docs/library.md) describes each part and where its files are.

## Benchmarks

On an Apple M4 Max and its simulators; no figure is from a phone.

| | |
|---|---|
| A first sync of a Preprod test wallet | 25 requests, 5 PIR calls, 5.71 MB down |
| The scan of the commitments file | 0.70 µs an entry with Metal, 12.44 µs on 8 CPU threads |
| A transfer's 4 proofs, with 8 threads | 3.03 s |

Every figure, with its date and device: [docs/measured.md](docs/measured.md).

## Tests

```sh
swift test              # the package's tests, on the Mac
scripts/test.sh         # the same on a simulator
scripts/ui-test.sh      # the app's UI tests, against stand-ins on 127.0.0.1
```

Scripts also compare the wallet with the web wallet against a real UmbraDB server.
[docs/tests.md](docs/tests.md) lists each kind of test, its command, what it needs, and the stand-ins.

## Known issues

- **Experimental**: tested on Preprod only, not audited, and not measured on a phone since sending was added.
- **The hidden words field empties itself** when the words are typed in two goes; pasting is not affected.
- **Deleting the app leaves the wallet's key in the Keychain**; Logout deletes it.

The full list: [docs/known-issues.md](docs/known-issues.md).

## Related repositories

| Repository | What it holds |
|---|---|
| [umbradb](https://github.com/midnightntwrk/umbradb) | The server, its private-sync documents and its test vectors |
| [universal-gpu-reinspire-client](https://github.com/midnight-experiments/universal-gpu-reinspire-client) | The Rust library this app links |
| [umbra-web-client](https://github.com/midnight-experiments/umbra-web-client) | The web wallet, which this app ports |
| [umbra-android-client](https://github.com/midnight-experiments/umbra-android-client) | The Android wallet |
| [ios-shielded-umbra-sync](https://github.com/midnight-experiments/ios-shielded-umbra-sync) | The earlier iOS app |

## Licence

Licensed under either of Apache License, Version 2.0 ([`LICENSE-APACHE`](LICENSE-APACHE)) or MIT license
([`LICENSE-MIT`](LICENSE-MIT)) at your option.

Two parts are derived from Apache-2.0 work and are licensed under Apache-2.0 only: `Sources/UmbraClient/` (a port of
UmbraDB's private-sync client) and the two files of `Sources/UmbraWallet/Metal/`. [`NOTICE`](NOTICE) names them and
what else the repository holds or links of others.

Unless you explicitly state otherwise, any contribution intentionally submitted for inclusion in this work by you, as
defined in the Apache-2.0 license, shall be dual licensed as above, without any additional terms or conditions.
