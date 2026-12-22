// The wallet's model: one actor that owns the open wallet and takes the requests of the web wallet's `src/worker.ts`
// (open, configure, sync, history, measure the scan, view, follow, unfollow, close, forget) and an incremental update
// (`update`), one at a time in the order they came, and answers each with the state the screens draw; and Logout's,
// ahead of the line.
//
// Logout does not wait for what runs. In this order: the stores of the wallets opened since the last Logout are closed
// (`ClosableStorage`: from then on nothing of the wallet is read or written, whatever is still ending, and the close
// waits only for a write already under way); the following stops (its socket closes); every request that runs or waits
// in the line, and the follower's work, is cancelled (a sync's or an update's HTTP requests end at once, a wait on a
// `409` ends, the CPU scan stops after its piece, a Metal scan after its pass); the wallet goes; then everything
// Application Support holds for the wallet is deleted. A request that was waiting does nothing when its turn comes, and
// ends with `CancellationError`. The next request (a Restore of the same words, say) waits in the line for the cancelled
// ones to end, so it never runs beside them.
//
// The secret reaches it once, at open, and is not kept here: the keys stay in the Rust library behind the wallet's
// `WalletKeys`, and the Keychain holds the secret (`KeyStore`). A move to another server or other options
// (`configure`) reuses the keys the wallet holds. What a sync stores goes to Application Support (`FileStorage`), or to
// memory when the configuration keeps nothing.
//
// The scan: the model holds the app's one `MetalScan` (its kernels compiled once a launch) and gives each wallet it opens
// either that scan, which falls back to the CPU's cores, or the CPU's cores alone, as Config chooses.
//
// Sending (plan 00068, phase 5; unshielded transfers, spec 00099 Part 3): a transfer's steps that touch the wallet (its
// draft, the marks on the coins or unshielded outputs it spends, its record) run in the same line of requests
// (`inLine`), and so do the syncs for the paths of what a draft uses (`syncFor`, Decision 8 of spec 00105), of which
// the follower is told as of a sync; the rest (the proofs, the check, the node) is the Send sheet's (`TransferModel`).
//
// Following new heights: `follow` starts the wallet's `Follow` and its socket's loop on this actor, so the frames and
// the requests take the wallet in turn. A sync runs on its user's request. The follower's own work, an incremental update
// (the files' tails, the scan, a manifest to get back in step, the private read of what was found once the wallet's
// delay has passed), joins the line of requests. The follower is told of every sync, and holds the frames that arrive
// during it, during its own work, a return's update, the read of where coins were spent or the scan's measurement. After each frame the screens are told
// (`onChange`): the whole state when the wallet is idle, the socket's record alone while an operation runs on it (its
// view is not read then). `unfollow` stops at once, ahead of the line, as the web wallet's Stop WebSocket does.

import Foundation
import PsClient
import UmbraWallet

/// A request to the model: the web wallet's worker's, without the scan's ports (the scan's threads are the wallet's
/// own); a transfer's steps go through `inLine`. `scanner` is Config's choice: `metal` or `cpu`.
enum WalletRequest: Sendable {
    case open(server: String, secret: String, options: WalletOptions, persist: Bool, scanner: String)
    /// Moves the open wallet to another server or other options, with the keys it holds: no secret is given again.
    /// `sameStore`: over the store the open wallet uses (the Wallet screen's unshielded switch), so what it holds stays
    /// even when nothing is kept on the device; otherwise over a store of `persist`'s kind, as at an open.
    case configure(server: String, options: WalletOptions, persist: Bool, scanner: String, sameStore: Bool = false)
    case sync
    /// An incremental update (the return to the app after a minute away): the files' tails, the scan, and the private
    /// read of what it found once the wallet's delay has passed.
    case update
    case history
    case measureScan
    case view
    case follow
    case unfollow
    case close
    /// Drops everything synced for the open wallet, the wallet `walletId`: what it holds, and every store Application
    /// Support holds for it, from every server. The keys stay.
    case forget(walletId: String)
    /// Ahead of the line: cancels what runs and waits, closes the wallet and deletes everything Application Support holds
    /// for the wallet `walletId`, from every server, with nothing of the cancelled work written after it.
    case logout(walletId: String)
}

