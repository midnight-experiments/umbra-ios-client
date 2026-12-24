# Tests

How each kind of test is run, the stand-in servers they use, how a test wallet's words are passed, and the app's UI
tests. The figures the tests gave are in [measured.md](measured.md).

## Kinds of test

| Kind | Command | Needs |
|---|---|---|
| `UmbraClient` over UmbraDB's client vectors, and the bindings' test when `Frameworks/` is built | `scripts/test-client.sh` | A Mac; nothing built first |
| The package's tests on the Mac | `swift test`, or `swift test --filter <class>` | `Frameworks/` (`scripts/build-library.sh`) |
| Every test of the package on a simulator, with the IPIR+SP round trip against the Rust repository's test server (port 8787, `PORT`) | `scripts/test.sh` | The Rust repository beside this one (or `RUST_CLIENT`); `SIMULATOR`, default "iPhone 17" |
| Tests against a real server | `SyncLiveTests`, `FollowLiveTests`, `MetalScanLiveTests`, below | An UmbraDB server; a test wallet's words for two of them |
| `umbra-sync` against the web wallet | `scripts/compare-web-wallet.sh`, `compare-transfer.sh`, `compare-node.sh`, `failure-cases.sh` | Node 18 or later, a clone of the web wallet, a server |
| The proving material and the prover | `scripts/test-material.sh`, `scripts/app-proofs.sh`, `scripts/prove-transfer.mts` | The 12 files of the material; a proof server and a native ledger verifier for the last |
| The app's UI tests | `scripts/ui-test.sh tests`, `scripts/ui-test.sh tour` | A booted simulator, `Frameworks/`, XcodeGen, Node 18 or later, an UmbraDB server behind the stand-in |

The package's tests on the Mac, by class (each runs with `swift test --filter`):

- `UmbraClientTests`: one file a folder of UmbraDB's client vectors (`vendor/umbradb/test/private-sync/vectors/`, or
  the folder `UMBRADB_VECTORS` names).
- `ShieldedTests`, `PaddingTests`, `PirTests`, `DustTests`: the web wallet's tests ported case for case;
  `DustCommitmentPathHashTests`, `SpendFileTests`: the vectors that need the ledger's functions.
- `FileCheckTests`, `ModuleClientTests`, `StoredDataTests`, `ReportsTests`, `SyncProgressTests`, `CancelTests`: the
  requests, the files' checks, the stores and the journal a failed sync rolls back, the reports, cancelling.
- `RouteNamesTests`: every route of both sync modules, the ledger parameters' route and the topics as sent, compared
  with written-out text (`/shielded/…`, `/dust/…`, `/chain/parameters`, `shielded.generations`, `dust.generations`);
  the modules' names kept as their identity in a file's `etag`; a message under a module's name applied to nothing; and
  state saved by the wallet before the areas (`Fixtures/state-before-route-names.json`) taken up and updated.
- `UnshieldedTests`: the web wallet's tests of its unshielded part (`test/unshielded.test.ts`), ported, against a
  stand-in of `mod-unshielded` (`StandInUnshielded.swift`): the pages of `outputs` and `changes`, a row given twice, a
  malformed answer, a cursor that repeats and `since-above-height` leaving the rows as they were, the address and the
  cursor absent from a report, the rows saved and loaded, a `404` as not served, the subscription and its
  acknowledgement, a frame in step, out of step and unreadable, the topic refused, the socket down, and a wallet from a
  Zswap seed. The routes and the topic are compared with written-out text. Beyond the web wallet's: a read refused
  whole when its pages are of more than one height or its rows contradict each other or the rows held (a spend added
  is taken); an integer out of range; a server's error text cut of the address and the cursor; a frame that cannot be
  placed (no hash, no list of messages, no height, two messages for the address) or does not fit the rows held, each
  answered by a read; frames waiting for a read under way; a read that began before a reconnect leaving the next one
  due; the address subscription sent once a sync finds the module served; a sync that notes a module the server
  dropped as not served; and the block time and the flag a dApp's fee counts read from `changes` above the lowest
  counted row that lacks one (`outputs` at height 0), only those fields taken, and a read that failed keeping nothing
  (spec 00105, Decisions 10 and 11).
