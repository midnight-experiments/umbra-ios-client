// What VoiceOver says after the name of Receive and Send in the tab bar: that a tap opens a sheet over the screen shown.
// SwiftUI's `tabItem` hands the system's tab bar a title and an image only (an accessibility hint on its label does not
// reach the bar), so the hint is put on the tab bar's own items (`UITabBarItem.accessibilityHint`, which the bar's
// buttons read). It is put again whenever the entries change, as SwiftUI makes the items again then. The bar's buttons
// keep the role the system gives every entry of a tab bar ("tab"): their traits cannot be changed from the app.

import SwiftUI
import UIKit

struct TabBarHints: UIViewRepresentable {
    /// The hint of each entry, by its title.
    let hints: [String: String]
    /// Whether a wallet is open: Receive and Send come and go with it, and the hints are put again.
    let walletOpen: Bool

    func makeUIView(context: Context) -> HintsView {
        let view = HintsView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: HintsView, context: Context) {
        view.hints = hints
        view.apply()
    }

    final class HintsView: UIView {
        var hints: [String: String] = [:]

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        /// After SwiftUI's update of the tab bar, which may make its items again: on the next turn of the main queue.
        func apply() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                for bar in Self.tabBars(in: window) {
                    for item in bar.items ?? [] {
                        if let title = item.title, let hint = self.hints[title], item.accessibilityHint != hint { item.accessibilityHint = hint }
                    }
                }
            }
        }

        private static func tabBars(in view: UIView) -> [UITabBar] {
            if let bar = view as? UITabBar { return [bar] }
            return view.subviews.flatMap { tabBars(in: $0) }
        }
    }
}
