// The wallet's model: one actor that owns the open wallet and takes the requests of the web wallet's `src/worker.ts`
// (open, configure, sync, history, measure the scan, view, follow, unfollow, close, forget), the files' tails read alone
// (`watch`), and Logout's (the wallet closed, then everything stored for it deleted), one at a time in the order they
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
// Following new heights: `follow` starts the wallet's `Follow` and its socket's loop on this actor, so the frames and
// the requests take the wallet in turn. A sync runs on its user's request; the follower asks for one only every N
// heights, when that setting is on (off by default), and it joins the line of requests. The follower's own work (one
// manifest that puts files out of step in step while the socket is up, the files' tails while it is down) joins the
// line too. The follower is told of every sync, and holds the frames that arrive during it, during its own work, the
// files' tails of a return, the read of where coins were spent or the scan's measurement. After each frame the screens are told
// (`onChange`): the whole state when the wallet is idle, the socket's record alone while an operation runs on it (its
// view is not read then). `unfollow` stops at once, ahead of the line, as the web wallet's Stop WebSocket does.

import Foundation
import UmbraWallet

/// A request to the model: the web wallet's worker's, without the scan's ports (the scan's threads are the wallet's
/// own) and without sending (phase 8). `scanner` is Config's choice: `metal` or `cpu`.
enum WalletRequest: Sendable {
    case open(server: String, secret: String, options: WalletOptions, persist: Bool, scanner: String)
    /// Moves the open wallet to another server or other options, with the keys it holds: no secret is given again.
    case configure(server: String, options: WalletOptions, persist: Bool, scanner: String)
    case sync
    /// The files' tails and the scan, with no manifest, mask or call (the return to the app after a minute away).
    case watch
    case history
    case measureScan
    case view
    case follow(everyHeights: Int)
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
    /// The last file-only recheck (the files' tails, or a manifest that put them in step), in memory only.
    let lastFileCheck: SyncReport?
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
                    lastFileCheck: lastFileCheck, synced: synced, scanner: scanner, scanSetup: scanSetup, scanMeasurements: scanMeasurements, version: version)
    }
}

/// An open wallet as the model drives it: the live `Wallet`, or the fixture of the UI tests (which does not follow).
protocol OpenWallet: AnyObject {
    func currentState(version: Int, scanSetup: String?) throws -> WalletState
    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async -> SyncReport
    /// The files' tails and the scan, with no manifest, mask or call.
    func readTails() async
    func readSpends() async -> SyncReport
    func timeScan() async throws
    func forgetData() throws
    /// The same keys against another server, with other options or another scan.
    func moved(server: String, options: WalletOptions, storage: Storage, scanner: UmbraWallet.Scanner) throws -> OpenWallet
}

extension Wallet: OpenWallet {
    func currentState(version: Int, scanSetup: String?) throws -> WalletState {
        WalletState(view: try view(), reports: reports, lastFull: lastFullSync, lastIncremental: lastIncrementalSync, lastFileCheck: lastFileCheck,
                    synced: synced,
                    scanner: scanner.name, scanSetup: scanSetup, scanMeasurements: scanMeasurements, version: version)
    }

    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async -> SyncReport { await sync(progress: progress) }

    func readTails() async { await watch() }

    func readSpends() async -> SyncReport { await readSpendPlaces() }

    func timeScan() async throws { try await measureScan() }

    func forgetData() throws { try forget() }

    func moved(server: String, options: WalletOptions, storage: Storage, scanner: UmbraWallet.Scanner) throws -> OpenWallet {
        try Wallet.withKeys(server: server, keys: keys, options: options, storage: storage, scanner: scanner)
    }
}

extension WalletView {
    /// The same view with the following's status and the socket's record replaced.
    func with(following: FollowingStatus?, socket: SocketView?) -> WalletView {
        WalletView(walletId: walletId, server: server, network: network, addresses: addresses, genesis: genesis, shieldedHeight: shieldedHeight,
                   shieldedBlockTime: shieldedBlockTime, entries: entries, coins: coins, balances: balances, pending: pending, dust: dust,
                   parameters: parameters, prover: prover, node: node, feeReady: feeReady, tables: tables, held: held, padding: padding,
                   following: following, socket: socket)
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
    /// Whether a sync runs, or one the follower asked for waits in line: another it asks for joins it.
    private var syncRunning = false
    private var followSyncQueued = false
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
                wallet = try FixtureWallet(server: server, options: options)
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
        case .watch:
            guard let wallet else { throw ModelError(description: "no wallet is open") }
            let follow = live?.following
            follow?.holdFrames()
            busy = true
            await wallet.readTails()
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
        case let .follow(everyHeights):
            startFollowing(everyHeights)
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

    /// One sync, with the follower told of it: the frames that arrive meanwhile wait for its end.
    private func sync(progress: (@Sendable ([PhaseCost]) -> Void)?) async throws {
        guard let wallet else { throw ModelError(description: "no wallet is open") }
        let follow = live?.following
        follow?.syncStarted()
        syncRunning = true
        busy = true
        _ = await wallet.syncNow(progress: progress)
        busy = false
        syncRunning = false
        follow?.synced()
    }

    // MARK: - following new heights

    private func startFollowing(_ everyHeights: Int) {
        stopFollowing()
        guard let live else { return }
        let follow = live.follow(everyHeights: Swift.max(0, everyHeights))
        followLoop = Task { await self.runFollow(follow) }
    }

    private func runFollow(_ follow: Follow) async {
        await follow.run(due: { due in
            switch due {
            case .sync: self.followSyncDue()
            case .work: self.followWorkDue(follow)
            }
        }, changed: { self.publish() })
    }

    /// The follower's work (a step, or the tail reads) joins the line of requests; it runs only while that follower is
    /// the wallet's.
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

    /// The follower asks for a sync: it joins the line of requests, unless one runs or waits there already.
    private func followSyncDue() {
        if syncRunning || followSyncQueued { return }
        followSyncQueued = true
        Task {
            _ = try? await self.handleFollowSync()
        }
    }

    private func handleFollowSync() async throws {
        let previous = tail
        let task = Task { () async throws -> Void in
            await previous?.value
            self.followSyncQueued = false
            guard self.wallet != nil else { return }
            try await self.sync(progress: nil)
        }
        tail = Task { _ = try? await task.value }
        try await task.value
        publish()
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