- `FollowTests`, `TopicTests`: the following of new heights, against a stand-in module whose files grow with UmbraDB's
  fixture chain (the web wallet's own test of its follower, ported).
- `MetalScanTests`: the Metal scan's matches against the CPU scan's, on UmbraDB's scan vectors and on made-up files of
  16,384 and 70,000 entries (with `UMBRA_SCAN_LARGE=1`, 1,000,000 and 2,000,000), and each fallback.
- `TransferTests`, `SentTransferTests`, `AddressBookTests`, `NodeTests`, `ProverTests`, `MaterialStoreTests`: the
  transfer against the web wallet's answers for a synthetic chain of made-up keys, the records of transfers sent, the
  address book, the node's client against the web wallet's answers on recorded Preprod metadata, the prover's requests,
  the material's store.
- `BusyTests`: a PIR call refused `503 server-busy`, against the stand-in server of `PathsWorld.swift`: the same bytes
  sent again at the same height until answered; one never answered ended after 11 refusals with one error that names it,
  the other half's result kept; the wait, `Retry-After` and up to as much again at random, ended by a cancel. `503
  height-busy`: the sync moved to the latest height.
- `SpendSyncTests`: every coin a draft uses synced before it (spec 00105, Decision 8), the web wallet's
  `test/spend-sync.test.ts` ported, against a stand-in server whose `paths`, `generation-paths`, `first-coins` and
  `commitments` answer real records (`PathsWorld.swift`: the trees built with the Rust library's tree hash, a plain PIR
  client in place of `PsClient`): a coin whose group did not fit a sync's one call, taken by the coin choice and synced
  before the draft; 33 groups missing, read in two calls of the one sync before the draft; a Dust chain whose generation
  path a sync left for later, synced and paying; a chain whose Night record following rewrote, synced before a dApp's
  fee; a server that keeps failing, refused after 3 syncs with the coin and the failure named (a dApp's page told how
  many, not which); a coin whose group's answer failed its check (its root), read again within the bound; a chain found
  and not checked yet, synced and paying; a dApp's transaction whose own Dust pays its whole fee
  (`Fixtures/dapp-carried.json`), drafted with no sync though a chain is not synced, where the counter's deploy waits
  for the sync; 34 chains found and not checked, their first-coin records read in two calls of the one sync; a Dust
  half whose first private read failed, synced before the draft; the shielded table read as in any
  sync when only the Dust needs its paths; a Dust module the server stops serving, refused and named; a coin found by
  the shielded half's read again after the target moved (spec 00105, B3), synced before the draft; a dApp's deploy whose
  carried Dust covers its fee only at the prices the syncs read (Preprod's, then Preview's, from the parameters vector,
  `Fixtures/dapp-allowance.json`), drafted though the syncs for a path all fail. The stand-in's plain PIR client refuses
  an answer decoded with another request's state.
- `DappAllowanceTests`: a dApp's Dust registration whose allowance lets this wallet's NIGHT pay its fee (spec 00105,
  Decisions 10 and 11; `Fixtures/dapp-allowance.json`): the rows the library is given; the draft with no chain, the
  seal and the check with the rows the draft counted; the refusals in the web wallet's words (a row a second later,
  generating, missing, without a block time or the flag, another key's registration); which rows the draft counts; the
  rows it counts read before it from a stand-in of `mod-unshielded` where they lack a field, and once more after a
  refusal above what they generated (a draft again only when they changed); a read that failed, in the web wallet's
  words; the connector's second pricing after the syncs, and one bound of 3 syncs over both drafts; and a deploy that
  takes longer to dismiss than the chain allows, refused at the draft in the library's words (Decision 13).

```sh
swift test --filter MetalScanTests
UMBRA_SCAN_LARGE=1 swift test -c release -Xswiftc -enable-testing --filter MetalScanTests
UMBRA_SYNC_SERVER=http://127.0.0.1:10540 swift test --filter SyncLiveTests            # PSS_MNEMONIC_A or _B set
UMBRA_SCAN_SERVER=http://127.0.0.1:10540 swift test --filter MetalScanLiveTests       # PSS_MNEMONIC_A or _B set
UMBRA_FOLLOW_SERVER=http://127.0.0.1:10540 swift test --filter FollowLiveTests
```

## Comparisons with the web wallet

Each script syncs through `scripts/stand-in-server.mjs --pin`, so both wallets read one height, and compares field by
field. The mnemonic is in the variable `NAME` names, set by the caller; nothing prints it. The web wallet's clone is
only read. The stand-in serves the routes by area, so the clone is one that asks them by area too, and the server one
that serves them (UmbraDB `07fe2633` or later).

```sh
NAME=PSS_MNEMONIC_A PADDING=pow2 OUT=<folder> PORT=<free port above 10000> WEB_WALLET=<web wallet clone> \
  SERVER=http://127.0.0.1:10540 scripts/compare-web-wallet.sh
NAME=PSS_MNEMONIC_A TO=<a shielded address> OUT=<folder> PORT=<free port above 10000> WEB_WALLET=<web wallet clone> \
  SERVER=http://127.0.0.1:10540 scripts/compare-transfer.sh
OUT=<folder> PORT=<free port> UNREACHABLE=<another free port> WEB_WALLET=<web wallet clone> scripts/compare-node.sh
```

- `compare-web-wallet.sh`: the readings (every coin, the balances, the Dust chains and their value at two times) and
  the requests phase by phase (`compare-web-wallet.mjs`).
- `compare-transfer.sh`: one wallet's transfers drafted by `umbra-sync --draft auto` and by the web wallet's own code
  at one height and time (`compare-transfer.mjs`). Nothing is proved or sent; of each unproved transaction only its
  length is written.
- `compare-node.sh`: the node's client in Swift against the web wallet's, over real sockets to
  `scripts/stand-in-node.mjs`; with `PREPROD=wss://preprod-rpc.zkdojo.com SERVER=<server>`, both also read the public
  node (its genesis, its Zswap root, the extrinsic). Nothing is validated or submitted on the public node.
- `failure-cases.sh`: a stored wallet synced while the stand-in answers another genesis, `412`, a height out of the
  window, closed connections or the Dust routes gone; the reason reported and both halves unchanged. It was written
  before the reads by height and has not been brought to them.
- `transfer-web-wallet.mts` and `node-web-wallet.mts` write `TransferTests`' and `NodeTests`' fixtures again from the
  web wallet's code (the first also makes the fee cases of `Fixtures/fee-cases.json`, the shared table of the Dust
  coin choice, from the made-up wallet's own chains, and fails unless the web wallet's outcome is the table's);
  `dapp-carried-web-wallet.mts` writes `Fixtures/dapp-carried.json`, the example counter's deploy carrying the whole value
  of one of those chains toward its fee (mock-proved), with the web wallet's draft of each fee, for `SentTransferTests`
  and the stand-in dApp; `dapp-allowance-web-wallet.mts` writes `Fixtures/dapp-allowance.json`, the counter's deploy
  with a Dust registration of the made-up wallet's NIGHT (and of another key's), and carrying Dust worth its fee at
  Preview's prices and not at Preprod's, with the web wallet's draft, seal, check and refusals of each, for
  `DappAllowanceTests` and `SpendSyncTests`; `prove-transfer.mts` has a proof server prove the made-up wallet's transactions `TransferTests`
  wrote and a native ledger verifier judge them, with copies of one byte changed.

