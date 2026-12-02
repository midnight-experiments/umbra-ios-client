# Screens

Every screenshot in the repository, with what it shows.

**`docs/wallet.png`**, the README's opening image: the Wallet screen of the Preprod test wallet A after its first
sync from the public Preprod server (the app's default), at height 3,674,874, on the "iPhone Air" simulator (iOS
26.3.1), Debug build, 2026-12-02. It was taken once by hand, with `xcrun simctl io <simulator> screenshot` after the
first sync had ended, and is kept as it is: no script takes it again. The wallet's balances and coins are public chain
data.

**`docs/app/`**: the "iPhone 17" simulator (iOS 26.3), 2026-12-01, unless the list below says otherwise.

- 05 to 15 and 26: the fixture wallet (made-up coins, Debug build), taken by `scripts/ui-test.sh tour`.
- 08 and 39 to 42: by the status's UI tests (39 and 40 the fixture wallet's; 41 and 42 the public test phrase's
  through the stand-in server). 34 and 35: the public test phrase's first sync, held and failed by UI tests. 43 and 54:
  by UI tests through the stand-in server.
- 44 to 49: by the sending UI tests on the "iPhone Air" simulator: the transfer fixture's made-up chain and the
  stand-in node. 52 and 53: by `testAddressBook` on the "iPhone Air" simulator, 2026-12-02.
- 50 and 51: 2026-12-02, the public test phrase typed, taken with `xcrun simctl io … screenshot` while a UI test held
  the screen (XCUITest's own screenshots leave a secure field's content and its keyboard out).
- The others: by hand, Release build, test wallet A against a local Preprod server; 04's words are those of a wallet
  made for the screenshot and thrown away; 20 to 25 are test wallet B's; 31 to 33 are from the public Preprod servers.
- Older layouts: 04, 19 to 22, 24, 25 and 27 to 33 show Receive and Send as two buttons above the tab bar, where the
  tab bar now holds them; 18 is from before sending was built ("Sending is not built in this version"); 31 shows a
  choice of Preprod servers and a proof server that Config no longer has.

