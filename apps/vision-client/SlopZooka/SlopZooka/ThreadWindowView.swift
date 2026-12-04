import SwiftUI
import WebKit

struct ThreadWindowView: View {
    let id: String?
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @State private var controls = ThreadWindowControls()

    var body: some View {
        @Bindable var controls = controls
        if let id, let target = windows.threadTarget(for: id), let viewerID = windows.threadViewerID(for: id),
            let entry = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "thread") {
            ThreadWebViewer(entry: entry, target: target, viewerID: viewerID, client: client, controls: controls)
                .id(viewerID)
                .overlay {
                    if controls.status == .connecting {
                        ProgressView()
                            .controlSize(.large)
                            .scaleEffect(1.35)
                            .accessibilityLabel("Opening thread")
                            .allowsHitTesting(false)
                    } else if controls.needsApproval {
                        WindowAttentionBorder()
                    }
                }
                .ignoresSafeArea()
                .sheet(item: $controls.dictation) { draft in
                    ThreadDictationSheet(draft: draft, finish: controls.finishDictation)
                }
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

    struct Dictation: Identifiable {
        let id = UUID().uuidString
        let text: String
    }

    var dictation: Dictation?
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

    func finishDictation(_ text: String) {
        dictation = nil
        view?.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent('slz-thread-dictation', { detail: text }))",
            arguments: ["text": text], in: nil, in: .page, completionHandler: nil
        )
    }

    func reset() {
        status = .connecting
        detailsOpen = false
        canShowDetails = false
    }
}

private struct ThreadDictationSheet: View {
    let draft: ThreadWindowControls.Dictation
    let finish: (String) -> Void
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.dismiss) private var dismiss
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Dictate message", systemImage: "mic")
                .font(.title3.weight(.semibold))
            if unavailable {
                Text("Finish or discard the other voice draft first.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    Text(voice.transcript.isEmpty ? voice.statusText : voice.transcript)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                if let error = voice.error { Text(error).foregroundStyle(.secondary) }
            }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Use text") { voice.send() }
                    .buttonStyle(.borderedProminent)
                    .disabled(voice.targetID != draft.id || !voice.canSend)
            }
        }
        .padding(24)
        .frame(width: 420)
        .task { unavailable = !voice.activateDraft(draft.id, text: draft.text, onReview: finish) }
        .onDisappear { if voice.targetID == draft.id { voice.stop() } }
    }
}

/// Handles only the bundled transcript document and its active thread identity.
/// The browser never receives credentials or an arbitrary request capability.
private struct ThreadWebViewer: UIViewRepresentable {
    let entry: URL
    let target: ThreadWindowTarget
    let viewerID: UUID
    let client: CompanionClient
    let controls: ThreadWindowControls

    func makeCoordinator() -> Controller {
        Controller(entry: entry, target: target, viewerID: viewerID, client: client, controls: controls)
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
        private let viewerID: UUID
        private let client: CompanionClient
        private let controls: ThreadWindowControls
        private weak var view: WKWebView?
        private var previewDocuments: [String: Data] = [:]
        private var approvalObservation = ThreadApprovalObservation()
        private var snapshotRequest = 0
        private let approvalSound = WindowNotificationSound(log: AppLog("thread-approval-sound"))

        init(entry: URL, target: ThreadWindowTarget, viewerID: UUID, client: CompanionClient, controls: ThreadWindowControls) {
            self.entry = entry
            self.target = target
            self.viewerID = viewerID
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
                let result = try await client.threadUpdate(target, after: revision, viewerID: viewerID)
                if view != nil, request == snapshotRequest, let snapshot = result.snapshot {
                    observeApprovals(snapshot.approvals)
                }
                return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
            case "attach":
                do {
                    try await client.enableThreadWriting(target, viewerID: viewerID)
                    return #"{"ok":true}"#
                } catch let error as CompanionError {
                    return #"{"ok":false,"status":\#(error.statusCode ?? 0)}"#
                }
            case "models":
                let models = try await client.threadModels(hostID: target.hostID)
                return String(decoding: try JSONEncoder().encode(models), as: UTF8.self)
            case "dictate":
                if let draft = body["draft"], draft.utf16.count <= 16_000, controls.dictation == nil {
                    controls.dictation = .init(text: draft)
                    return "{}"
                }
            case "upload-image":
                if let name = body["name"], name.utf16.count <= 256,
                    let encoded = body["data"], encoded.utf8.count <= 7_000_000,
                    let data = Data(base64Encoded: encoded), data.count <= 5 * 1024 * 1024 {
                    let image = try await client.uploadThreadImage(target, name: name, data: data)
                    return String(decoding: try JSONEncoder().encode(image), as: UTF8.self)
                }
            case "send":
                if let requestID = body["requestId"], UUID(uuidString: requestID) != nil,
                    let text = body["text"], text.utf16.count <= 16_000 {
                    var images: [String] = []
                    if let encoded = body["images"] {
                        guard encoded.utf8.count <= 2_048 else { break }
                        images = try JSONDecoder().decode([String].self, from: Data(encoded.utf8))
                        guard images.count <= 4 else { break }
                    }
                    try await client.sendThreadMessage(target, requestID: requestID, text: text,
                        model: body["model"], effort: body["effort"], images: images, viewerID: viewerID)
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
