// The wallet's model: one actor that owns the open wallet and takes the requests of the web wallet's `src/worker.ts`
// (open, configure, sync, history, measure the scan, view, follow, unfollow, close, forget), an incremental update
// (`update`), and Logout's (the wallet closed, then everything stored for it deleted), one at a time in the order they
// came, and answers each with the state the screens draw.
//
// The secret reaches it once, at open, and is not kept here: the keys stay in the Rust library behind the wallet's
// `WalletKeys`, and the Keychain holds the secret (`KeyStore`). A move to another server or other options
// (`configure`) reuses the keys the wallet holds. What a sync stores goes to Application Support (`FileStorage`), or to
// memory when the configuration keeps nothing.
//
// The scan: the model holds the app's one `MetalScan` (its kernels compiled once a launch) and gives each wallet it opens
// either that scan, which falls back to the CPU's cores, or the CPU's cores alone, as Config chooses.
//
// Sending (plan 00068, phase 5): a transfer's steps that touch the wallet (its draft, the marks on the coins it spends,
// its record) run in the same line of requests (`inLine`); the rest (the proofs, the node) is the Send sheet's
// (`TransferModel`).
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
    case configure(server: String, options: WalletOptions, persist: Bool, scanner: String)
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
    /// Closes the wallet and deletes everything Application Support holds for the wallet `walletId`, from every server.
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
    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async -> SyncReport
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
    /// The unproved transaction of a transfer of `request` from the last sync, at `now` (seconds since 1970).
    func draft(_ request: TransferRequest, now: UInt64) throws -> DraftedTransfer
    /// Marks the coins and the Dust chain a transfer spends with its hash, or takes the marks off (`hash` nil).
    func markSent(_ hash: String?, positions: [Int], chain: Int?) throws
    /// Keeps a transfer's record (a new one, or one with the same hash replaced).
    func record(_ transfer: SentTransfer) throws
}

extension Wallet: OpenWallet {
    func currentState(version: Int, scanSetup: String?) throws -> WalletState {
        WalletState(view: try view(), reports: reports, lastFull: lastFullSync, lastIncremental: lastIncrementalSync, lastUpdate: lastUpdate,
                    synced: synced,
                    scanner: scanner.name, scanSetup: scanSetup, scanMeasurements: scanMeasurements, version: version)
    }

    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async -> SyncReport { await sync(progress: progress) }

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
                   following: following, socket: socket, readDelay: readDelay, readIn: readIn, sent: sent)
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
    /// runs at once.
    func handle(_ request: WalletRequest, phases: (@Sendable ([PhaseCost]) -> Void)? = nil) async throws -> WalletState? {
        if case .unfollow = request {
            stopFollowing()
            return wallet == nil ? nil : try state()
        }
        let previous = tail
        let task = Task { () async throws -> WalletState? in
            await previous?.value
            return try await self.run(request, phases: phases)
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    private func storage(persist: Bool) throws -> Storage {
        persist ? try FileStorage.applicationSupport() : MemoryStorage()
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
            // Refused before anything is derived (the Rust library checks it again before it derives).
            guard secretOpensWallet(secret) else { throw ModelError(description: invalidSecretMessage) }
            #if DEBUG
            if fixture {
                // The transfer fixture (`-UmbraUITestTransferFixture`) keeps what it holds as a live wallet does.
                wallet = ProcessInfo.processInfo.arguments.contains(TransferFixtureWallet.argument)
                    ? try TransferFixtureWallet(server: server, options: options, storage: try storage(persist: persist))
                    : try FixtureWallet(server: server, options: options)
                return try state()
            }
            #endif
            wallet = try Wallet.open(server: server, secret: secret, options: options, storage: try storage(persist: persist), scanner: scanner(choice))
            return try state()
        case let .configure(server, options, persist, choice):
            guard let open = wallet else { throw ModelError(description: "no wallet is open") }
            stopFollowing()
            wallet = try open.moved(server: server, options: options, storage: try storage(persist: persist), scanner: scanner(choice))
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
            return nil
        case let .forget(walletId):
            stopFollowing()
            try wallet?.forgetData()
            try Wallet.deleteStored(walletId: walletId, storage: try FileStorage.applicationSupport())
            return try state()
        case let .logout(walletId):
            stopFollowing()
            wallet = nil
            try Wallet.deleteStored(walletId: walletId, storage: try FileStorage.applicationSupport())
            return nil
        }
    }

    /// Runs `body` on the open wallet after every request made before it, as `handle` runs a request: a transfer's draft,
    /// the marks on its coins, its record.
    func inLine<T>(_ body: @escaping (OpenWallet) throws -> T) async throws -> T {
        let previous = tail
        let task = Task { () async throws -> T in
            await previous?.value
            guard let wallet = self.wallet else { throw ModelError(description: "no wallet is open") }
            return try body(wallet)
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    /// One sync, with the follower told of it: the frames that arrive meanwhile wait for its end.
    private func sync(progress: (@Sendable ([PhaseCost]) -> Void)?) async throws {
        guard let wallet else { throw ModelError(description: "no wallet is open") }
        let follow = live?.following
        follow?.syncStarted()
        busy = true
        _ = await wallet.syncNow(progress: progress)
        busy = false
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
        let task = Task { () async -> Void in
            await previous?.value
            guard let live = self.live, live.following === follow else { return }
            self.busy = true
            await follow.work()
            self.busy = false
            self.publish()
        }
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