| | | |
|---|---|---|
| <img src="app/01-first-screen.png" width="230" alt="The first screen: Create new wallet, Restore wallet, the server's line"> | <img src="app/02-restore.png" width="230" alt="Restore: the field, OK, Back, Paste"> | <img src="app/03-invalid-phrase.png" width="230" alt="A phrase whose checksum fails: refused, nothing derived"> |
| 01 The first screen: Create new wallet, Restore wallet, the server's line | 02 Restore: the field, OK, Back, Paste | 03 A phrase whose checksum fails: refused, nothing derived |
| <img src="app/04-new-words-thrown-away.png" width="230" alt="A new wallet's 24 words, shown once"> | <img src="app/05-wallet.png" width="230" alt="The Wallet screen: the Dust total and one row a token"> | <img src="app/06-token-coins.png" width="230" alt="A token's coins, and a coin's position, path and commitment"> |
| 04 A new wallet's 24 words, shown once | 05 The Wallet screen: the Dust total and one row a token; Receive and Send in the tab bar | 06 A token's coins, and a coin's position, path and commitment |
| <img src="app/07-dust-chains.png" width="230" alt="The Dust chains"> | <img src="app/08-status.png" width="230" alt="The status's popover"> | <img src="app/09-details.png" width="230" alt="Details at the start: every section folded"> |
| 07 The Dust chains | 08 The status's popover: its rows, then Incremental Sync, Full Sync and Details | 09 Details at the start: every section folded, the last full sync and the last incremental one at the top |
| <img src="app/10-details-total.png" width="230" alt="Details: the last full sync phase by phase, its total"> | <img src="app/11-details-requests.png" width="230" alt="Details: the requests the server received"> | <img src="app/12-details-scan-parameters.png" width="230" alt="Details: the scan measured, the ledger parameters"> |
| 10 Details: the last full sync open, phase by phase, its total and its log | 11 Details: the requests the server received, and what the server sees | 12 Details: the scan measured, the ledger parameters |
| <img src="app/13-config.png" width="230" alt="Config: the UmbraDB server, the Midnight Node RPC and the proving material"> | <img src="app/14-config-sync.png" width="230" alt="Config: the network, the start date, the scan, the padding"> | <img src="app/15-config-wallet.png" width="230" alt="Config: Save Changes and Sync, Restore Default Settings, this wallet, Logout"> |
| 13 Config: the UmbraDB server and the Midnight Node RPC, each with Test, and the proving material | 14 Config: the network, the start date, the scan, the padding | 15 Config: Save Changes and Sync and Restore Default Settings on two rows; this wallet, Logout and what it stops |
| <img src="app/16-receive.png" width="230" alt="Receive: the addresses with Copy"> | <img src="app/17-send-form.png" width="230" alt="Send: the form refusing more than can be sent"> | <img src="app/18-send-review.png" width="230" alt="Send's review before sending was built"> |
| 16 Receive: the addresses with Copy | 17 Send: the form refusing more than can be sent | 18 Send's review, its coin and change, from before sending was built |
| <img src="app/19-second-launch.png" width="230" alt="The second launch's incremental sync in Details"> | <img src="app/20-following-status.png" width="230" alt="Following: the status, a following sync"> | <img src="app/21-websocket-card.png" width="230" alt="The WebSocket card"> |
| 19 The second launch's incremental sync in Details | 20 Test wallet B following: the status, a following sync | 21 The WebSocket card: connected, a sync every 5 blocks |
| <img src="app/22-websocket-frames.png" width="230" alt="The card's last 4 frames"> | <img src="app/23-websocket-sheet.png" width="230" alt="The sheet of every frame"> | <img src="app/24-websocket-stopped.png" width="230" alt="Stop WebSocket: stopped, Resync"> |
| 22 The card's last 4 frames, applied | 23 The sheet of every frame | 24 Stop WebSocket: stopped, Resync |
| <img src="app/25-syncs-after-return.png" width="230" alt="Back from the background: a sync, then the socket"> | <img src="app/26-pending-banner-fixture.png" width="230" alt="The banner of a coin seen and not read yet"> | <img src="app/27-details-first-sync-metal.png" width="230" alt="Details: a first sync scanned on Metal"> |
| 25 Back from the background: a sync, then the socket | 26 The banner of a coin seen and not read yet, due in 3 blocks (the fixture's made-up following) | 27 Details: a first sync scanned on Metal, 544 ms, the scan 71 ms |
| <img src="app/28-details-scan-metal.png" width="230" alt="Details: the last scan on Metal, its kernels compiled and checked"> | <img src="app/29-details-scan-measured.png" width="230" alt="Details: the scan measured on Metal and on the CPU"> | <img src="app/30-config-scan.png" width="230" alt="Config: the scan, Metal or the CPU"> |
| 28 Details: the last scan on Metal, its kernels compiled at the first launch and checked | 29 Details: the scan measured on Metal and on the CPU's threads, the same matches | 30 Config: the scan of the commitments file, Metal or the CPU |
| <img src="app/31-config-preprod-servers.png" width="230" alt="Config in an earlier layout: the public servers' Tests pass"> | <img src="app/32-details-first-sync-public.png" width="230" alt="Details: the first sync from the public server"> | <img src="app/33-following-public-wss.png" width="230" alt="Details: a following sync from the public server over wss"> |
| 31 Config in an earlier layout: the Tests of the public server and node pass | 32 Details: the first sync from the public server, 7.60 s, 24 requests | 33 Details: a following sync from the public server, the WebSocket at `wss://` |
| <img src="app/34-first-sync-progress.png" width="230" alt="A first sync held: Syncing, the bar, the phase under way"> | <img src="app/35-first-sync-failed.png" width="230" alt="A first sync that failed: its reason and Try again"> | <img src="app/36-logout-confirmation.png" width="230" alt="Logout's confirmation"> |
| 34 A first sync held at the Dust files: "Syncing", the bar at half, the phase under way | 35 A first sync whose Dust requests failed: its reason and Try again | 36 Logout's confirmation: the key and what was synced are deleted; the words open the wallet again |
| <img src="app/37-details-earlier-syncs.png" width="230" alt="Details: the last 4 earlier syncs"> | <img src="app/38-details-all-syncs.png" width="230" alt="The sheet of every earlier sync"> | <img src="app/39-status-largest-text.png" width="230" alt="The status's popover at the largest text size"> |
| 37 Details: the last 4 earlier syncs, newest first, and "See all 5 syncs" | 38 The sheet of every earlier sync | 39 The status's popover at the largest accessibility text size: each value under its name |
| <img src="app/40-status-largest-text-end.png" width="230" alt="The same popover scrolled to its end"> | <img src="app/41-status-during-a-sync.png" width="230" alt="The popover during a held sync"> | <img src="app/42-status-problem.png" width="230" alt="The popover after a sync failed"> |
| 40 The same, scrolled to its end: the three buttons a row wide | 41 During a sync held by the stand-in: the step under way, both sync buttons disabled | 42 After a sync whose Dust requests were closed: the problem's message |
| <img src="app/43-details-after-relaunch.png" width="230" alt="Details at a launch: the saved reports"> | <img src="app/44-send-review.png" width="230" alt="Send's review on the transfer fixture"> | <img src="app/45-send-proving.png" width="230" alt="Send now under way: Prove running"> |
| 43 Details at a launch while its own sync is held: the last full and incremental syncs from the saved reports | 44 Send's review on the transfer fixture: the coins, the 5 proofs it takes on this device, the proving material missing and its download | 45 Send now under way: Build and the root against the node done, Prove running, Cancel |
| <img src="app/46-send-accepted.png" width="230" alt="Accepted: finalized in block 1,001"> | <img src="app/47-wallet-sent-not-seen.png" width="230" alt="The coins spent shown sent, not seen yet"> | <img src="app/48-details-transfers-sent.png" width="230" alt="Details: Transfers sent"> |
| 46 Accepted, finalized in block 1,001 (the stand-in node), each step with its time, the transaction's hash | 47 The Wallet screen after it: the coins spent "sent, not seen yet" until a sync sees them spent | 48 Details, Transfers sent: the token and amount, the recipient, the fee, the height, the coins and the change, the hash |
| <img src="app/49-send-cancelling.png" width="230" alt="Cancel during the proofs"> | <img src="app/50-restore-words-hidden.png" width="230" alt="Restore: the public test phrase hidden as dots"> | <img src="app/51-restore-words-shown.png" width="230" alt="Restore: the same phrase shown"> |
| 49 Cancel during the proofs: a proof cannot be stopped, so it is still ending; nothing is submitted | 50 Restore wallet, the public test phrase typed: the words hidden as dots, the eye at the field's corner, nothing offered above the keyboard | 51 The eye tapped: the same words shown, the eye crossed out |
| <img src="app/52-send-address-book.png" width="230" alt="Send: the address book's button"> | <img src="app/53-send-address-book-list.png" width="230" alt="The address book's entries"> | <img src="app/54-logout-during-sync.png" width="230" alt="Logout's confirmation while a sync is held"> |
| 52 Send: the address book's button beside the field "To (a shielded address)" | 53 The address book: each entry's name and its address shortened; a choice puts the whole address in the field | 54 Logout's confirmation while an Incremental Sync is held: "Syncing stops now, with no server waited for" |
