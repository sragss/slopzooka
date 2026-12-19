import SwiftUI
import WebKit

struct ThreadWindowView: View {
    let id: String?
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @State private var controls = ThreadWindowControls()
    @State private var branching = false
    @State private var branchError: String?

    var body: some View {
        @Bindable var controls = controls
        if let id, let branch = windows.branchProgress(for: id) {
            if let error = branch.error {
                WindowLoadView("Couldn’t branch chat", detail: error, active: false) {
                    HStack {
                        Button("Close") { windows.close(id: id) }
                        Button("Retry") {
                            Task {
                                do { try await windows.branchThread(branch.source, worktree: branch.worktree) }
                                catch { branchError = error.localizedDescription }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WindowLoadView(branch.worktree ? "Branching in a new worktree" : "Branching chat")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let id, let target = windows.threadTarget(for: id), client.pairedHostIDs.contains(target.hostID),
            let viewerID = windows.threadViewerID(for: id),
            let entry = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "thread") {
            let transcript = ThreadWebViewer(entry: entry, windowID: id, target: target, viewerID: viewerID,
                client: client, windows: windows, controls: controls)
                .id(viewerID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if controls.status == .connecting {
                        WindowLoadView("Opening thread")
                            .allowsHitTesting(false)
                    } else if controls.needsApproval {
                        WindowAttentionBorder()
                    }
                }
            Group {
                if target.provider == .codex {
                    transcript.modifier(TerminalVoiceOverlay(id: id, isAvailable: windows.canDictateThread(id), canRename: false, mode: .thread, hints: controls.hints))
                } else {
                    transcript
                }
            }
                .ignoresSafeArea()
                .sheet(item: $controls.dictation) { draft in
                    ThreadDictationSheet(draft: draft, hints: controls.hints, finish: controls.finishDictation)
                }
                .ornament(attachmentAnchor: .scene(.topTrailing), contentAlignment: .bottomTrailing) {
                    threadControls(target)
                        .padding(.bottom, 12)
                        .padding(.trailing, 12)
                }
                .alert("Couldn’t branch chat", isPresented: Binding(
                    get: { branchError != nil }, set: { if !$0 { branchError = nil } })) {
                    Button("OK", role: .cancel) { branchError = nil }
                } message: { Text(branchError ?? "") }
        } else {
            WindowRecoveryView(id: id)
        }
    }

    private func threadControls(_ target: ThreadWindowTarget) -> some View {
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
            if target.provider == .codex {
                Menu {
                    ForEach([false, true], id: \.self) { worktree in
                        Button(worktree ? "Branch in New Worktree" : "Branch Chat") {
                            branching = true
                            Task {
                                defer { branching = false }
                                do { try await windows.branchThread(target, worktree: worktree) }
                                catch { branchError = error.localizedDescription }
                            }
                        }
                    }
                } label: {
                    Label("Branch Chat", systemImage: "arrow.branch")
                        .labelStyle(.iconOnly)
                        .frame(width: 48, height: 48)
                        .contentShape([.interaction, .hoverEffect], Circle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.lift)
                .accessibilityLabel("Branch Chat")
                .disabled(branching || !controls.canShowDetails)
            }
            Button(action: { windows.openLauncher(from: .thread) }) {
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
        var questionID: String? = nil
    }

    var hints: [String] = []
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
        let questionID = dictation?.questionID
        dictation = nil
        view?.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent('slz-thread-dictation', { detail: questionId ? { questionId, text } : text }))",
            arguments: ["text": text, "questionId": questionID ?? ""], in: nil, in: .page, completionHandler: nil
        )
    }

    func reset() {
        hints = []
        status = .connecting
        detailsOpen = false
        canShowDetails = false
    }
}

private struct ThreadDictationSheet: View {
    let draft: ThreadWindowControls.Dictation
    let hints: [String]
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
        .task { unavailable = !voice.activateDraft(draft.id, text: draft.text, hints: hints, onReview: finish) }
        .onDisappear { if voice.targetID == draft.id { voice.stop() } }
    }
}

/// Handles only the bundled transcript document and its active thread identity.
/// The browser never receives credentials or an arbitrary request capability.
private struct ThreadWebViewer: UIViewRepresentable {
    let entry: URL
    let windowID: String
    let target: ThreadWindowTarget
    let viewerID: UUID
    let client: CompanionClient
    let windows: WindowGateway
    let controls: ThreadWindowControls

    func makeCoordinator() -> Controller {
        Controller(entry: entry, windowID: windowID, target: target, viewerID: viewerID,
            client: client, windows: windows, controls: controls)
    }

    // SwiftUI sizes the surface. WebKit content never participates in measuring it.
    // Use the same bounds for first navigation, scene restoration and live resize.
    final class ThreadSurface: UIView {
        let webView: WKWebView
        var pendingEntry: URL?
        weak var observer: Controller?

        init(webView: WKWebView, entry: URL) {
            self.webView = webView
            pendingEntry = entry
            super.init(frame: .zero)
            addSubview(webView)
        }

        required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if webView.frame != bounds {
                webView.frame = bounds
                if pendingEntry == nil, window != nil, !bounds.isEmpty {
                    observer?.viewportResized()
                }
            }
            guard let entry = pendingEntry, window != nil, !bounds.isEmpty else { return }
            pendingEntry = nil
            webView.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ThreadSurface, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height, width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func makeUIView(context: Context) -> ThreadSurface {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "thread")
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: "slz-thread-preview")
        if target.provider == .codex {
            let clearance = WindowVoiceControlLayout.threadMicClearance
            configuration.userContentController.addUserScript(WKUserScript(
                source: "window.slzThreadMicClearance = \(clearance);",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .systemBackground
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        context.coordinator.attach(web)
        let surface = ThreadSurface(webView: web, entry: entry)
        if CompanionHealthResponse.isDev { surface.observer = context.coordinator }
        return surface
    }
    func updateUIView(_ view: ThreadSurface, context: Context) {}

    static func dismantleUIView(_ surface: ThreadSurface, coordinator: Controller) {
        surface.pendingEntry = nil
        let view = surface.webView
        coordinator.detach(view)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "thread", contentWorld: .page)
        view.stopLoading()
        view.navigationDelegate = nil
    }

    @MainActor
    final class Controller: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply, WKURLSchemeHandler {
        private let entry: URL
        private let windowID: String
        private let target: ThreadWindowTarget
        private let composerDraft: ThreadComposerDraftStore?
        private let viewerID: UUID
        private let client: CompanionClient
        private let windows: WindowGateway
        private let controls: ThreadWindowControls
        private weak var view: WKWebView?
        private var resizeSample: Task<Void, Never>?
        private var previewDocuments: [String: Data] = [:]
        private var approvalObservation = ThreadApprovalObservation()
        private var snapshotRequest = 0
        private var voiceAvailable = false
        private let approvalSound = WindowNotificationSound(log: AppLog("thread-approval-sound"))

        init(entry: URL, windowID: String, target: ThreadWindowTarget, viewerID: UUID,
             client: CompanionClient, windows: WindowGateway, controls: ThreadWindowControls) {
            self.entry = entry
            self.windowID = windowID
            self.target = target
            self.composerDraft = ThreadComposerDraftStore(target: target)
            self.viewerID = viewerID
            self.client = client
            self.windows = windows
            self.controls = controls
        }

        func attach(_ view: WKWebView) {
            self.view = view
            controls.view = view
        }

        func detach(_ view: WKWebView) {
            resizeSample?.cancel()
            snapshotRequest += 1
            self.view = nil
            if controls.view === view {
                controls.view = nil
                windows.updateThreadVoice(windowID, viewerID: viewerID, available: false)
            }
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
            if action == "composer-draft" {
                guard let composerDraft else { replyHandler(nil, "Invalid composer target."); return }
                composerDraft.receive(body, replyHandler: replyHandler)
                return
            }
            if action == "dictation-hints" {
                guard let encoded = body["terms"], encoded.utf8.count <= 12_000,
                      let terms = try? JSONDecoder().decode([String].self, from: Data(encoded.utf8)),
                      terms.count <= 40, terms.allSatisfy({ !$0.isEmpty && $0.count <= 56 }) else {
                    replyHandler(nil, "Invalid dictation hints.")
                    return
                }
                controls.hints = terms
                replyHandler("{}", nil)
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
                } catch is URLError where action == "snapshot" {
                    replyHandler(nil, "Reconnecting to your Mac…")
                } catch {
                    replyHandler(nil, error.localizedDescription)
                }
            }
        }

        private func handle(_ action: String, body: [String: String]) async throws -> String {
            switch action {
            case "attach":
                try await client.attachThreadWriter(target, viewerID: viewerID)
                return "{}"
            case "branch":
                guard target.provider == .codex else { break }
                try await windows.branchThread(target)
                return "{}"
            case "snapshot":
                let revision = body["after"] ?? ""
                guard revision.count <= 100 else { break }
                snapshotRequest += 1
                let request = snapshotRequest
                do {
                    let result = try await client.threadUpdate(target, after: revision, viewerID: viewerID)
                    if view != nil, request == snapshotRequest {
                        if let snapshot = result.snapshot {
                            observeApprovals(snapshot.approvals)
                            voiceAvailable = snapshot.canSend
                        }
                        windows.updateThreadVoice(windowID, viewerID: viewerID, available: voiceAvailable)
                    }
                    return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
                } catch {
                    if view != nil, request == snapshotRequest {
                        voiceAvailable = false
                        windows.updateThreadVoice(windowID, viewerID: viewerID, available: false)
                    }
                    throw error
                }
            case "history":
                let cursor = body["cursor"] ?? ""
                guard cursor.count <= 2048 else { break }
                let result = try await client.threadHistory(target, cursor: cursor)
                return String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
            case "answer-question":
                guard let questionID = body["questionId"], !questionID.isEmpty, questionID.count <= 160,
                    let requestID = body["requestId"], UUID(uuidString: requestID) != nil,
                    let encoded = body["answers"], encoded.utf8.count <= 52_000,
                    let answers = try? JSONDecoder().decode([ThreadQuestionAnswer].self, from: Data(encoded.utf8)),
                    answers.count <= 8 else { break }
                try await client.answerThreadQuestion(target, viewerID: viewerID, questionID: questionID,
                    requestID: requestID, answers: answers)
                return "{}"
            case "models":
                let models = try await client.threadModels(hostID: target.hostID)
                return String(decoding: try JSONEncoder().encode(models), as: UTF8.self)
            case "dictate":
                if let draft = body["draft"], draft.utf16.count <= 16_000,
                    let questionID = body["questionId"], !questionID.isEmpty,
                    questionID.count <= 512, controls.dictation == nil {
                    controls.dictation = .init(text: draft, questionID: questionID)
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
                    let draftID = body["draftId"].flatMap(UUID.init(uuidString:))
                    if let draftID { try composerDraft?.sending(draftID, confirmed: false) }
                    let reply = try await client.sendThreadMessage(target, requestID: requestID, text: text,
                        model: body["model"], effort: body["effort"], images: images, viewerID: viewerID)
                    guard reply.ok else { throw CompanionError(message: "The Mac didn’t confirm delivery.") }
                    if let draftID {
                        do { try composerDraft?.sending(draftID, confirmed: true) }
                        catch { AppLog("thread").warn("composer.draft.clear.failed") }
                    }
                    return String(decoding: try JSONEncoder().encode(reply), as: UTF8.self)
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
                    var fields: [String: Any] = ["reference": reference, "edits": changes, "native": true]
                    if let turnID = body["turnId"], turnID.count <= 120 { fields["turnId"] = turnID }
                    if let itemID = body["itemId"], itemID.count <= 120 { fields["itemId"] = itemID }
                    let payload = try JSONSerialization.data(withJSONObject: fields)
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

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard CompanionHealthResponse.isDev, view === webView else { return }
            recordViewport(webView, event: "viewport.loaded")
        }

        // Sample once after a resize settles. Never drive layout from an async measurement.
        func viewportResized() {
            resizeSample?.cancel()
            resizeSample = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                guard let self, let view else { return }
                recordViewport(view, event: "viewport.resized")
            }
        }

        private func recordViewport(_ webView: WKWebView, event: String) {
            // Numeric geometry only. Never collect page content or the URL.
            webView.evaluateJavaScript("""
                [innerWidth, innerHeight, document.body.clientWidth, document.body.clientHeight,
                 visualViewport?.width, visualViewport?.height, visualViewport?.scale,
                 document.body.getBoundingClientRect().left, document.body.getBoundingClientRect().top]
                """) { [weak self, weak webView] result, _ in
                guard let self, let webView, view === webView, let window = webView.window else { return }
                var fields = ["windowId": windowID, "hostId": target.hostID,
                              "window": NSCoder.string(for: window.bounds.size), "view": NSCoder.string(for: webView.bounds.size),
                              "scrollZoom": String(describing: webView.scrollView.zoomScale)]
                if let values = result as? [NSNumber] {
                    let keys = ["innerWidth", "innerHeight", "bodyWidth", "bodyHeight", "visualWidth", "visualHeight", "scale", "bodyLeft", "bodyTop"]
                    for (key, number) in zip(keys, values) { fields[key] = number.stringValue }
                }
                AppLog("thread-view").info(event, fields)
            }
        }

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
