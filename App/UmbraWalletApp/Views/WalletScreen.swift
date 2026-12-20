// The Wallet screen, on the brand's blue. With no wallet open, the first screen: Create new wallet and Restore wallet
// one over the other, Restore's field (its words one line of dots until its eye shows them, then as many lines as they
// take, up to its cap) with OK, Back and Paste under it, and the server's line at the foot. With a wallet open, as the
// web wallet's Wallet tab (`walletTab` in `src/ui/main.ts`), in its order: the coins seen and not fetched (with, while
// following with a sync every N heights, in how many blocks the fetch is due), a new wallet's 24 words (shown once),
// the Dust total with its chains on a tap (or, for a wallet opened from a Zswap seed, that it has no Dust key), a
// problem or a notice, one row a shielded token with its coins on a tap, a coin's details on a tap, and "Read where
// coins were spent"; then the unshielded tokens (`UnshieldedSection`): a switch, on from the first sync until it is
// turned off (a read names the wallet's unshielded address to the server), and with it on one row a token type with
// its outputs on a tap. A part the server does not serve says so in its place, and the others show. A wallet with nothing synced yet shows its first sync instead of balances of nothing: "Syncing", a
// bar of the sync's phases done and the phase under way, then the balances; or, when that sync failed, its reason and
// Try again.

import SwiftUI
import UmbraWallet

struct WalletScreen: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            if let state = model.state {
                if model.nothingSynced && (model.running || model.syncFailure != nil) {
                    if !model.newWords.isEmpty {
                        NewWordsSection().listRowBackground(Color.white.opacity(0.16))
                    }
                    FirstSyncSection(server: state.view.server).listRowBackground(Color.white.opacity(0.1))
                } else {
                    walletSections(state)
                }
            } else if model.launched {
                WelcomeSections()
            } else {
                // At launch, while the Keychain is read and a wallet it holds is opened; its first sync, if it has
                // nothing synced, shows as above once it is open.
                Section { ProgressView().frame(maxWidth: .infinity) }
                    .listRowBackground(Color.white.opacity(0.1))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Brand.blue.ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(.white)
    }

    @ViewBuilder
    private func walletSections(_ s: WalletState) -> some View {
        let v = s.view
        let row = Color.white.opacity(0.1)
        if let banner = PendingBanner(coins: v.pending, dust: v.dust?.pending ?? 0, readIn: v.readIn, following: v.following != nil) {
            banner.listRowBackground(Color.white.opacity(0.16))
        }
        if !model.newWords.isEmpty {
            NewWordsSection().listRowBackground(Color.white.opacity(0.16))
        }
        if v.dust != nil && v.served.dust == false {
            NotServedSection(title: "DUST", text: "This server does not serve mod-dust: no Dust is read, and no fee can be paid.", id: "dust-not-served")
                .listRowBackground(row)
        } else if let dust = v.dust {
            DustSection(dust: dust).listRowBackground(row)
        } else {
            NoDustSection().listRowBackground(row)
        }
        // A first sync whose shielded half failed while the unshielded read passed shows the unshielded rows, not the
        // first sync's failure: its reason stays here, beside them, until a sync passes, though the following started
        // after the sync clears the error.
        let problem = !model.error.isEmpty ? model.error
            : (v.shieldedHeight == nil && v.served.shielded != false ? model.syncFailure ?? "" : "")
        if !problem.isEmpty || !model.notice.isEmpty {
            Section {
                if !problem.isEmpty { Message(text: problem, onBlue: true) }
                if !model.notice.isEmpty { Message(text: model.notice, bad: false, onBlue: true) }
            }
            .listRowBackground(row)
        }
        TokensSection(view: v).listRowBackground(row)
        UnshieldedSection(view: v).listRowBackground(row)
    }
}

/// In place of a part the server does not serve: its name and what follows from its absence.
struct NotServedSection: View {
    let title: String
    let text: String
    let id: String

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                Text("Unavailable").font(.title3.weight(.semibold))
                Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id)
            }
            .padding(.vertical, 4)
        }
    }
}

/// A wallet's first sync, while it has nothing to show: "Syncing", a bar of the phases done of those a first sync runs,
/// the phase under way in words and which of them it is; when the sync failed, its reason and Try again, and no bar.
struct FirstSyncSection: View {
    @EnvironmentObject var model: AppModel
    /// The server the wallet syncs from.
    let server: String

