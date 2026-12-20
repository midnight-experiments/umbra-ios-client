// The dApp modal (spec 00099, Part 4): the page in a `WKWebView` over the whole screen, with a fixed bar at the bottom
// that shows the page's address and a Close button; no address field, no tabs. The connector's script is injected at
// document start in the main frame (`ConnectorScript`), and its calls reach the session (`DappSession`) through the
// message handler with a reply. The page keeps its storage in the app's default website data store, by origin.
//
// An approval shows as a sheet over the page, one at a time, with the page's origin, what the call does, and Approve
// and Refuse; it cannot be swiped away. Closing the modal ends the session. Away from the foreground the modal shows
// the wallet's privacy cover, as the wallet's own screens do.

import SwiftUI
import UmbraWallet
import WebKit

struct DappModal: View {
    @ObservedObject var session: DappSession
    @ObservedObject var approvals: ApprovalQueue
    let close: () -> Void
    @Environment(\.scenePhase) private var scenePhase

    init(session: DappSession, close: @escaping () -> Void) {
        self.session = session
        approvals = session.approvals
        self.close = close
    }

    var body: some View {
        VStack(spacing: 0) {
            DappWebView(session: session)
            Divider()
            HStack(spacing: 12) {
                Image(systemName: session.shown.hasPrefix("https://") ? "lock.fill" : "network")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(session.shown)
                    .font(.footnote.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("dapp-address")
                Button("Close", action: close)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("dapp-close")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .sheet(item: Binding(get: { approvals.head }, set: { _ in })) { request in
            ApprovalSheet(request: request, behind: approvals.behind) { approve in approvals.decide(request.id, approve: approve) }
                .overlay { if scenePhase != .active { PrivacyCover() } }
        }
        // The app switcher's picture shows the cover, as for the wallet's own screens.
        .overlay { if scenePhase != .active { PrivacyCover() } }
    }
}

/// An approval: the page's origin, what the call does, and the user's choice.
struct ApprovalSheet: View {
    let request: ApprovalRequest
    let behind: Int
    let decide: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title).font(.title2.weight(.semibold)).accessibilityIdentifier("approval-title")
            Text(request.origin).font(.callout.monospaced()).foregroundStyle(.secondary).accessibilityIdentifier("approval-origin")
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(request.lines.enumerated()), id: \.offset) { i, line in
                        Text(line).font(.body).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("approval-line-\(i)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if behind > 0 {
                Text("\(plural(behind, "more approval")) waiting after this one.").font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button(role: .cancel) { decide(false) } label: { Text("Refuse").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large).accessibilityIdentifier("approval-refuse")
                Button { decide(true) } label: { Text("Approve").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("approval-approve")
            }
        }
        .padding(20)
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled()
    }
}

/// The page's web view, its script and its message handler.
struct DappWebView: UIViewRepresentable {
    let session: DappSession

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: ConnectorScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        controller.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: ConnectorScript.handler)
        configuration.userContentController = controller
        configuration.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = false
        #if DEBUG
        if #available(iOS 16.4, *) { web.isInspectable = true }
        #endif
        context.coordinator.watch(web)
        session.webView = web
        web.load(URLRequest(url: session.address))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        web.stopLoading()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.configuration.userContentController.removeAllUserScripts()
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
        private weak var session: DappSession?
        private var watching: NSKeyValueObservation?

        init(_ session: DappSession) { self.session = session }

        func watch(_ web: WKWebView) {
            watching = web.observe(\.url, options: [.new]) { [weak self] web, _ in
                Task { @MainActor in self?.session?.showAddress(web.url) }
            }
        }

        func stop() {
            watching = nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
            guard let session, message.webView === session.webView else {
                replyHandler(connectorReply(.failure(ConnectorError(.disconnected, "the wallet's page for this dApp closed"))), nil)
                return
            }
            session.received(message, reply: replyHandler)
        }

        /// A navigation's identity, for the gate (WebKit can report one without its object).
        private func key(_ navigation: WKNavigation?) -> AnyHashable {
            navigation.map { AnyHashable(ObjectIdentifier($0)) } ?? AnyHashable("none")
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            session?.navigationStarted(key(navigation))
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            session?.navigationEnded(key(navigation), committed: true)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            session?.navigationEnded(key(navigation), committed: false)
        }

        /// Pages open in this view; a link meant for a new window opens here too.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
                decisionHandler(.cancel)
                return
            }
            let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
            decisionHandler(["http", "https", "about", "data", "blob"].contains(scheme) ? .allow : .cancel)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            // The page's process ended (iOS reclaimed it): its document is gone; the page loads again.
            session?.navigationStarted("process ended")
            session?.navigationEnded("process ended", committed: true)
            webView.reload()
        }
    }
}