/// What the screens draw: the wallet's view, its reports, and what the model knows of it.
struct WalletState: Sendable {
    let view: WalletView
    let reports: [SyncReport]
    /// The last full sync's report and the last incremental sync's, kept apart from the 60 `reports` (they can be older
    /// than all of them) and saved with the wallet's data, so they show at a launch before any sync ends.
    let lastFull: SyncReport?
    let lastIncremental: SyncReport?
    /// The last incremental update, in memory only.
    let lastUpdate: SyncReport?
    let synced: Bool
    let scanner: String
    /// How the Metal scan was prepared at this launch, or why it is not used.
    let scanSetup: String?
    let scanMeasurements: [ScanMeasurement]
    /// Rises with every state the model makes: the screens keep the latest, whatever order they arrive in.
    let version: Int

    /// The same state with the following's status and the socket's record of a later moment.
    func with(following: FollowingStatus?, socket: SocketView?, version: Int) -> WalletState {
        WalletState(view: view.with(following: following, socket: socket), reports: reports, lastFull: lastFull, lastIncremental: lastIncremental,
                    lastUpdate: lastUpdate, synced: synced, scanner: scanner, scanSetup: scanSetup, scanMeasurements: scanMeasurements, version: version)
    }
}

/// An open wallet as the model drives it: the live `Wallet`, or the fixture of the UI tests (which does not follow).
protocol OpenWallet: AnyObject {
    func currentState(version: Int, scanSetup: String?) throws -> WalletState
    /// A sync; cancelled, it throws `CancellationError` and keeps no report.
    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async throws -> SyncReport
    /// An incremental update: the files' tails, the scan, the private read once due.
    func updateFiles() async
    func readSpends() async -> SyncReport
    func timeScan() async throws
    func forgetData() throws
    /// The same keys against another server, with other options or another scan.
    func moved(server: String, options: WalletOptions, storage: Storage, scanner: UmbraWallet.Scanner) throws -> OpenWallet

    // Sending.
    /// When the last sync that passed ended, milliseconds since 1970; nil before one.
    var syncedAt: Int64? { get }
    /// Whether the last sync read the ledger parameters a transfer's fee is priced with.
    var hasParameters: Bool { get }
    /// The time a transfer is dated at, milliseconds since 1970: now (the transfer fixture's own time in the UI tests).
    func transferNow() -> Int64
    /// What a draft would use that is not synced (Decision 8 of spec 00105): the coins of a shielded transfer of
    /// `request`, and the Dust; nil `request` for the Dust alone (a NIGHT transfer, a dApp's fee).
    func notSynced(_ request: TransferRequest?) -> [Unsynced]
    /// The syncs for the paths of what `notSynced` lists, at most `Wallet.pathSyncs` with the `after` already run for the
    /// same draft: how many ran in all; throws `NotSynced` when something is still not synced after them.
    func syncFor(_ request: TransferRequest?, after: Int) async throws -> Int
    /// The unproved transaction of a transfer of `request` from the last sync, at `now` (seconds since 1970).
    func draft(_ request: TransferRequest, now: UInt64) throws -> DraftedTransfer
    /// The unproved transaction of an unshielded transfer of `request` from the unshielded outputs last read, at `now`
    /// (seconds since 1970).
    func draftUnshielded(_ request: TransferRequest, now: UInt64) throws -> DraftedUnshieldedTransfer
    /// Marks the coins (by position), the unshielded outputs (by "intent hash/output number") and the Dust chains (by
    /// generation index) a transfer spends with its hash, or takes the marks off (`hash` nil).
    func markSent(_ hash: String?, positions: [Int], outputs: [String], chains: [Int]) throws
    /// Keeps a transfer's record (a new one, or one with the same hash replaced).
    func record(_ transfer: SentTransfer) throws

    // A dApp's transaction (spec 00099, Part 4).
    /// The Dust fee of a dApp's proven, unbound `transaction`, drafted from the last sync at `now` (seconds since 1970);
    /// throws a `ConnectorError`.
    func draftDappBalance(_ transaction: Data, now: UInt64) throws -> DraftedDappBalance
    /// The same before any sync for the paths (spec 00105, Decisions 6 and 8; `Wallet.draftDappBalanceBeforeSync`): nil
    /// when the fee takes a Dust chain while something is not synced; a fee the Dust the transaction carries pays whole
    /// takes none, and is drafted then.
    func draftDappBalanceBeforeSync(_ transaction: Data, now: UInt64) throws -> DraftedDappBalance?
    /// The NIGHT rows the draft of a dApp's `transaction` at `now` (seconds since 1970) counts toward a fee allowance,
    /// read where they lack their block time or flag, after a catch-up of the routes with `since` (spec 00105, Decisions
    /// 10 and 11; `Wallet.readNightRows`), without `catchUp` only compared with `since`; each read run through `hold`,
    /// which holds the follower's frames during it, applies them after and says whether the read covers what the socket
    /// brought meanwhile. Nil for a wallet that reads no unshielded rows.
    func readNightRows(_ transaction: Data, now: UInt64, since: [UnshieldedRow]?, catchUp: Bool,
                       hold: (_ read: () async -> Void) async -> Bool) async -> NightRowsRead?
}

