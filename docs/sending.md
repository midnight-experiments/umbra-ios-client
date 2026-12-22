# Sending and proving

A transfer step by step, an unshielded transfer, the proving material, and what leaves the device.

Send takes a shielded token, an address (typed, pasted or picked from the address book) and an amount (a dot or a
comma as its decimal separator). Opening Send starts a sync, and Review waits for it; the review shows the coins the
transfer spends, the change, the root it states, and the proofs it takes on this device. **Send now** then runs:

1. **Sync**, only when the last sync is more than 3 minutes old;
2. **Paths**, only when a coin or a Dust chain the transfer uses has no path at the last sync's height: up to 3 syncs
   for those paths, then a refusal that names what could not be synced;
3. **Build**: the coins and their Merkle paths, the payment and the change, the fee in Dust from the chains that can
   pay now, taken as midnight-wallet takes them (the smallest worth more than 0 first), as an unproved transaction;
4. **Root against the node**: the node's genesis is the wallet's, and its Zswap root at the last sync's block is the one
   the coins' paths lead to;
5. **Prove**, on the device: one proof a coin spent, one a new coin, one a Dust spend;
6. **Node's verdict**, asked without submitting;
7. **Submit**, followed into a block and to finality.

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
