import SwiftUI
import WebKit

struct ThreadWindowView: View {
    let id: String?
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @State private var controls = ThreadWindowControls()

    var body: some View {
        if let id, let target = windows.threadTarget(for: id),
            let entry = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "thread") {
            ThreadWebViewer(entry: entry, target: target, client: client, controls: controls)
                .overlay {
                    if controls.needsApproval {
                        WindowAttentionBorder()
                    }
                }
                .ignoresSafeArea()
                .ornament(attachmentAnchor: .scene(.topTrailing), contentAlignment: .bottomTrailing) {
                    threadControls
                        .padding(.bottom, 12)
                        .padding(.trailing, 12)
                }
        } else {
            WindowRecoveryView(id: id)
        }
    }

    private var threadControls: some View {
        HStack(spacing: 10) {
            Label {
                Text(controls.needsApproval ? "Needs approval" : controls.status.title)
            } icon: {
                if controls.needsApproval {
                    Image(systemName: "bell.badge.fill")
                } else {
                    Circle()
                        .fill(controls.status == .live ? Color.green : Color.secondary)
                        .frame(width: 6, height: 6)
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(controls.needsApproval ? Color.orange : Color.secondary)
            Button {
                controls.toggleDetails()
            } label: {
                Label("Details", systemImage: "sidebar.right")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .background(.primary.opacity(controls.detailsOpen ? 0.12 : 0), in: Capsule())
                    .contentShape([.interaction, .hoverEffect], Capsule())
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .disabled(!controls.canShowDetails)
            .accessibilityValue(controls.detailsOpen ? "Shown" : "Hidden")
            Button(action: windows.openLauncher) {
                Label("Open Launcher", systemImage: "square.grid.2x2")
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .accessibilityLabel("Open Launcher")
        }
        .padding(.leading, 14)
        .padding(4)
        .glassBackgroundEffect(in: Capsule())
    }

}

/// The transcript owns panel state. This is the native projection for one window.
@MainActor
@Observable
private final class ThreadWindowControls {
    enum Status: String {
        case connecting, reconnecting, live, ready, saved

        var title: String {
            switch self {
            case .connecting: "Connecting"
            case .reconnecting: "Reconnecting"
            case .live: "Live"
            case .ready: "Connected"
            case .saved: "Saved history"
            }
        }
    }

    var status: Status = .connecting
    var hasPendingApproval = false
    var detailsOpen = false
    var canShowDetails = false
    @ObservationIgnored weak var view: WKWebView?

    var needsApproval: Bool { hasPendingApproval && (status == .live || status == .ready) }
    func toggleDetails() {
        guard canShowDetails else { return }
        view?.evaluateJavaScript("window.dispatchEvent(new Event('slz-toggle-thread-details'))", completionHandler: nil)
    }

    func reset() {
        status = .connecting
        detailsOpen = false
        canShowDetails = false
    }
}

/// Handles only the bundled transcript document and its active thread identity.
/// The browser never receives credentials or an arbitrary request capability.
private struct ThreadWebViewer: UIViewRepresentable {
    let entry: URL
    let target: ThreadWindowTarget
    let client: CompanionClient
    let controls: ThreadWindowControls

    func makeCoordinator() -> Controller {
        Controller(entry: entry, target: target, client: client, controls: controls)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "thread")
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: "slz-thread-preview")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .systemBackground
        web.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.attach(web)
        web.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        return web
    }
    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Controller) {
        coordinator.detach(view)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "thread", contentWorld: .page)
        view.stopLoading()
        view.navigationDelegate = nil
    }

    @MainActor
    final class Controller: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply, WKURLSchemeHandler {
        private let entry: URL
        private let target: ThreadWindowTarget
        private let client: CompanionClient
        private let controls: ThreadWindowControls
        private weak var view: WKWebView?
        private var previewDocuments: [String: Data] = [:]
        private var approvalObservation = ThreadApprovalObservation()
        private var snapshotRequest = 0
        private let approvalSound = WindowNotificationSound(log: AppLog("thread-approval-sound"))

        init(entry: URL, target: ThreadWindowTarget, client: CompanionClient, controls: ThreadWindowControls) {
            self.entry = entry
            self.target = target
            self.client = client
            self.controls = controls
        }

        func attach(_ view: WKWebView) {
            self.view = view
            controls.view = view
        }

        func detach(_ view: WKWebView) {
            snapshotRequest += 1
            self.view = nil
            if controls.view === view { controls.view = nil }
        }

        func userContentController(
            _ controller: WKUserContentController, didReceive message: WKScriptMessage,
            replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
        ) {
            guard view != nil, message.webView === view, message.frameInfo.isMainFrame,
                message.frameInfo.request.url?.standardizedFileURL == entry.standardizedFileURL,
                let body = message.body as? [String: String], let action = body["action"] else {
                replyHandler(nil, "Invalid thread request.")
                return
            }
            if action == "window-controls" {
                guard let value = body["status"], let status = ThreadWindowControls.Status(rawValue: value),
                    let open = body["details"], ["true", "false"].contains(open),
                    let available = body["available"], ["true", "false"].contains(available) else {
                    replyHandler(nil, "Invalid thread controls.")
                    return
                }
                controls.status = status
                controls.detailsOpen = open == "true"
                controls.canShowDetails = available == "true"
                replyHandler("{}", nil)
                return
            }
            Task { @MainActor in
                do {
                    let result = try await self.handle(action, body: body)
                    replyHandler(result, nil)
                } catch {
                    replyHandler(nil, error.localizedDescription)
                }
            }
        }

        private func handle(_ action: String, body: [String: String]) async throws -> String {
            switch action {
            case "snapshot":
                let revision = body["after"] ?? ""
                guard revision.count <= 100 else { break }
                snapshotRequest += 1
                let request = snapshotRequest
                let result = try await client.threadUpdate(target, after: revision)
                if view != nil, request == snapshotRequest, let snapshot = result.snapshot {
                    observeApprovals(snapshot.approvals)
                }
                return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
            case "attach":
                try await client.enableThreadWriting(target)
                return "{}"
            case "send":
                if let requestID = body["requestId"], UUID(uuidString: requestID) != nil,
                    let text = body["text"], text.utf16.count <= 16_000 {
                    try await client.sendThreadMessage(target, requestID: requestID, text: text)
                    return "{}"
                }
            case "context":
                let result = try await client.threadContext(target)
                return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
            case "icon":
                guard let kind = body["kind"], ["app", "site", "mcp"].contains(kind),
                    let id = body["id"], id != ".", id != "..",
                    id.range(of: #"\A[a-zA-Z0-9_.-]{1,512}\z"#, options: .regularExpression) != nil else { break }
                let result = try await client.threadIcon(target, kind: kind, id: id)
                return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
            case "artifact":
                if let reference = body["reference"], reference.utf16.count <= 400,
                    let edits = body["edits"], edits.utf8.count <= 80_000,
                    let changes = try JSONSerialization.jsonObject(with: Data(edits.utf8)) as? [String: Any] {
                    let payload = try JSONSerialization.data(withJSONObject: ["reference": reference, "edits": changes, "native": true])
                    let result = try await client.threadArtifact(target, payload: payload)
                    if result.type == "text/html", let html = result.text {
                        if previewDocuments.count >= 24, let oldest = previewDocuments.keys.first {
                            previewDocuments.removeValue(forKey: oldest)
                        }
                        let token = UUID().uuidString.lowercased()
                        previewDocuments[token] = Data(html.utf8)
                        let reply = ["name": result.name, "type": result.type, "previewURL": "slz-thread-preview://asset/" + token]
                        return String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
                    }
                    return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
                }
            case "interrupt":
                if let id = body["turnId"], id.utf16.count <= 120 {
                    try await client.interruptThread(target, turnID: id)
                    return "{}"
                }
            case "copy":
                if let text = body["text"], text.utf16.count <= 24_000 {
                    UIPasteboard.general.string = text
                    return "{}"
                }
            case "approve":
                if let id = body["approvalId"], id.utf16.count <= 100,
                    let decision = body["decision"], ["accept", "decline"].contains(decision) {
                    try await client.resolveThreadApproval(target, approvalID: id, decision: decision)
                    return "{}"
                }
            default: break
            }
            throw CompanionError(message: "Invalid thread request.")
        }

        private func observeApprovals(_ approvals: [ThreadUpdate.Snapshot.Approval]) {
            let hasNew = approvalObservation.observe(approvals.map(\.id))
            if controls.hasPendingApproval != approvalObservation.hasPending {
                controls.hasPendingApproval = approvalObservation.hasPending
            }
            guard hasNew, ThreadApprovalObservation.chimeEnabled(in: .standard),
                let scene = view?.window?.windowScene,
                scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else { return }
            approvalSound.play(sceneID: scene.session.persistentIdentifier)
        }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard webView === view, let url = task.request.url, url.host == "asset",
                let bytes = previewDocuments[url.lastPathComponent] else {
                task.didFailWithError(URLError(.resourceUnavailable))
                return
            }
            task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: bytes.count, textEncodingName: "utf-8"))
            task.didReceive(bytes)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard view === webView else { return }
            snapshotRequest += 1
            controls.reset()
            webView.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = action.request.url else { decisionHandler(.cancel); return }
            if action.targetFrame?.isMainFrame == false, url.scheme == "slz-thread-preview", url.host == "asset" {
                decisionHandler(.allow)
            } else if url.isFileURL && url.standardizedFileURL == entry.standardizedFileURL {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                if action.sourceFrame.isMainFrame, action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme ?? "") {
                    UIApplication.shared.open(url)
                }
            }
        }
    }
}
