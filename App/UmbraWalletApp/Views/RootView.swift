// The app's frame: the three screens of the web wallet (Wallet, Details, Config) as tabs, each under a bar with the
// Midnight mark, the app's name and the network, and the sync's status; and their sheets. While a wallet is open the tab
// bar holds Receive and Send too, between the Wallet and Details: a tap opens its sheet over the screen shown, which
// does not change, and the entry is never selected (the tab bar's selection is caught before it reaches the screens);
// VoiceOver says so after its name (`TabBarHints`).
// While the app is not active (the app switcher, the background) a plain cover hides the screen, so the system's
// snapshot of it never holds a wallet's words. Leaving the foreground closes the WebSocket of the following; coming back
// syncs, then opens it again (`AppModel.enteredBackground`, `becameActive`). The scan is told of the background too: it
// does not use the GPU there.

import SwiftUI
import UmbraWallet

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var connector: ConnectorModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: selection) {
            framed(.wallet) { WalletScreen() }
                .tabItem { Label("Wallet", systemImage: "wallet.pass") }
                .tag(BarEntry.screen(.wallet))
            if model.state != nil {
                action
                    .tabItem { Label("Receive", systemImage: "arrow.down.circle") }
                    .tag(BarEntry.receive)
                action
                    .tabItem { Label("Send", systemImage: "arrow.up.circle") }
                    .tag(BarEntry.send)
            }
            framed(.details) { DetailsScreen() }
                .tabItem { Label("Details", systemImage: "list.bullet.rectangle") }
                .tag(BarEntry.screen(.details))
            framed(.config) { ConfigScreen() }
                .tabItem { Label("Config", systemImage: "gearshape") }
                .tag(BarEntry.screen(.config))
        }
        .background(TabBarHints(hints: Self.actionHints, walletOpen: model.state != nil).frame(width: 0, height: 0))
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .receive: ReceiveSheet()
            case .send: SendSheet()
            case .frames: FramesSheet()
            case .syncs: SyncsSheet()
            }
        }
        // A dApp from Config → dApps (spec 00099, Part 4): its session ends at Close, at a logout, with another wallet,
        // and at a change of network or server.
        .fullScreenCover(item: $connector.session) { session in
            DappModal(session: session) { connector.close() }
        }
        .onChange(of: model.state?.view.walletId) { _ in connector.walletChanged() }
        .onChange(of: model.config.network) { _ in connector.walletChanged() }
        .onChange(of: model.config.server) { _ in connector.walletChanged() }
        .overlay {
            if scenePhase != .active { PrivacyCover() }
        }
        .onChange(of: scenePhase) { phase in
            model.sceneChanged(foreground: phase != .background)
            if phase == .active {
                model.startRefreshing()
                Task { await model.becameActive() }
            } else {
                model.stopRefreshing()
                if phase == .background { Task { await model.enteredBackground() } }
            }
        }
        .onAppear { model.startRefreshing() }
    }

    /// The tab bar's selection: a screen becomes the one shown; Receive and Send open their sheets and leave the screen
    /// selected as it was.
    private var selection: Binding<BarEntry> {
        Binding(
            get: { .screen(model.tab) },
            set: { entry in
                switch entry {
                case let .screen(tab): model.tab = tab
                case .receive: model.openReceive()
                case .send: model.openSend()
                }
            })
    }

    /// What VoiceOver says of Receive and Send after their names: what a tap does (`TabBarHints`).
    static let actionHints = [
        "Receive": "Opens the Receive sheet over this screen. The screen does not change.",
        "Send": "Opens the Send sheet over this screen. The screen does not change.",
    ]

    /// What Receive's and Send's entries hold. It is never shown, as neither is ever selected; it has the colours of the
    /// screen shown, so the bar keeps them whatever the tab bar does with it.
    private var action: some View {
        let tab = model.tab
        return context(tab).background.ignoresSafeArea()
            .environment(\.colorScheme, context(tab).scheme)
            .toolbarBackground(context(tab).bar, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .toolbarColorScheme(context(tab).scheme, for: .tabBar)
    }

    /// A screen's context: the Wallet on the brand's blue, the Details light, the Config dark.
    private func context(_ tab: Tab) -> (scheme: ColorScheme, bar: Color, background: Color) {
        switch tab {
        case .wallet: return (.dark, Brand.blue, Brand.blue)
        case .details: return (.light, Color(.systemGroupedBackground), Color(.systemGroupedBackground))
        case .config: return (.dark, Brand.black, Brand.black)
        }
    }

    /// A screen in its navigation bar, with the context of its tab.
    private func framed<Content: View>(_ tab: Tab, @ViewBuilder _ content: () -> Content) -> some View {
        let (scheme, bar, _) = context(tab)
        return NavigationStack {
            content()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            HStack(spacing: 5) {
                                MidnightMark().fill(scheme == .dark ? Color.white : Color.black, style: FillStyle(eoFill: true)).frame(width: 15, height: 15)
                                Text("UmbraDB PIR Wallet").font(.subheadline.weight(.semibold)).lineLimit(1)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                            Text(networkLabel(model.view?.network ?? model.config.network))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier(model.tab == tab ? "network" : "network-\(tab.rawValue)")
                        }
                        .fixedSize()
                    }
                    ToolbarItem(placement: .navigationBarTrailing) { SyncStatusView(tab: tab) }
                }
                .toolbarBackground(bar, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(scheme, for: .navigationBar)
        }
        .environment(\.colorScheme, scheme)
        .toolbarBackground(bar, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .toolbarColorScheme(scheme, for: .tabBar)
    }
}

/// What the screen shows while the app is not active.
struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Brand.blue.ignoresSafeArea()
            MidnightMark().fill(.white, style: FillStyle(eoFill: true)).frame(width: 72, height: 72)
        }
    }
}