## The prover

```sh
MATERIAL=<folder of the 12 files> OUT=<folder> scripts/test-material.sh
SIMULATOR=<UDID> OUT=<folder> scripts/app-proofs.sh fetch
```

`test-material.sh` serves the material from `scripts/stand-in-material.mjs` and runs `MaterialStoreLiveTests` (a full
download, a second launch that asks nothing, a file missing, cut short, shorter, with another hash) and
`ProverLiveTests` (the two test transactions proved on the Mac, written for a verifier). `app-proofs.sh` reads out what
the app proved from Details, Prover.

## The stand-ins

All listen on `127.0.0.1` only, on a free port above 10000, and send nothing anywhere but where their header says.

| Stand-in | What it does |
|---|---|
| `scripts/stand-in-server.mjs` | An UmbraDB server in front of a real one (`--upstream`): it forwards and records every request; `--pin` answers every file and manifest as of one height; `--topics` relays the topics' WebSocket, `--made-up-frames` sends made-up frames between the server's (the same frame, text that is not JSON, another topic, an unknown type, a gap); `--control` lets a running test mark the log, hold a request, close a module's requests, answer a module's routes `404` and refuse its topic as a server without the module does, send a frame of its own down the topics' sockets, count requests, cut the WebSocket. The unshielded routes are forwarded as they are and the topic `unshielded.changes` relayed |
| `scripts/stand-in-node.mjs` | A Midnight node, JSON-RPC over a WebSocket: recorded metadata, made-up blocks and roots; the address's path chooses how a validation and a submission are answered (accepted, refused, invalid, dropped, usurped, retracted, no finality, closed); it keeps the transactions it is sent for a verifier |
| `scripts/stand-in-material.mjs` | The proving material's source: the files of a folder under the data provider's names; the path chooses a file missing, cut short, shorter, with one byte changed, or sent slowly |

