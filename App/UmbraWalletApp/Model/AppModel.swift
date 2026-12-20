// What the screens show and what their buttons do: the web wallet's page state (`ui` in `src/ui/main.ts`) and its
// actions, over the wallet's model (`WalletModel`), the Keychain (`KeyStore`) and the configuration (`AppConfig`).
//
// The secret passes through here twice and is not kept: from the Restore field (emptied as soon as OK is pressed) or a
// new wallet's words to the model and the Keychain, and from the Keychain to the model at launch. A new wallet's words
// stay in memory to be shown once, until "I saved them". Nothing of a secret is logged.
//
// What following new heights changes (a frame, a sync the follower asked for) reaches the screens through the model's
// `onChange`; of the states that arrive, the latest made is kept. The WebSocket closes when the app leaves the
// foreground and opens again when it returns.
//
// A sync, which reads the manifests and the masks and makes the PIR calls whatever the scan found, runs on the user's
// request: opening the wallet (at launch, Restore, Create), unlocking it (the device locked while the app was away, then
// unlocked: the return syncs), Incremental Sync and Full Sync in the status's list, Sync now on the incoming banner,
// Resync on the WebSocket card, Config's Save Changes and Sync, and opening Send (a transfer is priced and proved from
// what that sync reads; the review waits for it). Every other update is the wallet's incremental path
// (`Wallet.update`): the files' missing bytes, the scan, and the private read of what it found once Config's delay has
// passed: a return after a minute or more away runs it here; the follower runs it for a missed height and while the
// socket is down, and a topic message in step brings its bytes.
//
// Logout is taken whatever runs: the model cancels what runs and waits (`WalletModel`), and a request under way when
// Logout came is not shown when it ends, nor does a sequence of requests (an opening's sync, then the following) go on:
// each belongs to a session, which Logout ends.

// The scan on the GPU (`MetalScan`) is made here, once: its kernels are compiled at launch off the main thread when
// Config chooses Metal, and it is told whether the app is in the foreground (iOS refuses GPU work from the background;
// a scan asked for then runs on the CPU's cores). In Debug builds the UI tests' launch arguments can take the Metal
// device away (`-UmbraMetalTest no-device`) or give the known scan other matches (`-UmbraMetalTest check-fails`), to see
// the fallbacks on the screens.

import Foundation
import SwiftUI
import UIKit
import PsClient
import UmbraWallet

/// The app's three screens.
enum Tab: String, CaseIterable, Identifiable {
    case wallet, details, config
    var id: String { rawValue }
}

/// An entry of the tab bar: one of the screens, or Receive and Send, which open their sheets over the screen shown and
/// are never selected.
enum BarEntry: Hashable {
    case screen(Tab)
    case receive, send
}

enum Sheet: String, Identifiable {
    case receive, send
    /// Every frame the WebSocket's log keeps.
    case frames
    /// Every earlier sync of Details.
    case syncs
    var id: String { rawValue }
}

/// The two addresses of Config, each with a Test button: the UmbraDB server and the Midnight node.
enum UrlKey: String, CaseIterable {
    case server, node
}

struct UrlTest: Equatable {
    enum Outcome { case running, ok, failed }
    let outcome: Outcome
    let text: String
}

/// The Send sheet: the form, then the review of its figures.
struct SendState {
    var reviewing = false
    /// The token chosen (`sendChoices`): a shielded token's type, or `u:` and an unshielded token's.
    var type = ""
    var address = ""
    var amount = ""
    var problem = ""
    var review: SendReview?
}