extension Wallet: OpenWallet {
    func currentState(version: Int, scanSetup: String?) throws -> WalletState {
        WalletState(view: try view(), reports: reports, lastFull: lastFullSync, lastIncremental: lastIncrementalSync, lastUpdate: lastUpdate,
                    synced: synced,
                    scanner: scanner.name, scanSetup: scanSetup, scanMeasurements: scanMeasurements, version: version)
    }

    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async throws -> SyncReport { try await sync(progress: progress) }

    func updateFiles() async { await update(readFiles: true) }

    func readSpends() async -> SyncReport { await readSpendPlaces() }

    func timeScan() async throws { try await measureScan() }

    func forgetData() throws { try forget() }

    func moved(server: String, options: WalletOptions, storage: Storage, scanner: UmbraWallet.Scanner) throws -> OpenWallet {
        try Wallet.withKeys(server: server, keys: keys, options: options, storage: storage, scanner: scanner)
    }

    var hasParameters: Bool { parameters?["parameters"]?.string != nil }

    func transferNow() -> Int64 { currentMilliseconds() }
}

extension WalletView {
    /// The same view with the following's status and the socket's record replaced; every other field kept (the delay and
    /// the blocks left before a private read, the transfers sent among them).
    func with(following: FollowingStatus?, socket: SocketView?) -> WalletView {
        WalletView(walletId: walletId, server: server, network: network, addresses: addresses, genesis: genesis, shieldedHeight: shieldedHeight,
                   shieldedBlockTime: shieldedBlockTime, entries: entries, coins: coins, balances: balances, pending: pending, dust: dust,
                   parameters: parameters, prover: prover, node: node, feeReady: feeReady, tables: tables, held: held, padding: padding,
                   following: following, socket: socket, readDelay: readDelay, readIn: readIn, sent: sent, served: served,
                   unshielded: unshielded.map { $0.with(socket: socket) })
    }
}

extension UnshieldedView {
    /// The same view with the topic's state of a later moment of the socket; nothing else changes while the wallet's
    /// view is not read.
    func with(socket: SocketView?) -> UnshieldedView {
        guard let socket else { return self }
        return UnshieldedView(address: address, served: served, problem: problem, height: height, outputs: outputs, balances: balances,
                              topic: socket.unshieldedTopic, inStep: inStep, lastRead: lastRead)
    }
}

struct ModelError: Error, CustomStringConvertible {
    let description: String
}

/// What an invalid secret is told, before anything is derived.
let invalidSecretMessage = "The words are not a valid BIP-39 mnemonic: a word is mistyped or missing. Nothing was derived."

