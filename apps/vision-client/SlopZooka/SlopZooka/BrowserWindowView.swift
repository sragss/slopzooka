import SwiftUI
import WebKit

struct BrowserWindowView: View {
    let previewID: String?

    @EnvironmentObject private var windows: WindowGateway
    @StateObject private var navigation = BrowserNavigation()
    @State private var contentWidth: CGFloat = 0

    var body: some View {
        Group {
            if let payload, let native = payload.nativeWindow {
                NativePreviewView(id: payload.id, payload: native, revision: windows.reloadToken(for: payload.id))
                    .id(payload.id)
            } else if let payload {
                browserContent(payload)
                    .overlay(alignment: .topLeading) {
                        if let status {
                            Text(status.text)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(status.color)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                                .padding(14)
                                .allowsHitTesting(false)
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
                    .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) {
                        if contentWidth > 0 {
                            HStack(spacing: 12) {
                                if let reference = windows.reference(for: payload.id) {
                                    WebPreviewHeader(reference: reference, title: windows.previewName(for: payload.id) ?? payload.title)
                                        .frame(maxWidth: .infinity)
                                } else {
                                    Spacer(minLength: 0)
                                }
                                browserControls(payload.id)
                            }
                            .padding(.horizontal, 14)
                            .frame(width: contentWidth)
                            .padding(.bottom, 20)
                        }
                    }
            } else {
                WindowRecoveryView(id: previewID)
            }
        }
    }

    @ViewBuilder
    private func browserContent(_ payload: PreviewWindowPayload) -> some View {
        if let url = payload.url {
            PreviewWebView(url: url, hostID: windows.reference(for: payload.id)?.hostID, certificateAuthority: payload.certificateAuthority,
                navigation: navigation,
                reloadToken: windows.previewContentRevision(for: payload.id),
                recovering: windows.isRecoveringPreviewConnection(id: payload.id),
                onConnectionFailure: { windows.recoverPreviewConnection(id: payload.id, revision: $0) },
                onConnected: { windows.previewNavigationSucceeded(id: payload.id, revision: $0) })
                .id(payload.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            ContentUnavailableView(
                "Invalid Preview URL",
                systemImage: "network.slash",
                description: Text("SlopZooka could not open the preview surface.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func browserControls(_ id: String) -> some View {
        HStack(spacing: 4) {
            browserButton("Back", symbol: "chevron.left", action: navigation.goBack)
                .disabled(!navigation.canGoBack)
            browserButton("Forward", symbol: "chevron.right", action: navigation.goForward)
                .disabled(!navigation.canGoForward)
            browserButton("Reload preview", symbol: "arrow.clockwise") { windows.reload(id: id) }
            browserButton("Close preview", symbol: "xmark") { windows.close(id: id) }
        }
        .fixedSize()
        .padding(3)
        .glassBackgroundEffect(in: Capsule())
    }

    private func browserButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        return Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.headline)
                .frame(width: 48, height: 48)
                .contentShape(.interaction, shape)
        }
        .buttonStyle(.plain)
        .contentShape(.hoverEffect, shape)
        .hoverEffect(.highlight)
        .help(title)
    }

    private var payload: PreviewWindowPayload? {
        guard let previewID else {
            return nil
        }

        return windows.previewPayload(for: previewID)
    }

    private var status: (text: String, color: Color)? {
        if let previewID, let error = windows.contentError(for: previewID) { return (error, .red) }
        if let previewID, windows.isRecoveringPreviewConnection(id: previewID),
            windows.previewContentRevision(for: previewID) != windows.reloadToken(for: previewID) {
            return ("Reconnecting to preview…", .secondary)
        }
        switch navigation.loadState {
        case .idle: return nil
        case .loading: return ("Loading Preview", .secondary)
        case .failed(let message): return (message, .red)
        }
    }
}

private struct WebPreviewHeader: View {
    let reference: WindowReference
    let title: String
    @EnvironmentObject private var client: CompanionClient
    @EnvironmentObject private var windows: WindowGateway
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let id = reference.window.id
        let owner = client.frontends(for: reference.hostID).frontends
            .first(where: { $0.id == reference.window.targetID })?.worktreeLabel
        HStack(spacing: 8) {
            if let owner {
                Text("\(owner.repo) / \(owner.worktree) /")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 260)
            }
            Text(title).lineLimit(1).frame(maxWidth: 220)
                .layoutPriority(1)
            NameEditorButton(title: title, isAvailable: phase == .active && windows.canRenamePreview(id),
                isPending: windows.isPreviewNamePending(id),
                save: { try windows.renamePreview(id: id, name: $0) })
        }
        .font(.system(size: 28, weight: .bold, design: .rounded))
        .padding(.leading, 18).padding(.trailing, 6)
        .frame(minHeight: 54)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

private struct PreviewWebView: UIViewRepresentable {
    let url: URL
    let hostID: String?
    let certificateAuthority: String?
    let navigation: BrowserNavigation
    let reloadToken: Int
    let recovering: Bool
    let onConnectionFailure: (Int) -> Void
    let onConnected: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(navigation: navigation, fallbackURL: url, reloadToken: reloadToken,
            certificateAuthority: certificateAuthority, hostID: hostID,
            onConnectionFailure: onConnectionFailure, onConnected: onConnected)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // Each frontend gets its own cookie store, including gateways on different ports of one host.
        configuration.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = context.coordinator
        navigation.attach(to: webView)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.previewTrust = PreviewTrust(endpoint: url, certificateAuthority: certificateAuthority)
        let revisionChanged = context.coordinator.reloadToken != reloadToken
        context.coordinator.reloadToken = reloadToken
        if context.coordinator.fallbackURL != url {
            context.coordinator.fallbackURL = url
            webView.load(URLRequest(url: url))
        } else if revisionChanged {
            // Reload the existing document and preserve its isolated cookies and navigation history.
            // A recovery re-enters through the gateway's GET bootstrap rather
            // than replaying the request that happened to fail.
            if recovering || webView.url == nil {
                webView.load(URLRequest(url: url))
            } else {
                webView.reload()
            }
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.navigation.detach(from: webView)
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil) // End timers, scripts and sockets on a retired route.
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let navigation: BrowserNavigation
        var fallbackURL: URL
        var reloadToken: Int
        var previewTrust: PreviewTrust?
        private var navigationRevision: Int
        private let onConnectionFailure: (Int) -> Void
        private let onConnected: (Int) -> Void
        private let log: AppLog

        init(navigation: BrowserNavigation, fallbackURL: URL, reloadToken: Int, certificateAuthority: String?, hostID: String?,
             onConnectionFailure: @escaping (Int) -> Void, onConnected: @escaping (Int) -> Void) {
            self.log = AppLog("preview-webview", fields: ["hostId": hostID ?? ""])
            self.navigation = navigation
            self.fallbackURL = fallbackURL
            self.reloadToken = reloadToken
            self.navigationRevision = reloadToken
            self.onConnectionFailure = onConnectionFailure
            self.onConnected = onConnected
            self.previewTrust = PreviewTrust(endpoint: fallbackURL, certificateAuthority: certificateAuthority)
        }

        func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let protection = challenge.protectionSpace
            guard protection.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                let previewTrust, previewTrust.matches(host: protection.host, port: protection.port)
            else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            guard let trust = protection.serverTrust, previewTrust.evaluate(trust) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            navigationRevision = reloadToken
            self.navigation.started(navigation, in: webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if self.navigation.isCurrent(navigation, in: webView) {
                self.navigation.finished(navigation, in: webView)
                onConnected(navigationRevision)
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) {
            fail(navigation, in: webView, error: error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            fail(navigation, in: webView, error: error)
        }

        private func fail(_ navigation: WKNavigation?, in webView: WKWebView, error: Error) {
            if self.navigation.finished(navigation, in: webView, error: error) {
                log.error("navigation.failed", error: error)
                if let urlError = error as? URLError, urlError.code == .cannotConnectToHost,
                    let failedURL = urlError.failingURL,
                    failedURL.scheme == fallbackURL.scheme,
                    failedURL.host?.lowercased() == fallbackURL.host?.lowercased(),
                    failedURL.port == fallbackURL.port {
                    onConnectionFailure(navigationRevision)
                }
            }
        }
    }
}