    var body: some View {
        Section {
            if model.running {
                syncing(model.progress ?? .starting(dust: model.hasDust))
            } else {
                failed
            }
        }
    }

    private func syncing(_ p: SyncProgress) -> some View {
        let percent = Int((p.fraction * 100).rounded())
        let step = min(p.done + 1, p.total)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Syncing")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("first-sync-title")
            ProgressView(value: p.fraction)
                .tint(.white)
                .accessibilityLabel("The first sync")
                .accessibilityValue("\(percent) percent: \(p.step), step \(step) of \(p.total)")
                .accessibilityIdentifier("first-sync-bar")
            Text(p.step)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("first-sync-step")
            Text("Step \(step) of \(p.total). The balances show when the sync ends.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            Text("From \(server)")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 6)
    }

    private var failed: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The first sync failed")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("first-sync-failed")
            Message(text: model.syncFailure ?? "", onBlue: true, place: "first-sync")
            Text("Nothing of it was kept. The wallet syncs from \(server).")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again") { Task { await model.sync() } }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(Brand.blue)
                .controlSize(.large)
                .accessibilityIdentifier("first-sync-retry")
        }
        .padding(.vertical, 6)
    }
}

/// The first screen: a new wallet or a restored one, and where it would sync from.
struct WelcomeSections: View {
    @EnvironmentObject var model: AppModel
    @State private var secret = ""
    /// Restore's words show as dots, as a password field's do, until the eye shows them: hidden at each opening of the
    /// screen.
    @State private var wordsHidden = true
    @FocusState private var fieldFocused: Bool
    /// The room the eye takes at the field's trailing edge, so no word runs under it; it grows with the text size.
    @ScaledMetric(relativeTo: .body) private var eyeRoom: CGFloat = 38
    /// The width the words are laid out in, read from the field's frame.
    @State private var wordsWidth: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Section {
            if model.restoring { restore } else { choice }
            if model.running { Text(model.busy).font(.callout) }
            if !model.error.isEmpty { Message(text: model.error, onBlue: true) }
        } footer: {
            // The server's line at the foot, with a link to Config.
            Text(serverLine)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .tint(.white)
                .environment(\.openURL, OpenURLAction { _ in
                    model.tab = .config
                    return .handled
                })
                .accessibilityIdentifier("server-line")
        }
        .listRowBackground(Color.white.opacity(0.1))
    }

    private var serverLine: AttributedString {
        var line = AttributedString("Server \(model.config.serverTrimmed) on \(networkLabel(model.config.network)). Change it in ")
        var link = AttributedString("Config")
        link.link = URL(string: "umbra-wallet:config")
        link.underlineStyle = .single
        line.append(link)
        line.append(AttributedString("."))
        return line
    }

    private var choice: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your wallet").font(.title2.weight(.semibold))
            Button {
                Task { await model.createWallet() }
            } label: {
                Text("Create new wallet").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.white)
            .foregroundStyle(Brand.blue)
            .accessibilityIdentifier("create-wallet")
            Button {
                model.choose(restoring: true)
                wordsHidden = true
                fieldFocused = true
            } label: {
                Text("Restore wallet").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("restore-wallet")
        }
        .controlSize(.large)
        .disabled(model.running)
        .padding(.vertical, 6)
    }

    private var restore: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Restore wallet").font(.title2.weight(.semibold))
            Text("Type or paste your wallet's words. They are kept in this device's Keychain only: never in a file, a log or a request.")
                .font(.footnote).foregroundStyle(.white.opacity(0.75))
            Text("Mnemonic (12 to 24 words)").font(.subheadline.weight(.medium))
            wordsField
                // The box is as high as its text: one line while hidden; while shown, one line when empty and a line
                // more for each line of words, up to the cap, then the words scroll inside. The buttons under it move
                // with it.
                .frame(height: wordsFieldHeight)
                .background(GeometryReader { Color.clear.preference(key: WordsWidth.self, value: $0.size.width) })
                .onPreferenceChange(WordsWidth.self) { wordsWidth = $0 }
                .padding(Self.boxPadding)
                .padding(.trailing, eyeRoom)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Brand.deepBlue.opacity(0.35)))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.35)))
                .overlay(alignment: .topTrailing) { eye }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("words-box")
                .privacySensitive()
            HStack {
                Button {
                    // The field is emptied as soon as the words are handed to the model.
                    let words = secret
                    secret = ""
                    fieldFocused = false
                    Task { await model.restore(words) }
                } label: {
                    Text("OK").frame(minWidth: 64)
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(Brand.blue)
                .accessibilityIdentifier("open-wallet")
                Button("Back") {
                    secret = ""
                    model.choose(restoring: false)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("back")
                Spacer()
                PasteButton(payloadType: String.self) { strings in
                    guard let text = strings.first else { return }
                    Task { @MainActor in
                        secret = text
                        // Words pasted are not left on the pasteboard.
                        UIPasteboard.general.items = []
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("paste-words")
            }
            .controlSize(.large)
        }
        .disabled(model.running)
        .padding(.vertical, 6)
    }

    /// The words, hidden or shown, one binding for both: a secure field while hidden (one line of dots, nothing to copy,
    /// nothing read out by VoiceOver), the text editor while shown, as high as its lines up to the cap. Neither
    /// capitalises, corrects or suggests a word.
    ///
    /// iOS takes a secure field for a password: with no content type (SwiftUI sets none), or any other than a one-time
    /// code, the keyboard offers Passwords, to fill it from the Keychain (seen on iOS 26.3). The one-time code's type
    /// takes that offer away; what it may offer instead is a security code just received in Messages or Mail. The app
    /// has no associated domain, without which iOS neither offers to save what such a field holds nor suggests a strong
    /// password for it.
    @ViewBuilder
    private var wordsField: some View {
        if wordsHidden {
            SecureField(text: $secret, prompt: Text("")) { Text("Mnemonic") }
                .textFieldStyle(.plain)
                .textContentType(.oneTimeCode)
                .focused($fieldFocused)
                .font(Font(wordsFont))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                // Where the text editor's first line starts.
                .padding(.horizontal, Self.editorInset.width)
                .accessibilityIdentifier("mnemonic-field")
        } else {
            TextEditor(text: $secret)
                .focused($fieldFocused)
                .font(Font(wordsFont))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("mnemonic-field")
        }
    }

    /// The text editor's room around its text: 5 points at each side of a line, 8 above the first line and below the last.
    private static let editorInset = CGSize(width: 5, height: 8)
    /// The box's room around the field, at each side.
    private static let boxPadding: CGFloat = 6

    /// The words' font at a text size: the body style's size, monospaced. A font of UIKit's, so that its line height is
    /// known.
    private static func wordsFont(_ size: DynamicTypeSize) -> UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize,
                                           weight: .regular)
    }

    private var wordsFont: UIFont { Self.wordsFont(dynamicTypeSize) }

    /// The most the box grows to while the words are shown: 120 points at the default text size; at another, the
    /// field's part of it scaled as the font's line is.
    private var wordsCap: CGFloat {
        let field = 120 - 2 * Self.boxPadding
        return 2 * Self.boxPadding + field * wordsFont.lineHeight / Self.wordsFont(.large).lineHeight
    }

    /// The field's height: one line while hidden, whatever it holds; while shown, the lines the words take at the field's
    /// width (one when empty, and one more after a last line break), up to the cap less the box's padding.
    private var wordsFieldHeight: CGFloat {
        let font = wordsFont
        func height(_ lines: Int) -> CGFloat { (2 * Self.editorInset.height + CGFloat(lines) * font.lineHeight).rounded(.up) }
        guard !wordsHidden, wordsWidth > 2 * Self.editorInset.width else { return height(1) }
        let text = secret.isEmpty || secret.hasSuffix("\n") ? secret + " " : secret
        let used = (text as NSString).boundingRect(
            with: CGSize(width: wordsWidth - 2 * Self.editorInset.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil)
        let lines = max(1, Int((used.height / font.lineHeight).rounded()))
        return min(height(lines), wordsCap - 2 * Self.boxPadding)
    }

    /// The eye at the field's trailing edge: shows the words, or hides them again, keeping what was typed or pasted. The
    /// field shown in place of the other does not take the keyboard; a tap on it does.
    private var eye: some View {
        Button {
            wordsHidden.toggle()
        } label: {
            // Both symbols drawn, one of them transparent: the eye's frame is the same in both states at every text
            // size (`eye.slash` is the taller one).
            ZStack {
                Image(systemName: "eye").opacity(wordsHidden ? 1 : 0)
                Image(systemName: "eye.slash").opacity(wordsHidden ? 0 : 1)
            }
            .font(.body)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
        .accessibilityLabel(wordsHidden ? "Show the words" : "Hide the words")
        .accessibilityIdentifier("words-eye")
    }
}

/// The width Restore's field lays its words out in.
private struct WordsWidth: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The banner of incoming coins: the scan of a height's entries (a topic's message, or the files' tails) found an output
/// of this wallet's, or a sync left one unread. Its record, the amount with it, comes with the private read of an update,
/// after the delay set in Config, or with a sync the user asks for (this banner's Sync now).
///
/// With that read due (the delay passed, or a delay of 0) and the wallet following new heights, the wallet makes it on
/// its own at once: the banner says it is reading and offers no button, for the moment the read takes. If the coin is
/// still unread `Self.readWait` seconds later (a server that does not answer, a read that failed), the banner offers
/// Sync now again.
struct PendingBanner: View {
    @EnvironmentObject var model: AppModel
    let coins: Int
    let dust: Int
    /// Blocks left before the private read; nil when not known.
    let left: Int?
    /// Whether the wallet follows new heights, and so makes the private read on its own when it is due.
    let following: Bool
    /// Whether a read that was due has not come within `Self.readWait` seconds of the banner showing it as under way.
    @State private var late = false

    /// How long the banner says the wallet is reading before it offers Sync now again, in seconds.
    static let readWait: Double = ProcessInfo.processInfo.arguments.contains("-UmbraUITestShortReadWait") ? 3 : 20

    /// Nil when no coin is incoming.
    init?(coins: Int, dust: Int, readIn: Int?, following: Bool) {
        if coins + dust == 0 { return nil }
        self.coins = coins
        self.dust = dust
        left = readIn
        self.following = following
    }

    /// Whether the wallet is making the private read on its own now.
    private var reading: Bool { left == 0 && following && !late }

    /// When its amount comes.
    private var when: String {
        let one = coins + dust == 1
        let its = one ? "its amount" : "their amounts"
        if reading { return "reading \(its) privately…" }
        guard let left else { return "Sync now reads \(its)." }
        if left > 0 { return "an update reads \(its) privately in \(plural(left, "block")), or Sync now at once." }
        if late { return "\(its) \(one ? "is" : "are") not read yet. Sync now reads \(one ? "it" : "them")." }
        return "the next update reads \(its) privately, or Sync now."
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                let what = [coins > 0 ? plural(coins, "incoming coin") : "", dust > 0 ? plural(dust, "incoming Dust coin") : ""].filter { !$0.isEmpty }
                    .joined(separator: " and ")
                Text(what).font(.headline)
                    .accessibilityIdentifier("pending-what")
                Text("Seen on the chain by this device's scan; \(when)")
                    .font(.footnote)
                    .accessibilityIdentifier("pending-when")
                if !reading {
                    Button(model.running ? "Syncing…" : "Sync now") { Task { await model.sync() } }
                        .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(Brand.blue)
                        .disabled(model.running)
                        .accessibilityIdentifier("pending-sync")
                }
            }
            .padding(.vertical, 4)
            // A read that is due and under way: if the coin is still here after the wait, Sync now is offered again.
            .task(id: "\(coins) \(dust) \(left == 0 && following)") {
                late = false
                guard left == 0, following else { return }
                try? await Task.sleep(nanoseconds: UInt64(Self.readWait * 1_000_000_000))
                if !Task.isCancelled { late = true }
            }
        }
    }
}