`scripts/compare-app-requests.mjs` compares the app's requests, as a stand-in recorded them, with an `umbra-sync`
reading: the same routes, and each PIR call's padded count and bytes.

## A test wallet's words

The two Preprod test wallets' words are in the environment variables `PSS_MNEMONIC_A` and `PSS_MNEMONIC_B`, set from a
file outside the repository.

- **The Mac's tools and tests** read the variable: `umbra-sync` (`--env`), `SyncLiveTests` and `MetalScanLiveTests`,
  and the comparison scripts (the variable `NAME` names). None prints or writes the words.
- **The app** gets them only through the simulator's pasteboard: `xcrun simctl pbcopy` fed from the variable by a shell
  builtin, with Simulator.app not running (it copies the simulator's pasteboard to the Mac's), then Paste on the Restore
  screen. The app empties the pasteboard once it has pasted.

  ```sh
  sh -c 'printf %s "$PSS_MNEMONIC_A" | xcrun simctl pbcopy booted'
  ```

- **Never** in a file, on a command line, in a launch argument, in an environment variable the app reads, or in a
  screenshot. No UI test types them, since XCUITest records the text a test types: the UI tests type only public
  phrases (the BIP-39 test phrase of zero entropy, a phrase whose checksum fails, a made-up Zswap seed) or open the
  fixture wallet.

## The UI tests

```sh
SIMULATOR=<UDID of a booted simulator> scripts/ui-test.sh tests
SIMULATOR=<UDID of a booted simulator> scripts/ui-test.sh tour
```

`App/UmbraWalletAppUITests/` holds 62 `test…()` functions: 61 UI tests in `UmbraWalletAppUITests`, which
`ui-test.sh tests` runs, and the screen tour `testTourFixture`, which `ui-test.sh tour` runs (a screenshot of each
screen of the fixture wallet, into `OUT/shots/`). `tests` builds the app and its tests once (`build-for-testing`),
starts the stand-in server in front of `UPSTREAM` (default `http://127.0.0.1:10540`) with its topics, made-up frames
and control routes, and runs them. No test syncs from the public servers: a test that opens a live wallet first types
the stand-in's address in Config. The environment:

| Variable | What it does |
|---|---|
| `SIMULATOR` | The booted simulator's UDID (required) |
| `UPSTREAM` | The UmbraDB server behind the stand-in: UmbraDB `07fe2633` or later (the routes and topics by area), on Preprod, at the chain's tip |
| `OUT` | Where the result bundle, the stand-ins' records, the screenshots and the checks go (default `results/ui-tests`) |
| `ONLY_TEST` | One test, by name |
| `NODE` | The node `testAddressTests` reaches with Config's Test; set it to a node that answers, such as `wss://preprod-rpc.zkdojo.com` |
| `MATERIAL` | A folder holding the proving material: the prover's tests download it from `stand-in-material.mjs` (without it they are skipped) |
| `MATERIAL_PUBLIC=1` | The one test that downloads the material from Midnight's data provider runs too |
| `SEND=1` | The sending tests' stand-in node, for the transfer fixture's made-up chain (without it they are skipped) |
| `TEXT_SIZE` | A content size category the sending and address book tests run the app at, as `UICTContentSizeCategoryAccessibilityL` |

