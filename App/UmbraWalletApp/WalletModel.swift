// The wallet's model: one actor that owns the open wallet and takes the requests of the web wallet's `src/worker.ts`
// (open, configure, sync, history, measure the scan, view, follow, unfollow, close, forget), one at a time in the order
// they came, and answers each with the state the screens draw.
//
// The secret reaches it once, at open, and is not kept here: the keys stay in the Rust library behind the wallet's
// `WalletKeys`, and the Keychain holds the secret (`KeyStore`). A move to another server or other options
// (`configure`) reuses the keys the wallet holds. What a sync stores goes to Application Support (`FileStorage`), or to
// memory when the configuration keeps nothing.
//
// Following new heights is phase 6 of the plan: until then `follow` records the interval asked for and `unfollow`
// clears it, and no socket is opened; the state says what was asked (`followAsked`), and `following` stays absent.

import Foundation
import UmbraWallet

/// A request to the model: the web wallet's worker's, without the scan's ports (the scan's threads are the wallet's
/// own) and without sending (phase 8).
enum WalletRequest: Sendable {
    case open(server: String, secret: String, options: WalletOptions, persist: Bool)
    /// Moves the open wallet to another server or other options, with the keys it holds: no secret is given again.
    case configure(server: String, options: WalletOptions, persist: Bool)
    case sync
    case history
    case measureScan
    case view
    case follow(everyHeights: Int)
    case unfollow
    case close
    case forget
}

/// What the screens draw: the wallet's view, its reports, and what the model knows of it.
struct WalletState: Sendable {
    let view: WalletView
    let reports: [SyncReport]
    let synced: Bool
    let scanner: String
    let scanMeasurements: [ScanMeasurement]
    /// The interval of the following asked for (`follow`); nil when none is. No socket is opened before phase 6.
    let followAsked: Int?
}

/// An open wallet as the model drives it: the live `Wallet`, or the fixture of the UI tests.
protocol OpenWallet: AnyObject {
    func currentState(followAsked: Int?) throws -> WalletState
    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async -> SyncReport
    func readSpends() async -> SyncReport
    func timeScan() async throws
    func forgetData() throws
    /// The same keys against another server or with other options.
    func moved(server: String, options: WalletOptions, storage: Storage) throws -> OpenWallet
}

extension Wallet: OpenWallet {
    func currentState(followAsked: Int?) throws -> WalletState {
        WalletState(view: try view(), reports: reports, synced: synced, scanner: scanner.name, scanMeasurements: scanMeasurements,
                    followAsked: followAsked)
    }

    func syncNow(progress: (@Sendable ([PhaseCost]) -> Void)?) async -> SyncReport { await sync(progress: progress) }

    func readSpends() async -> SyncReport { await readSpendPlaces() }

    func timeScan() async throws { try await measureScan() }

    func forgetData() throws { try forget() }

    func moved(server: String, options: WalletOptions, storage: Storage) throws -> OpenWallet {
        try Wallet.withKeys(server: server, keys: keys, options: options, storage: storage)
    }
}

struct ModelError: Error, CustomStringConvertible {
    let description: String
}

/// What an invalid secret is told, before anything is derived.
let invalidSecretMessage = "The words are not a valid BIP-39 mnemonic: a word is mistyped or missing. Nothing was derived."

actor WalletModel {
    private var wallet: OpenWallet?
    private var followAsked: Int?
    /// The last request's task: the next one waits for it, so requests run one at a time, in order.
    private var tail: Task<Void, Never>?
    /// Opens the fixture wallet instead of a live one (the UI tests; Debug builds only).
    private let fixture: Bool

    init(fixture: Bool = false) {
        self.fixture = fixture
    }

    /// Runs `request` after every request made before it. `phases` is given a sync's phases while it runs.
    func handle(_ request: WalletRequest, phases: (@Sendable ([PhaseCost]) -> Void)? = nil) async throws -> WalletState? {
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
        return try wallet.currentState(followAsked: followAsked)
    }

    private func run(_ request: WalletRequest, phases: (@Sendable ([PhaseCost]) -> Void)?) async throws -> WalletState? {
        switch request {
        case let .open(server, secret, options, persist):
            wallet = nil
            followAsked = nil
            // Refused before anything is derived (the Rust library checks it again before it derives).
            guard secretOpensWallet(secret) else { throw ModelError(description: invalidSecretMessage) }
            #if DEBUG
            if fixture {
                wallet = try FixtureWallet(server: server, options: options)
                return try state()
            }
            #endif
            wallet = try Wallet.open(server: server, secret: secret, options: options, storage: try storage(persist: persist))
            return try state()
        case let .configure(server, options, persist):
            guard let open = wallet else { throw ModelError(description: "no wallet is open") }
            wallet = try open.moved(server: server, options: options, storage: try storage(persist: persist))
            return try state()
        case .sync:
            guard let wallet else { throw ModelError(description: "no wallet is open") }
            _ = await wallet.syncNow(progress: phases)
            return try state()
        case .history:
            guard let wallet else { throw ModelError(description: "no wallet is open") }
            _ = await wallet.readSpends()
            return try state()
        case .measureScan:
            guard let wallet else { throw ModelError(description: "no wallet is open") }
            try await wallet.timeScan()
            return try state()
        case .view:
            return try state()
        case let .follow(everyHeights):
            followAsked = max(0, everyHeights)
            return try state()
        case .unfollow:
            followAsked = nil
            return try state()
        case .close:
            wallet = nil
            followAsked = nil
            return nil
        case .forget:
            try wallet?.forgetData()
            return try state()
        }
    }
}