/// A new wallet's 24 words, shown once, until "I saved them".
struct NewWordsSection: View {
    @EnvironmentObject var model: AppModel
    @State private var copied = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("Your new wallet's 24 words").font(.headline)
                Text("Write them down now. Only this device's Keychain keeps them: after Logout, or on another device, this wallet opens only from them.")
                    .font(.footnote)
                Text(model.newWords)
                    .font(.callout.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
                    .accessibilityIdentifier("new-words")
                HStack {
                    Button(copied ? "Copied" : "Copy") {
                        model.copy(model.newWords, secret: true)
                        copied = true
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("copy-words")
                    Button("I saved them") { model.hideWords() }
                        .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(Brand.blue)
                        .accessibilityIdentifier("hide-words")
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// The Dust total, and its chains on a tap.
struct DustSection: View {
    @EnvironmentObject var model: AppModel
    let dust: DustView

    var body: some View {
        Section {
            Fold(key: "dust") {
                VStack(alignment: .leading, spacing: 2) {
                    Text("DUST").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(units(dust.balance, 15))
                            .font(.system(size: 34, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .accessibilityIdentifier("dust-balance")
                        Text("DUST").font(.callout.weight(.medium))
                    }
                    Text(plural(dust.chains.count, "chain")).font(.footnote).foregroundStyle(.white.opacity(0.75))
                }
                .padding(.vertical, 4)
            } content: {
                if dust.chains.isEmpty {
                    Text("No Dust chain found. Dust comes from Night registered for it.").font(.footnote)
                } else {
                    ForEach(dust.chains, id: \.index) { c in chainRow(c) }
                }
                Text("Valued at \(clockOf(dust.at)) UTC; synced to height \(dust.height.map(int) ?? "–"), era from \(dust.eraFirstHeight.map(int) ?? "–").")
                    .font(.footnote).foregroundStyle(.white.opacity(0.75))
            }
        }
    }

    private func chainRow(_ c: ChainView) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Pair(name: "First coin", value: int(c.index))
            Pair(name: "Night", value: units(c.nightValue, 6))
            HStack {
                Text("Night state").foregroundStyle(.secondary)
                Spacer()
                if let spent = c.nightSpentTime, let seconds = Double(spent) {
                    Badge(text: "spent \(String(isoString(milliseconds: Int64(seconds * 1000)).prefix(10)))")
                } else {
                    Badge(text: "unspent", tone: .success)
                }
            }
            .font(.callout)
            Pair(name: "Coin now at", value: int(c.position))
            Pair(name: "Fees paid", value: String(c.steps))
            HStack {
                Text("Check").foregroundStyle(.secondary)
                Spacer()
                Badge(text: c.status, tone: c.status == "checked" ? .success : .warning)
            }
            .font(.callout)
            Pair(name: "Worth, DUST", value: units(c.value, 15))
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("chain-\(c.index)")
    }
}

/// In place of the Dust total, for a wallet with no Dust key (one opened from a Zswap seed): what it does not do.
struct NoDustSection: View {
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text("DUST").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                Text("This wallet has no Dust key: it was opened from a Zswap seed, which holds shielded keys only. Its Dust is not read, and it cannot pay a fee.")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("no-dust")
            }
            .padding(.vertical, 4)
        }
    }
}

/// One row a shielded token: its unspent balance; its coins on a tap, one line each; a coin's details on a tap.
struct TokensSection: View {
    @EnvironmentObject var model: AppModel
    let view: WalletView