actor WalletModel {
    private var wallet: OpenWallet?
    /// The last request's task: the next one waits for it, so requests run one at a time, in order.
    private var tail: Task<Void, Never>?
    /// Opens the fixture wallet instead of a live one (the UI tests; Debug builds only).
    private let fixture: Bool
    private var version = 0
    /// The socket's loop while following.
    private var followLoop: Task<Void, Never>?
    /// Whether an operation that suspends runs on the wallet: its view is not read meanwhile.
    private var busy = false
    private var changed: (@Sendable (WalletState) -> Void)?
    /// The scan on the GPU, with the CPU's cores as its fallback; its `cpu` alone when Config chooses the CPU.
    let metal: MetalScan
    /// Rises at each Logout: a request made before it does nothing when its turn comes.
    private var generation = 0
    /// How to cancel each request that runs or waits in the line, and the follower's work, by number: Logout cancels them.
    private var running: [Int: @Sendable () -> Void] = [:]
    private var numbered = 0
    /// The stores of the wallets opened since the last Logout, which Logout closes before it deletes what they held.
    private var stores: [ClosableStorage] = []
    /// The store the open wallet uses.
    private var openStore: Storage?

    init(fixture: Bool = false, metal: MetalScan) {
        self.fixture = fixture
        self.metal = metal
    }

    private func scanner(_ choice: String) -> UmbraWallet.Scanner {
        choice == "cpu" ? metal.cpu : metal
    }

    /// Where the screens are told of what following changes: a frame, a sync the follower asked for.
    func onChange(_ handler: @escaping @Sendable (WalletState) -> Void) {
        changed = handler
    }

    /// Runs `request` after every request made before it. `phases` is given a sync's phases while it runs. `unfollow`
    /// and `logout` run at once.
    func handle(_ request: WalletRequest, phases: (@Sendable ([PhaseCost]) -> Void)? = nil) async throws -> WalletState? {
        if case .unfollow = request {
            stopFollowing()
            return wallet == nil ? nil : try state()
        }
        if case let .logout(walletId) = request { return try logout(walletId: walletId) }
        let previous = tail
        let made = generation
        let number = nextNumber()
        let task = Task { () async throws -> WalletState? in
            defer { self.running[number] = nil }
            await previous?.value
            try self.stillAsked(since: made)
            return try await self.run(request, phases: phases)
        }
        running[number] = { task.cancel() }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    private func nextNumber() -> Int {
        numbered += 1
        return numbered
    }

    /// Throws `CancellationError` when a Logout came after the request was made, or its task was cancelled.
    private func stillAsked(since made: Int) throws {
        if generation != made || Task.isCancelled { throw CancellationError() }
    }

    /// The store a wallet is opened over: Application Support, or memory when nothing is kept; behind a store Logout
    /// closes.
    private func storage(persist: Bool) throws -> Storage {
        let store = ClosableStorage(base: persist ? try FileStorage.applicationSupport() : MemoryStorage())
        stores.append(store)
        return store
    }

    private func state() throws -> WalletState {
        guard let wallet else { throw ModelError(description: "no wallet is open") }
        version += 1
        let next = try wallet.currentState(version: version, scanSetup: metal.setup)
        last = next
        return next
    }

    /// The last state made, for the socket's record to be laid over while the wallet's view is not read.
    private var last: WalletState?

    private var live: Wallet? { wallet as? Wallet }

    private func run(_ request: WalletRequest, phases: (@Sendable ([PhaseCost]) -> Void)?) async throws -> WalletState? {
        switch request {
        case let .open(server, secret, options, persist, choice):
            stopFollowing()
            wallet = nil
            openStore = nil
            // Refused before anything is derived (the Rust library checks it again before it derives).
            guard secretOpensWallet(secret) else { throw ModelError(description: invalidSecretMessage) }
            #if DEBUG
            if fixture {
                // The transfer fixture (`-UmbraUITestTransferFixture`) keeps what it holds as a live wallet does.
                let store = try storage(persist: persist)
                wallet = ProcessInfo.processInfo.arguments.contains(TransferFixtureWallet.argument)
                    ? try TransferFixtureWallet(server: server, options: options, storage: store)
                    : try FixtureWallet(server: server, options: options)
                openStore = store
                return try state()
            }
            #endif
            let store = try storage(persist: persist)
            wallet = try Wallet.open(server: server, secret: secret, options: options, storage: store, scanner: scanner(choice))
            openStore = store
            return try state()
        case let .configure(server, options, persist, choice, sameStore):
            guard let open = wallet else { throw ModelError(description: "no wallet is open") }
            stopFollowing()
            let store = sameStore ? try openStore ?? storage(persist: persist) : try storage(persist: persist)
            wallet = try open.moved(server: server, options: options, storage: store, scanner: scanner(choice))
            openStore = store
            return try state()
        case .sync:
            try await sync(progress: phases)
            return try state()
        case .update:
            guard let wallet else { throw ModelError(description: "no wallet is open") }
            let follow = live?.following
            follow?.holdFrames()
            busy = true
            await wallet.updateFiles()
            busy = false
            follow?.releaseFrames()
            return try state()
        case .history:
            guard let wallet else { throw ModelError(description: "no wallet is open") }
            let follow = live?.following
            follow?.holdFrames()
            busy = true
            _ = await wallet.readSpends()
            busy = false
            follow?.releaseFrames()
            return try state()
        case .measureScan:
            guard let wallet else { throw ModelError(description: "no wallet is open") }
            let follow = live?.following
            follow?.holdFrames()
            busy = true
            defer {
                busy = false
                follow?.releaseFrames()
            }
            try await wallet.timeScan()
            return try state()
        case .view:
            return try state()
        case .follow:
            startFollowing()
            return try state()
        case .unfollow:
            stopFollowing()
            return try state()
        case .close:
            stopFollowing()
            wallet = nil
            openStore = nil
            return nil
        case let .forget(walletId):
            stopFollowing()
            try wallet?.forgetData()
            try Wallet.deleteStored(walletId: walletId, storage: try FileStorage.applicationSupport())
            return try state()
        case let .logout(walletId):
            return try logout(walletId: walletId)
        }
    }

    /// Logout, ahead of the line (see the file's description): the stores closed first, so neither the follower's stop
    /// (which saves the files its messages grew) nor a cancelled sync putting back what it interrupted writes anything;
    /// then the following stopped, every request and the follower's work cancelled, the wallet gone, and everything
    /// Application Support holds for the wallet deleted.
    private func logout(walletId: String) throws -> WalletState? {
        generation += 1
        for store in stores { store.close() }
        stores = []
        openStore = nil
        stopFollowing()
        for cancel in running.values { cancel() }
        running = [:]
        wallet = nil
        last = nil
        busy = false
        try Wallet.deleteStored(walletId: walletId, storage: try FileStorage.applicationSupport())
        return nil
    }

    /// Runs `body` on the open wallet after every request made before it, as `handle` runs a request: a transfer's draft,
    /// the marks on its coins, its record.
    func inLine<T>(_ body: @escaping (OpenWallet) throws -> T) async throws -> T {
        let previous = tail
        let made = generation
        let number = nextNumber()
        let task = Task { () async throws -> T in
            defer { self.running[number] = nil }
            await previous?.value
            try self.stillAsked(since: made)
            guard let wallet = self.wallet else { throw ModelError(description: "no wallet is open") }
            return try body(wallet)
        }
        running[number] = { task.cancel() }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    /// The NIGHT rows the draft of a dApp's `transaction` counts, read at the wallet's time after every request made
    /// before it, the follower's frames held during each of its reads and applied after it, as an update holds them
    /// (`OpenWallet.readNightRows`; NIGHT a frame held during a read brings is read once those frames are applied, spec
    /// 00105, Decision 8). Nil for a wallet that reads no unshielded rows.
    func readNightRows(_ transaction: Data, since: [UnshieldedRow]?, catchUp: Bool) async throws -> NightRowsRead? {
        let previous = tail
        let made = generation
        let number = nextNumber()
        let task = Task { () async throws -> NightRowsRead? in
            defer { self.running[number] = nil }
            await previous?.value
            try self.stillAsked(since: made)
            guard let wallet = self.wallet else { throw ModelError(description: "no wallet is open") }
            let follow = self.live?.following
            let read = await wallet.readNightRows(transaction, now: UInt64(wallet.transferNow() / 1000), since: since, catchUp: catchUp) { read in
                guard (try? self.stillAsked(since: made)) != nil else { return true }
                follow?.holdFrames()
                self.busy = true
                await read()
                self.busy = false
                return follow?.releaseFrames() ?? true
            }
            try self.stillAsked(since: made)
            return read
        }
        running[number] = { task.cancel() }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    /// The syncs a transfer or a dApp's fee runs, after every request made before it, for the paths of what its draft
    /// uses (Decision 8 of spec 00105; `OpenWallet.syncFor`): how many ran in all, `after` (the syncs already run for the
    /// same draft) included, `after` when everything is synced; throws `NotSynced` when something is still not synced
    /// after them. Cancelled (Logout), it throws `CancellationError`.
    func syncFor(_ request: TransferRequest?, after: Int = 0) async throws -> Int {
        try await synced(request, after: after) { _ in }.syncs
    }

    /// The draft `body` makes of what `request` uses (nil: the Dust alone), in one request of the line with the syncs
    /// for its paths that it still needs (`syncFor`), so that nothing the follower applies comes between their last check
    /// and the draft: a message that arrives meanwhile waits for the draft's end. `after`: the syncs already run for the
    /// same draft (a transfer's step Paths), which count against the one bound. Throws as `syncFor` does.
    func draftSynced<T>(_ request: TransferRequest?, after: Int = 0, _ body: @escaping (OpenWallet) throws -> T) async throws -> T {
        try await synced(request, after: after, body).value
    }

    /// `draftSynced`, with how many syncs ran in all, `after` included: a dApp's fee drafted again counts them against
    /// the one bound (`draftConnectorDappFee`).
    func draftSyncedCounting<T>(_ request: TransferRequest?, after: Int, _ body: @escaping (OpenWallet) throws -> T) async throws -> (syncs: Int, value: T) {
        try await synced(request, after: after, body)
    }

    /// `syncFor`, then `body`, in one request of the line. The follower is told of each sync (`syncStarted`, `synced`),
    /// and the messages that waited during it are applied before the check again: one may rewrite a chain's Night record,
    /// which then needs its generation path again (`changeRecord`), or bring what the syncs could not, so a `NotSynced`
    /// stands only when something is still not synced once they are applied. The syncs of every round, `after` included,
    /// count against the one bound (`Wallet.pathSyncs`). `body` runs on this actor right after the last check, with no
    /// suspension between them.
    private func synced<T>(_ request: TransferRequest?, after: Int, _ body: @escaping (OpenWallet) throws -> T) async throws -> (syncs: Int, value: T) {
        let previous = tail
        let made = generation
        let number = nextNumber()
        let task = Task { () async throws -> (syncs: Int, value: T) in
            defer { self.running[number] = nil }
            await previous?.value
            try self.stillAsked(since: made)
            guard let wallet = self.wallet else { throw ModelError(description: "no wallet is open") }
            var syncs = after
            while !wallet.notSynced(request).isEmpty {
                let follow = self.live?.following
                follow?.syncStarted()
                self.busy = true
                do {
                    syncs = try await wallet.syncFor(request, after: syncs)
                } catch is CancellationError {
                    self.busy = false
                    throw CancellationError()
                } catch let refused as NotSynced {
                    // The messages held during the syncs are applied first: what they bring is checked again before
                    // the refusal stands.
                    self.busy = false
                    follow?.synced()
                    try self.stillAsked(since: made)
                    let missing = wallet.notSynced(request)
                    if !missing.isEmpty { throw NotSynced(missing: missing, syncs: refused.syncs, failed: refused.failed) }
                    syncs = refused.syncs
                    continue
                } catch {
                    self.busy = false
                    follow?.synced()
                    throw error
                }
                self.busy = false
                follow?.synced()
                try self.stillAsked(since: made)
            }
            return (syncs, try body(wallet))
        }
        running[number] = { task.cancel() }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    /// One sync, with the follower told of it: the frames that arrive meanwhile wait for its end. Cancelled (Logout), it
    /// throws `CancellationError`.
    private func sync(progress: (@Sendable ([PhaseCost]) -> Void)?) async throws {
        guard let wallet else { throw ModelError(description: "no wallet is open") }
        let follow = live?.following
        follow?.syncStarted()
        busy = true
        defer { busy = false }
        _ = try await wallet.syncNow(progress: progress)
        follow?.synced()
    }

    // MARK: - following new heights

    private func startFollowing() {
        stopFollowing()
        guard let live else { return }
        let follow = live.follow()
        followLoop = Task { await self.runFollow(follow) }
    }

    private func runFollow(_ follow: Follow) async {
        await follow.run(due: { self.followWorkDue(follow) }, changed: { self.publish() })
    }

    /// The follower's work (an update) joins the line of requests; it runs only while that follower is the wallet's.
    private func followWorkDue(_ follow: Follow) {
        let previous = tail
        let made = generation
        let number = nextNumber()
        let task = Task { () async -> Void in
            defer { self.running[number] = nil }
            await previous?.value
            guard self.generation == made, !Task.isCancelled, let live = self.live, live.following === follow else { return }
            self.busy = true
            await follow.work()
            self.busy = false
            self.publish()
        }
        running[number] = { task.cancel() }
        tail = Task { await task.value }
    }

    private func stopFollowing() {
        live?.stopFollowing()
        followLoop?.cancel()
        followLoop = nil
    }

    /// Tells the screens what following changed: the whole state while the wallet is idle, the socket alone otherwise.
    private func publish() {
        guard let changed, wallet != nil else { return }
        if busy {
            guard let current = last else { return }
            version += 1
            changed(current.with(following: live?.following?.status, socket: live?.following?.socketView ?? current.view.socket, version: version))
        } else if let next = try? state() {
            changed(next)
        }
    }
}