Debug builds only (a Release build has none of them): `-UmbraUITestFixture` opens the **fixture wallet**, the keys of
the public BIP-39 test phrase with made-up coins, chains and a sync report, sending no request (a token's rows and the
Send form need coins, and the test wallets' words may not be typed by a test); `-UmbraUITestTransferFixture` opens a
wallet holding the last sync of the transfer fixture's made-up chain (network `local-test`); `-UmbraUITestReset` deletes
the Keychain entry, the configuration and the stored data at launch; `-UmbraMetalTest no-device|check-fails` takes the
Metal device away or fails the known scan; `-UmbraUITestDot`, `-UmbraUITestBeat` and `-UmbraUITestHeight` set the
status's dot, its beat and its height for screenshots.

| Test | What it checks |
|---|---|
| `testCreateNewWallet` | Create new wallet shows 24 words, the wallet syncs, "I saved them" hides them, Logout brings the first screen back |
| `testRestoreWallet` | Restore's field and Back; a phrase whose checksum fails refused with the field emptied and nothing opened; an empty field; the public test phrase opened and synced, its spent coin shown, its shielded address equal to `umbra-sync`'s |
| `testRestoreWordsHidden` | The fixture wallet and the public test phrase: the words hidden at each opening (a secure field, its value dots); the field one line high while hidden, empty and holding the phrase; shown, growing with the words up to its cap, then scrolling; OK, Back and Paste under the field at each height; the eye showing and hiding with the text kept; Back emptying the field; a paste while hidden staying hidden and equal to the phrase once shown; OK from the hidden state opening the wallet; no Passwords offer and no alert after OK; at the default, `AccessibilityL` and `AccessibilityXXXL` text sizes |
| `testEachScreen` | The fixture wallet: the Dust total, the tokens, the status and its popover, Details (each section opened), Config's two addresses and their Tests, Receive's three addresses |
| `testDetailsFolded` | Every section of Details folded at launch; the last full sync, the last incremental one and the last update at the top; each opened and closed by a tap; after more syncs the last 4 earlier syncs and "See all 5 syncs"; a section left open stays open; all folded again after a wallet is opened and at a launch |
| `testFirstSyncProgress` | A first sync held at the commitments file and at the ledger parameters: "Syncing", the bar and the phase under way at each hold, then the balances |
| `testFirstSyncFailsThenTryAgain` | Every shielded and unshielded request closed: "The first sync failed", its reason, Try again; once the requests answer, Try again syncs |
| `testFirstSyncShieldedFailsWithTheUnshieldedRead` | Follow on, every shielded request closed and the unshielded read passing: the Wallet screen with the unshielded rows and the failure's reason, still shown once the socket has opened; a sync once the requests answer clears it and the shielded token shows |
| `testReceiveAndSendInTheTabBar` | Wallet, Details and Config with no wallet open; with one, Receive and Send too; each sheet opened from each screen, the screen kept and Receive and Send never selected; Logout takes the two away |
| `testUnshieldedSwitchAndRows` | The fixture wallet: the Unshielded tokens switch on from the first sync, a row a token type (NIGHT and one other), its outputs unspent, sent and not seen yet, and spent, an output's figures, the last read's time and height; Details' Unshielded outputs and Receive's text in each state; turned off, what turning it on tells the server and no row; on again, the rows |
| `testUnshieldedSwitchStaysAsSetUntilLogout` | The fixture wallet: on from the first sync, Save Changes and Sync with another server keeps it on, with the outputs read in Details; turned off, Restore Default Settings and another server keep it off, with Details saying they are not read; after Logout, a restore finds it on and reads them |
| `testUnshieldedStatesOfAServer` | The fixture wallet with the switch on (`-UmbraUITestFixtureUnshielded notServed`, `problem`, `alone`): a server without the unshielded module, a read that failed with the earlier outputs kept, and a server that serves the unshielded module alone, each with the other parts as they are (alone, the status shows the unshielded rows' height) |
| `testUnshieldedThroughTheStandIn` | The public test phrase through the stand-in, the switch on from the first sync: `/unshielded/outputs` and `/unshielded/changes` asked with the address as Bech32m text and the subscription sent; a return from the background subscribing again and reading the changes; a frame of the topic that cannot be read answered by a read of the changes; a failed read shown and cleared by the next one; a server without the module shown as not served; turned off, no request under `/unshielded/` and no subscription to `unshielded.changes` at a sync or at a return from the background, whose socket opens again |
| `testTokenRows` | A token's balance and counts, its coins, a coin's position, path and spend height, the Dust chains |
| `testSendForm` | Opening Send starts a sync, said on the sheet, and Review waits for it; each refusal of the form in the web wallet's words; an amount typed with a comma read with it as the decimal separator and shown with a dot; Max; the review's coins and change; Send now disabled while the proving material is missing |
| `testAddressBook` | The address book's button beside the address; its list of Wallet Alice, Wallet Bob and Wallet Charlie, each its name and its address shortened; a choice replacing the field's text, a second choice replacing the first, Close leaving it; the review reached with Bob's and with Charlie's address; no button on the transfer fixture (network `local-test`) |
| `testSendAccepted` | With `SEND` and `MATERIAL`: the review's estimate and the material downloaded from it; the coins' paths waiting (`-UmbraUITestPathsWait`), step Paths "1 sync for the paths …"; Send now's six steps each seen running and done; "Accepted: finalized in block 1,001" and the hash; the coins spent "sent, not seen yet"; the record in Transfers sent and over a launch; none after Full Sync or Logout |
| `testSendRefused` | The node takes the transaction, then reports it invalid: refused, no coin marked; then refused by the verdict: nothing submitted, no record |
| `testSendPathsSyncedByAHeldMessage` | The syncs for the paths all fail, but a message held during them makes what the transfer uses synced once applied (`-UmbraUITestPathsHeldMessage`): step Paths "3 syncs …" done, accepted, one submission (spec 00105, Decision 8) |
| `testSendPathsBoundCountsStepPathsSyncs` | Step Paths passes on its third sync (`-UmbraUITestPathsSyncs 3`) and the paths wait again before step Build (`-UmbraUITestPathsWaitAgain`): Build has no sync left of the bound of 3 and refuses "… (after 3 syncs for the paths)", nothing submitted, no record (spec 00105, Decision 8) |
| `testSendNodeDoesNotAnswer` | A node that answers nothing, a port where nothing listens, a node that never answers the submission |
| `testSendProofFails` | The room iOS reports below what a proof needs: the proof refused with the reason, nothing submitted |
| `testSendNeedsTheMaterial` | The material's source missing a file: the download stops naming it, Send now stays disabled; from the good source, enabled |
| `testSendCancelDuringProof` | Cancel while the proofs run: "still ending", cancelled, nothing submitted; the next transfer accepted and timed from that proof |
| `testSendExpiredRoot` | The verdict names an unknown root once: said, then a new sync, build and proofs, and accepted; two verdicts, one submission |
| `testOpeningSendSyncs` | Opening Send starts a sync at one height, said on the sheet while its manifest is held; no latest manifest; a failure on the sheet |
| `testAddressTests` | Config's two Tests against this Mac's server (`http://127.0.0.1:10540`) and the node `NODE` names, and against a port where nothing listens; the server's Test again through the stand-in, which counts what it was sent: `/chain/parameters`, `/shielded/manifest`, `/dust/manifest`, `/unshielded/outputs` with no address, and the subscription to `shielded.generations`, each once and nothing else; and once more with the stand-in answering `/unshielded/…` `404`: "no mod-unshielded", and the Test still passes |
| `testConfigAddresses` | Config starts from the public server and node; a server typed and saved kept over a launch; a configuration an earlier build saved loads with its server and settings |
| `testWebSocketCard` | The WebSocket card (connected, the heights, the last 4 frames), the sheet of every frame with what became of each, Stop WebSocket and Resync |
| `testPendingBannerWhileFollowing` | The fixture's made-up following with a delay of 5 blocks: "1 incoming coin", read privately "in 3 blocks", the popover "Yes, connected" |
| `testPendingBannerWithAReadDue` | The same following with a delay of 0: "reading its amount privately…" and no button; the wait passed with the coin unread, "its amount is not read yet. Sync now reads it." and the button |
| `testSaveAndSyncEachPadding` | Keeping synced data off: each padding chosen, Save Changes and Sync, a first sync each time with the policy in Details; a launch opens the wallet from the Keychain |
| `testStartDate` | A start date: the date map read at the first sync, fewer bytes; off, every file from its start |
| `testDefaults` | What Save Changes keeps over a launch, and Restore Default Settings bringing the defaults back |
| `testConfigButtons` | Save Changes and Save Changes and Sync above Restore Default Settings, each a row of its own; Logout |
| `testLogout` | The public test phrase synced from two servers; Logout asks first, then the first screen with no file of the wallet left; a launch opens no wallet and keeps the settings |
| `testLogoutDuringAHeldSync` | Logout during an Incremental Sync held 60 s: "Syncing stops now", the first screen within 5 s, no file of the wallet left, none after the request's release |
| `testLogoutWithTheServerDown` | Every request closed and the socket refused: Logout at once, the first screen within 5 s, no file left |
| `testReadWhereCoinsWereSpent` | The public phrase's spent coin: the height the nullifier table's PIR call reads; the read named apart in Details |
| `testZswapSeedWallet` | A made-up Zswap seed: a shielded-only wallet with no Dust key that never reads `mod-dust` |
| `testCopyButtons`, `testNewWordsCopy` | Each Copy of Receive, and a new wallet's words pasted back on Restore, equal to what was shown |
| `testUpdateOnReturnAfterAMinute` | Back within a minute: nothing read; after more than a minute an update with no manifest, mask or call, and a read of the unshielded changes since the height held |
| `testBackgroundDuringSync` | The background entered while a request is held: the wallet ends synced, and following again when it followed |
| `testSyncFailsWhileFollowing` | Every Dust request closed while following: the sync fails in Details, the wallet keeps what it showed and keeps following |
| `testNoRequestWithoutTheUser` | In step for a minute: no request; the socket cut: the server's height, every file's tail and the unshielded changes; back: the files and a read of the unshielded changes, then nothing; no manifest, mask or call, no sync |
| `testStatusPopover` | The popover's rows against the fixture; Incremental Sync and Full Sync from it; Details opened from it |
| `testStatusPopoverAtRest` | The popover at rest at the default and the largest text size on three screens, every row inside it, 340 points wide |
| `testStatusPopoverDuringASyncAndAProblem` | A held sync (both sync buttons disabled, the step under way), then a problem's message |
| `testSyncSectionsAfterARelaunch` | The last full and incremental syncs read from the saved reports at a launch, while its own sync waits |
| `testFullSyncKeepsTheKey` | Full Sync reads the commitments file again and follows again; a launch opens the wallet from the Keychain |
| `testMetalScanAndTheChoiceInConfig` | The first sync scanned on Metal and named in Details; both scans measured with the same matches; the CPU chosen in Config, kept at the next launch |
| `testMetalFallbacksOnTheScreen` | No Metal device, then a known scan with other matches: the CPU's scan, its reason in Details, the coin found |
| `testAScanInTheBackgroundIsTheCPUs` | A scan that comes while the app is in the background runs on the CPU; back in the foreground, on Metal |
| `testProveTheTestTransactions` | With `MATERIAL`: Prove disabled without the material, the 12 files downloaded, the two test transactions proved with their figures and hashes |
| `testAProofGoesOnInTheBackground` | With `MATERIAL`: one thread, Home pressed as the proofs start; both done |
| `testMaterialFromTheDataProvider` | Only with `MATERIAL_PUBLIC=1`: the material from `https://srs.midnight.network/`, then the test transactions proved with it |