@MainActor
final class AppModel: ObservableObject {
    @Published var tab: Tab = .wallet
    @Published private(set) var state: WalletState?
    /// What runs now, in words; empty when nothing does.
    @Published private(set) var busy = ""
    /// The phases of the sync running.
    @Published private(set) var phases: [PhaseCost] = []
    /// How far the request running has come through a first sync's phases: what the Wallet screen shows while a wallet
    /// with nothing synced yet syncs. It only moves forward.
    @Published private(set) var progress: SyncProgress?
    /// Why the last sync failed, or nil when it passed (or since a wallet was opened, moved or forgotten): with nothing
    /// synced, the Wallet screen shows it. Kept apart from `error`, which the next request clears (the following that
    /// starts after a wallet's first sync, say).
    @Published private(set) var syncFailure: String?
    @Published var error = ""
    @Published var notice = ""
    /// The configuration in effect.
    @Published private(set) var config: AppConfig
    /// What the Config screen holds, typed and not saved yet: applied by Save.
    @Published var draft: AppConfig
    /// The rows and sections of the Wallet and Details screens that are open: `dust`, a token type, `coin:<commitment>`,
    /// `section:<key>`, … None at launch, and none again when a wallet is opened.
    @Published var open: Set<String> = []
    /// A new wallet's words, shown until dismissed.
    @Published private(set) var newWords = ""
    /// With no wallet open: false shows the choice between a new wallet and a restored one, true the mnemonic's field.
    @Published var restoring = false
    @Published private(set) var tests: [UrlKey: UrlTest] = [:]
    @Published var sheet: Sheet?
    @Published var send = SendState()
    /// Whether the sync that opening Send started still runs (specification 00072, FR-013): the review waits for it.
    @Published private(set) var sendSyncing = false
    /// Why the sync that opening Send started failed, said on the sheet; nil when it passed or none ran.
    @Published private(set) var sendSyncFailure: String?
    /// Review was pressed while a request ran: it is made once that request ends.
    @Published private(set) var reviewWaiting = false
    /// Counts the openings of Send: a review that waited is made only on the sheet it was pressed on.
    private var sendOpenings = 0
    /// Whether the launch has read the Keychain yet.
    @Published private(set) var launched = false
    /// Rises at each Logout: a request of an earlier session is not shown when it ends, and its sequence stops.
    private var session = 0

    /// The wallet's model; the Send sheet's transfer (`TransferModel`) runs its steps on the wallet through it too.
    let model: WalletModel
    /// The scan on the GPU, with its fallback; made once a launch.
    let metal: MetalScan
    /// Whether the app is in the foreground, as the scan asks it from the wallet's thread.
    private let foreground = ForegroundFlag()
    private var refresher: Timer?
    /// Whether the app followed new heights when it left the foreground: on return, the socket again.
    private var resumeFollowing = false
    /// When the app last left the foreground; nil while it is in it.
    private var backgroundedAt: Date?
    /// Whether the device locked (its protected data became unavailable) since the app was last active: the return is
    /// then the wallet unlocked, and syncs as an opening does.
    private var lockedSinceActive = false

    /// How long the app must have been away for its return to run an incremental update.
    static let returnAfterSeconds: Double = 60