    var body: some View {
        let types = view.coins.reduce(into: [String]()) { if !$0.contains($1.type) { $0.append($1.type) } }
        let unreadSpends = view.coins.contains { $0.spent && $0.spentHeight == nil }
        Section {
            if view.served.shielded == false {
                Text("Unavailable").font(.title3.weight(.semibold))
                Text("This server does not serve mod-shielded.").font(.footnote).foregroundStyle(.white.opacity(0.8))
                    .accessibilityIdentifier("shielded-not-served")
            } else if types.isEmpty {
                Text("No shielded coin found\(view.shieldedHeight == nil ? " yet" : "").").font(.callout).foregroundStyle(.white.opacity(0.8))
                    .accessibilityIdentifier("no-coins")
            }
            ForEach(types, id: \.self) { type in tokenRow(type) }
            if unreadSpends {
                Button("Read where coins were spent") { Task { await model.readSpendPlaces() } }
                    .disabled(model.running)
                    .accessibilityHint("Reads the nullifier table: it shows the server that this wallet holds a spent coin")
            }
        } header: {
            Text("Shielded tokens").font(.headline).foregroundStyle(.white).textCase(nil)
        }
    }

    private func tokenRow(_ type: String) -> some View {
        let t = tokenOf(type)
        let coins = view.coins.filter { $0.type == type }
        let unspent = coins.filter { !$0.spent }
        let balance = unspent.reduce("0") { addDecimal($0, $1.value) }
        return Fold(key: type) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.symbol).font(.headline)
                    Text("\(plural(unspent.count, "coin"))\(coins.count > unspent.count ? ", \(int(coins.count - unspent.count)) spent" : "")")
                        .font(.caption).foregroundStyle(.white.opacity(0.75))
                }
                Spacer(minLength: 8)
                Text(units(balance, t.decimals)).font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("token-\(t.symbol)")
        } content: {
            ForEach(coins, id: \.commitment) { c in coinRow(c, decimals: t.decimals) }
            Pair(name: "Token type", value: type, mono: true, long: true)
        }
    }

    private func coinRow(_ c: CoinView, decimals: Int) -> some View {
        Fold(key: "coin:\(c.commitment)") {
            HStack {
                Text(units(c.value, decimals)).font(.callout.monospacedDigit())
                Spacer()
                if c.spent {
                    Badge(text: "spent")
                } else if c.sentIn != nil {
                    Badge(text: "sent, not seen yet", tone: .warning)
                } else {
                    Badge(text: "unspent", tone: .success)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("coin-\(c.position)")
        } content: {
            Pair(name: "Position", value: int(c.position))
            if c.spent {
                Pair(name: "Spent at", value: c.spentHeight.map { "height \(int($0))" } ?? "height not read yet")
            }
            Pair(name: "Path", value: c.spent ? "–" : c.pathHeight.map { "to the root of \(int($0))\(c.groupReadFull ? "" : " (group still filling)")" }
                ?? "group not read yet")
            Pair(name: "Commitment", value: c.commitment, mono: true, long: true)
        }
    }
}

/// The unshielded tokens (the web wallet's `unshieldedCard`), behind a switch the web wallet does not have: a read of
/// them names the wallet's unshielded address to the server. They are read from the first sync until the switch turns
/// that off, and the section says what the server learns. With it on: one row a token type with its balance (the sum of the outputs with
/// no spent height) and its outputs on a tap, an output's other figures on a tap; in place of the rows, that the server
/// does not serve them or that the last read failed. A wallet opened from a Zswap seed has no unshielded key, and no
/// switch.
struct UnshieldedSection: View {
    @EnvironmentObject var model: AppModel
    let view: WalletView

    var body: some View {
        Section {
            if view.addresses.unshielded == nil {
                Text("This wallet has no unshielded key: it was opened from a Zswap seed, which holds shielded keys only.")
                    .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("no-unshielded-key")
            } else {
                Toggle(isOn: Binding(get: { model.config.unshielded }, set: { on in Task { await model.setUnshielded(on) } })) {
                    Text("Read unshielded tokens")
                }
                .tint(Brand.success)
                .disabled(model.running)
                .accessibilityIdentifier("unshielded-switch")
                if !model.config.unshielded {
                    Text("Off: nothing is asked about them. Turned on, each read names this wallet's unshielded address to the server "
                        + "\(view.server), in the clear: the server learns that this device holds that address. The address and its outputs are "
                        + "public on chain. Nothing of the shielded tokens or the Dust is in those requests.")
                        .font(.footnote).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("unshielded-off")
                } else if let u = view.unshielded {
                    rows(u)
                }
            }
        } header: {
            Text("Unshielded tokens").font(.headline).foregroundStyle(.white).textCase(nil)
        }
    }

    @ViewBuilder
    private func rows(_ u: UnshieldedView) -> some View {
        let types = u.outputs.reduce(into: [String]()) { if !$0.contains($1.type) { $0.append($1.type) } }
        if u.served == false {
            Text("This server does not serve unshielded tokens (its module mod-unshielded answers not found). The shielded tokens and the Dust "
                + "are not affected.\(u.outputs.isEmpty ? "" : " The outputs below are what an earlier read held.")")
                .font(.footnote).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("unshielded-not-served")
        } else if let problem = u.problem {
            Message(text: "The unshielded outputs could not be read: \(problem)\(u.height.map { ". The outputs below are of height \(int($0))" } ?? "").",
                    onBlue: true, place: "unshielded")
        } else if u.height == nil {
            Text("Not read yet: a sync reads them.").font(.footnote).foregroundStyle(.white.opacity(0.8))
                .accessibilityIdentifier("unshielded-not-read")
        }
        if let height = u.height, types.isEmpty, u.served != false {
            Text("No unshielded output of this wallet's address at height \(int(height)).").font(.callout).foregroundStyle(.white.opacity(0.8))
                .accessibilityIdentifier("no-outputs")
        }
        ForEach(types, id: \.self) { type in tokenRow(u, type) }
        if u.served != false && u.problem == nil, let height = u.height {
            // The last read that passed, and the height the rows are at now (frames may have moved it since).
            Text(lastRead(u, height)).font(.caption).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("unshielded-wallet-read")
        }
        if u.served == true && u.topic == .refused {
            Text("The server refused the topic of new outputs: they are read again about every 10 seconds, and at each sync.")
                .font(.footnote).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("unshielded-topic-refused")
        }
        Text("On: the server \(view.server) is asked for this wallet's unshielded address, in the clear.")
            .font(.caption).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("unshielded-on")
    }

    /// "Read at 12:00:00 UTC, at height N", or that the rows came from an earlier session; and whether new heights keep
    /// them current.
    private func lastRead(_ u: UnshieldedView, _ height: Int) -> String {
        var out = u.lastRead.map { "Read at \(clockOf($0.at)) UTC, at height \(int($0.read.height))." }
            ?? "Held from an earlier session, at height \(int(height)); not read yet in this one."
        if let read = u.lastRead, height != read.read.height { out += " Now at height \(int(height))." }
        if u.inStep { out += " New heights keep them current." }
        return out
    }

    private func tokenRow(_ u: UnshieldedView, _ type: String) -> some View {
        let t = unshieldedTokenOf(type)
        let outputs = u.outputs.filter { $0.type == type }
        let unspent = outputs.filter { !$0.spent }
        let pending = unspent.filter { $0.sentIn != nil }
        let balance = u.balances.first { $0.type == type }?.value ?? "0"
        return Fold(key: "u:\(type)") {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.symbol).font(.headline)
                    Text("\(plural(unspent.count, "output"))\(outputs.count > unspent.count ? ", \(int(outputs.count - unspent.count)) spent" : "")"
                        + (pending.isEmpty ? "" : ", \(int(pending.count)) sent and not seen yet"))
                        .font(.caption).foregroundStyle(.white.opacity(0.75))
                }
                Spacer(minLength: 8)
                Text(units(balance, t.decimals)).font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("unshielded-token-\(t.symbol)")
        } content: {
            ForEach(outputs, id: \.key) { o in outputRow(o, decimals: t.decimals) }
            Pair(name: "Token type", value: type, mono: true, long: true)
        }
    }

    private func outputRow(_ o: UnshieldedOutputView, decimals: Int) -> some View {
        Fold(key: "output:\(o.key)") {
            HStack {
                Text(units(o.value, decimals)).font(.callout.monospacedDigit())
                Spacer()
                if o.spent {
                    Badge(text: "spent")
                } else if o.sentIn != nil {
                    Badge(text: "sent, not seen yet", tone: .warning)
                } else {
                    Badge(text: "unspent", tone: .success)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("output-\(o.key)")
        } content: {
            Pair(name: "Created at", value: "height \(int(o.height)), transaction \(int(o.txIndex))")
            if let time = o.blockTime {
                Pair(name: "Block time", value: "\(time.prefix(19).replacingOccurrences(of: "T", with: " ")) UTC")
            }
            if let spent = o.spentHeight {
                Pair(name: "Spent at", value: "height \(int(spent)), transaction \(int(o.spentTransaction ?? 0))")
            }
            Pair(name: "Output", value: "number \(int(o.outputNo)) of the intent")
            Pair(name: "Intent hash", value: o.intentHash, mono: true, long: true)
        }
    }
}

extension UnshieldedOutputView {
    /// What names the output: its intent's hash and its number in it.
    var key: String { "\(intentHash)/\(outputNo)" }
}
