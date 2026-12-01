// The app's frame: the three screens of the web wallet (Wallet, Details, Config) as tabs, each under a bar with the
// Midnight mark, the app's name and the network, and the sync's status; Receive and Send at the foot while a wallet is
// open, and their sheets. While the app is not active (the app switcher, the background) a plain cover hides the
// screen, so the system's snapshot of it never holds a wallet's words.

import SwiftUI
import UmbraWallet

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $model.tab) {
            framed(.wallet) { WalletScreen() }
                .tabItem { Label("Wallet", systemImage: "wallet.pass") }
                .tag(Tab.wallet)
            framed(.details) { DetailsScreen() }
                .tabItem { Label("Details", systemImage: "list.bullet.rectangle") }
                .tag(Tab.details)
            framed(.config) { ConfigScreen() }
                .tabItem { Label("Config", systemImage: "gearshape") }
                .tag(Tab.config)
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .receive: ReceiveSheet()
            case .send: SendSheet()
            }
        }
        .overlay {
            if scenePhase != .active { PrivacyCover() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                model.startRefreshing()
                Task { await model.becameActive() }
            } else {
                model.stopRefreshing()
            }
        }
        .onAppear { model.startRefreshing() }
    }

    /// A screen in its navigation bar, with the context of its tab: the Wallet on the brand's blue, the Details light,
    /// the Config dark.
    private func framed<Content: View>(_ tab: Tab, @ViewBuilder _ content: () -> Content) -> some View {
        let scheme: ColorScheme = tab == .details ? .light : .dark
        let bar: Color = tab == .wallet ? Brand.blue : tab == .details ? Color(.systemGroupedBackground) : Brand.black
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
                .safeAreaInset(edge: .bottom) {
                    if model.state != nil { ActionBar(tab: tab) }
                }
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