    init() {
        var fixture = false
        #if DEBUG
        // The UI tests' launch arguments: a clean start, and a fixture wallet instead of a live one (the transfer fixture's
        // is chosen by the model).
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UmbraUITestReset") { Self.resetForUITests() }
        fixture = arguments.contains("-UmbraUITestFixture") || arguments.contains(TransferFixtureWallet.argument)
        #endif
        let loaded = AppConfig.load()
        config = loaded
        draft = loaded
        metal = Self.makeMetalScan(foreground)
        model = WalletModel(fixture: fixture, metal: metal)
        let model = self.model
        if loaded.scanner == "metal" {
            let metal = self.metal
            Task.detached(priority: .userInitiated) { await metal.prepare() }
        }
        Task {
            // What following changes reaches the screens: a state is taken when it is later than the one shown.
            await model.onChange { [weak self] next in
                Task { @MainActor in self?.takeFollowing(next) }
            }
            await self.launch(fixture: fixture)
        }
        // The device locked: the next return to the app is the wallet unlocked.
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lockedSinceActive = true }
        }
    }

    /// A state the following made: shown only while a wallet is open (one made just before Logout can arrive after it).
    private func takeFollowing(_ next: WalletState) {
        guard state != nil else { return }
        take(next)
    }

    /// Shows `next` unless a later state is shown already, and only while a wallet is open.
    func take(_ next: WalletState?) {
        guard let next else {
            state = nil
            return
        }
        if let shown = state, shown.version > next.version { return }
        state = next
    }

    /// The scan on the GPU, told of the foreground by `flag`; in Debug builds, as the UI tests' launch arguments ask.
    private static func makeMetalScan(_ flag: ForegroundFlag) -> MetalScan {
        let foreground: @Sendable () -> Bool = { flag.value }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let i = arguments.firstIndex(of: "-UmbraMetalTest"), i + 1 < arguments.count {
            switch arguments[i + 1] {
            case "no-device":
                return MetalScan(device: nil, foreground: foreground)
            case "check-fails":
                let known = KnownScan.fixtureChain
                return MetalScan(known: KnownScan(file: known.file, secret: known.secret, matches: Array(known.matches.dropLast())), foreground: foreground)
            default:
                break
            }
        }
        #endif
        return MetalScan(foreground: foreground)
    }

    /// The scene's phase: the scan uses the GPU only while the app is in the foreground (active or inactive).
    func sceneChanged(foreground inForeground: Bool) {
        foreground.value = inForeground
    }

    #if DEBUG
    /// Deletes the Keychain entry, the configuration and every wallet's stored data: a UI test starts from nothing.
    private static func resetForUITests() {
        try? KeyStore.delete()
        AppConfig.removeSaved()
        if let storage = try? FileStorage.applicationSupport() { try? FileManager.default.removeItem(at: storage.root) }
    }
    #endif

    // MARK: - opening

    /// At launch: the secret the Keychain keeps opens the wallet, with no words typed.
    private func launch(fixture: Bool) async {
        defer { launched = true }
        #if DEBUG
        if fixture {
            await openWallet(FixtureWallet.mnemonic, keep: false)
            return
        }
        #endif
        do {
            guard let secret = try KeyStore.load() else {
                // No wallet to open: a choice to read unshielded tokens was that wallet's, and ends with it.
                turnUnshieldedOff()
                return
            }
            await openWallet(secret, keep: false)
        } catch {
            self.error = message(error)
        }
    }

    /// Runs one request, with `what` shown while it runs; returns whether it passed. `session` is the session the request
    /// belongs to (the one now by default): a request of a session Logout ended is not sent, and one under way when
    /// Logout came changes nothing on the screens when it ends, and returns false.
    @discardableResult
    private func run(_ what: String, _ request: WalletRequest, in session: Int? = nil) async -> Bool {
        let mine = session ?? self.session
        guard mine == self.session else { return false }
        busy = what
        error = ""
        phases = []
        progress = .starting(dust: hasDust)
        switch request {
        case .sync, .open, .configure, .forget: syncFailure = nil
        default: break
        }
        defer {
            if mine == self.session {
                busy = ""
                if case .sync = request { syncFailure = error.isEmpty ? nil : error }
            }
        }
        do {
            let report: @Sendable ([PhaseCost]) -> Void = { [weak self] phases in
                Task { @MainActor in
                    guard let self, self.session == mine, !self.busy.isEmpty else { return }
                    self.phases = phases
                    self.progress = SyncProgress(phases: phases, dust: self.hasDust).notBehind(self.progress)
                }
            }
            let next = try await model.handle(request, phases: report)
            guard mine == self.session else { return false }
            take(next)
            switch request {
            case .sync:
                // The sync's own report: the topic's tail reads may have added theirs since.
                if let failed = next?.reports.last(where: { isSyncProper($0) })?.error { error = failed }
            case .history:
                if let failed = next?.reports.last?.error { error = failed }
            default:
                break
            }
        } catch {
            guard mine == self.session else { return false }
            self.error = message(error)
        }
        return error.isEmpty
    }

    /// Opens the wallet of `secret`, keeps the secret in the Keychain when `keep` is set, syncs, and follows when the
    /// configuration says so.
    private func openWallet(_ secret: String, keep: Bool) async {
        let c = config
        let mine = session
        open.removeAll()
        guard await run("Deriving the keys…", .open(server: c.serverTrimmed, secret: secret, options: c.walletOptions, persist: c.persist, scanner: c.scanner),
                        in: mine),
              state != nil else { return }
        if keep {
            do {
                try KeyStore.save(secret)
            } catch {
                _ = try? await model.handle(.close)
                state = nil
                self.error = message(error)
                return
            }
        }
        await run("Syncing…", .sync, in: mine)
        if c.follow { await run("", .follow, in: mine) }
    }

    /// OK on the Restore screen: the words typed open the wallet; an invalid phrase is refused before anything is
    /// derived.
    func restore(_ secret: String) async {
        notice = ""
        if secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            error = "Type your wallet's words."
            return
        }
        guard secretOpensWallet(secret) else {
            error = invalidSecretMessage
            return
        }
        await openWallet(secret, keep: true)
        if state != nil { restoring = false }
    }

    /// Create new wallet: 24 new words, shown once, open a wallet.
    func createWallet() async {
        notice = ""
        do {
            let words = try newWalletMnemonic()
            newWords = words
            await openWallet(words, keep: true)
            if state == nil { newWords = "" }
        } catch {
            self.error = message(error)
        }
    }

    func hideWords() {
        newWords = ""
    }

    /// Copies text to the pasteboard: on this device only, and for two minutes when it is a wallet's words.
    func copy(_ text: String, secret: Bool = false) {
        if secret {
            UIPasteboard.general.setItems([["public.utf8-plain-text": text]],
                                          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        } else {
            UIPasteboard.general.string = text
        }
    }

    func choose(restoring: Bool) {
        self.restoring = restoring
        error = ""
    }

    // MARK: - the wallet's requests

    func sync() async {
        notice = ""
        await run("Syncing…", .sync)
    }

    func readSpendPlaces() async {
        notice = ""
        await run("Reading where coins were spent…", .history)
    }

    func measureScan() async {
        await run("Measuring the scan…", .measureScan)
    }

    /// Full Sync: everything synced for this wallet on this device is dropped (what every server gave), the key stays,
    /// and a sync reads everything again from the start; the wallet follows new heights again if it followed, whatever
    /// the sync's outcome (as at an open).
    func fullSync() async {
        guard let s = state else { return }
        notice = ""
        let follows = s.view.following != nil
        let mine = session
        guard await run("Deleting what was synced…", .forget(walletId: s.view.walletId), in: mine) else { return }
        await run("Syncing…", .sync, in: mine)
        if follows { await run("", .follow, in: mine) }
    }

    /// Logout, whatever runs: what runs and waits is cancelled (a sync, an update, the following, the follower's work)
    /// with no server waited for, the wallet closes, everything stored for it on this device is deleted (what each server
    /// it synced from gave), then its key in the Keychain, and the first screen returns. Nothing of the cancelled work is
    /// shown or written after it. Config's settings stay. Opening the wallet again takes its words, and its first sync
    /// reads everything again.
    func logout() async {
        guard let walletId = state?.view.walletId else { return }
        session += 1
        // The Wallet screen's choice to read unshielded tokens names this wallet's address: it ends with the wallet, so
        // the next one opened asks nothing that names its address until its own switch is turned on.
        turnUnshieldedOff()
        notice = ""
        var problems: [String] = []
        do {
            _ = try await model.handle(.logout(walletId: walletId))
        } catch {
            problems.append(message(error))
        }
        do {
            try KeyStore.delete()
        } catch {
            problems.append(message(error))
        }
        error = problems.joined(separator: " ")
        state = nil
        busy = ""
        phases = []
        progress = nil
        syncFailure = nil
        sendSyncing = false
        sendSyncFailure = nil
        reviewWaiting = false
        sendOpenings += 1
        newWords = ""
        restoring = false
        open.removeAll()
        sheet = nil
        send = SendState()
        tab = .wallet
    }

    /// The Dust balance grows with time: the view is asked again while the Wallet screen shows and nothing runs.
    func refreshView() async {
        guard state != nil, busy.isEmpty, tab == .wallet else { return }
        let mine = session
        if let next = try? await model.handle(.view), busy.isEmpty, mine == session { take(next) }
    }

    /// Coming back to the app. The device locked meanwhile: the wallet was unlocked, and syncs as at an opening. Else,
    /// after a minute or more away, an incremental update (the files' tails, the scan, the private read of what it found
    /// once the delay has passed); not after Stop WebSocket, which asks for nothing on its own until Resync, nor while a
    /// request runs. Under a minute: nothing read. Then the socket again when the wallet followed as it left.
    func becameActive() async {
        let away = backgroundedAt.map { Date().timeIntervalSince($0) }
        let unlocked = lockedSinceActive
        backgroundedAt = nil
        lockedSinceActive = false
        guard let s = state else { return }
        let follows = resumeFollowing
        resumeFollowing = false
        let mine = session
        if unlocked {
            await run("Syncing…", .sync, in: mine)
        } else if let away, away >= Self.returnAfterSeconds, busy.isEmpty, s.view.socket?.state != .stopped || follows {
            await run("Updating…", .update, in: mine)
        }
        if follows { await run("", .follow, in: mine) }
    }

    /// Leaving the foreground: a socket does not live in the background, so following stops, to start again on return.
    func enteredBackground() async {
        backgroundedAt = Date()
        guard let s = state, s.view.following != nil else { return }
        resumeFollowing = true
        let mine = session
        if let next = try? await model.handle(.unfollow), mine == session { take(next) }
    }

    /// Stop WebSocket: the socket closes, and no sync runs on its own until Resync.
    func stopSocket() async {
        await run("", .unfollow)
    }

    /// Resync: what is missing first, by byte ranges from the counts held; the socket opens again after a sync that
    /// passed.
    func resync() async {
        let mine = session
        if await run("Syncing…", .sync, in: mine) { await run("", .follow, in: mine) }
    }

    func startRefreshing() {
        refresher?.invalidate()
        refresher = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshView() }
        }
    }

    func stopRefreshing() {
        refresher?.invalidate()
        refresher = nil
    }

    // MARK: - Config

    /// Save Changes (and Sync, with a wallet open): the configuration typed becomes the one in effect; an open wallet
    /// moves to it with the keys it holds.
    func applyConfig() async {
        draft.delay = max(0, draft.delay)
        // The choice to read unshielded tokens was made for the server the open wallet uses: a move to another server
        // turns it off, so the new server is not sent the address until the switch is turned on again.
        if let open = state?.view.server, !sameServer(draft.serverTrimmed, open) { draft.unshielded = false }
        config = draft
        config.save()
        notice = ""
        guard state != nil else {
            notice = "Saved."
            return
        }
        let c = config
        let mine = session
        guard await run("Applying the configuration…", .configure(server: c.serverTrimmed, options: c.walletOptions, persist: c.persist, scanner: c.scanner),
                        in: mine)
        else { return }
        guard await run("Syncing…", .sync, in: mine) else { return }
        await run("", c.follow ? .follow : .unfollow, in: mine)
        guard mine == session else { return }
        notice = "Saved and synced."
    }

    /// The switch of the Wallet screen's Unshielded tokens section: whether the wallet reads its unshielded outputs, which
    /// names its unshielded address to the server. It is saved at once, whatever Config's fields hold unsaved; the open
    /// wallet is opened again over the same store with the keys it holds (what it synced, its transfers and their marks
    /// kept, on the device or in memory), and syncs: turned on, that sync is its first read. When the wallet cannot be
    /// opened again, the switch goes back, so it never shows off while the wallet still reads.
    func setUnshielded(_ on: Bool) async {
        guard config.unshielded != on, !running else { return }
        config.unshielded = on
        draft.unshielded = on
        config.save()
        notice = ""
        guard let s = state else { return }
        let c = config
        let mine = session
        guard await run(on ? "Reading the unshielded tokens…" : "Applying the configuration…",
                        .configure(server: s.view.server, options: c.walletOptions, persist: c.persist, scanner: c.scanner, sameStore: true), in: mine)
        else {
            if mine == session {
                config.unshielded = !on
                draft.unshielded = !on
                config.save()
            }
            return
        }
        guard await run("Syncing…", .sync, in: mine) else { return }
        await run("", c.follow ? .follow : .unfollow, in: mine)
    }

    /// Whether two addresses name the same server, as the wallet takes them (with no "/" at the end).
    private func sameServer(_ a: String, _ b: String) -> Bool {
        func base(_ s: String) -> Substring { var t = Substring(s); while t.hasSuffix("/") { t.removeLast() }; return t }
        return base(a) == base(b)
    }

    /// The switch off, saved: no request names the wallet's unshielded address until it is turned on again.
    private func turnUnshieldedOff() {
        guard config.unshielded || draft.unshielded else { return }
        config.unshielded = false
        draft.unshielded = false
        config.save()
    }

    /// Config's defaults. The Wallet screen's switch to read unshielded tokens is not one of Config's settings and stays as
    /// it is, so it always says what the open wallet does; a move to another server at Save Changes turns it off.
    func restoreDefaults() {
        let unshielded = config.unshielded
        config = AppConfig.defaults
        config.unshielded = unshielded
        draft = config
        config.save()
        notice = "Default settings restored; an open wallet takes them at Save Changes and Sync."
    }

    /// A network picked brings its genesis with it.
    func pickNetwork(_ key: String) {
        draft.network = key
        draft.genesis = networks.first { $0.key == key }?.genesis ?? ""
    }

    /// Tests the address as typed, saved or not.
    func test(_ which: UrlKey) async {
        tests[which] = UrlTest(outcome: .running, text: "Testing…")
        let d = draft
        let genesis = d.genesis.trimmingCharacters(in: .whitespaces)
        let started = Date()
        do {
            let found: String
            switch which {
            case .server: found = try await AddressTests.server(d.server, genesis: genesis)
            case .node: found = try await AddressTests.node(d.node, genesis: genesis)
            }
            tests[which] = UrlTest(outcome: .ok, text: "Works (\(ms(Date().timeIntervalSince(started) * 1000))): \(found).")
        } catch {
            var reason = message(error)
            while reason.hasSuffix(".") { reason.removeLast() }
            tests[which] = UrlTest(outcome: .failed, text: "Failed: \(reason).")
        }
    }

    // MARK: - Receive and Send

    func openReceive() {
        sheet = .receive
    }

    /// Opens Send, and asks for a sync as opening the wallet does (specification 00072, FR-013; the web wallet's
    /// `act("sheet")`): a transfer is priced and proved from what that sync reads. Not while another request runs (a
    /// sync already under way, a Full Sync, an update): the review then waits for that one.
    func openSend() {
        send = SendState()
        sendSyncFailure = nil
        reviewWaiting = false
        sendOpenings += 1
        sheet = .send
        guard busy.isEmpty, state != nil, !sendSyncing else { return }
        sendSyncing = true
        let mine = session
        Task {
            let passed = await run("Syncing…", .sync, in: mine)
            guard mine == session else { return }
            sendSyncFailure = passed ? nil : error
            sendSyncing = false
        }
    }

    /// Review: checks the form, and shows the coins or outputs the transfer would spend and the change. While a request
    /// runs (the sync opening Send started, or another) it waits for it, so the coins it shows are that request's.
    func reviewSend() {
        guard sendSyncing || !busy.isEmpty else {
            reviewNow()
            return
        }
        guard !reviewWaiting else { return }
        reviewWaiting = true
        let opening = sendOpenings
        Task {
            while sendSyncing || !busy.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard opening == sendOpenings else { return }
            reviewWaiting = false
            if sheet == .send { reviewNow() }
        }
    }

    private func reviewNow() {
        guard let view = state?.view else { return }
        switch reviewSendForm(view, type: send.type, address: send.address, amountText: send.amount) {
        case let .failure(problem):
            send.problem = problem.text
        case let .success(review):
            send.problem = ""
            send.review = review
            send.reviewing = true
        }
    }

    func cancelReview() {
        send.reviewing = false
        send.review = nil
    }

    /// Max: every unit of the token the wallet can send now.
    func sendMax() {
        guard let view = state?.view else { return }
        send.amount = exactUnits(availableOf(view, choice: send.type), choiceToken(send.type).decimals)
    }

    // MARK: - what the screens read

    var view: WalletView? { state?.view }

    /// The last sync proper that passed: a read of where coins were spent, the tail reads and a step are reports too,
    /// and not syncs.
    var lastSyncReport: SyncReport? { state?.reports.last { isSyncProper($0) && $0.error == nil } }

    var running: Bool { !busy.isEmpty }

    /// Whether the open wallet has a Dust half, whose phases a sync runs: not one opened from a Zswap seed, nor with Dust
    /// off.
    var hasDust: Bool { state?.view.dust != nil }

    /// Whether the open wallet has nothing synced yet: after it is opened, after Full Sync's drop, or after a move to
    /// a server or a configuration whose storage holds nothing. The Wallet screen shows the first sync then, not
    /// balances of nothing.
    /// The unshielded rows count as something synced: a first sync whose shielded half failed still shows them.
    var nothingSynced: Bool {
        state.map { $0.view.shieldedHeight == nil && $0.view.served.shielded != false && $0.view.unshielded?.height == nil } ?? false
    }
}

/// An error in words: the app's own as they are, the Rust library's reason, and the wallet's as the web wallet writes
/// them (`Error: …`, `NetworkError: …`, `Refusal: …`).
func message(_ error: Error) -> String {
    switch error {
    case let e as ModelError: return e.description
    case let e as KeyStore.Failure: return e.description
    case let e as AddressTests.Failure: return e.description
    case let PsError.Failed(reason): return "Error: \(reason)"
    default: return describeError(error)
    }
}

/// Whether the app is in the foreground: written by the scene's changes on the main thread, read by the scan on the
/// wallet's.
final class ForegroundFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = true

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
