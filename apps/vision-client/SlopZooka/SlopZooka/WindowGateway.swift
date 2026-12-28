import Combine
import Foundation

struct TerminalSessionState: Identifiable {
    let payload: TerminalWindowPayload
    var id: String { payload.id }
    let isPresented: Bool
    let isFocused: Bool
    let isRunning: Bool
    let loadState: TerminalLoadState
    let lastFocusedAt: Date
}

struct BranchProgress {
    let intent: BranchIntent
    var source: ThreadWindowTarget { intent.source }
    var worktree: Bool { intent.worktree }
    var error: String?
}

private struct WindowState {
    var branch: BranchProgress?
    enum Content {
        case terminal(TerminalWindowPayload)
        case preview(PreviewWindowPayload, revision: Int)
    }
    var reference: WindowReference?
    var content: Content?
    var isPresented = false
    var isFocused = false
    var terminalRunning = false
    var lastFocusedAt = Date.distantPast
    var loadState: TerminalLoadState = .idle
    var notifications = TerminalNotifications()
    var error: String?
    var reloadRevision = 0
    // nil: not yet observed; false: explicitly closed; true: existing/requested scene.
    var openRequested: Bool?
    var lastCloseRevision = 0
    var threadViewerID: UUID?
    var threadVoiceAvailable = false
    var threadTitle: String?
    var renameRequest: UUID?
    var previewRequest: (revision: Int, task: Task<Void, Never>)?
    var attemptedPreviewRecovery = false
    var appliedPreviewReloadID: String?

    var terminal: TerminalWindowPayload? { if case .terminal(let payload) = content { return payload }; return nil }
    var preview: PreviewWindowPayload? { if case .preview(let payload, _) = content { return payload }; return nil }
    var resolvedPreviewRevision: Int? { if case .preview(_, let revision) = content { return revision }; return nil }

    mutating func invalidateContent() {
        threadVoiceAvailable = false
        threadTitle = nil
        if preview?.nativeWindow != nil { content = nil } // Retire capture before a new resolve; preserve the native scene.
        reloadRevision += 1
        previewRequest?.task.cancel()
        previewRequest = nil
        attemptedPreviewRecovery = false
        error = nil
    }
}

enum SceneKind: String { case launcher, terminal, thread, preview, coordinator, immersive }

/// Preferences for Dev scene replacement only. These never cause a window to open.
/// The gateway's stable ID survives a replacement of the native scene session.
struct DevSceneSize {
    private let key: String
    private let build: String
    private let defaults: UserDefaults

    init?(kind: SceneKind, id: String?, build: String?, defaults: UserDefaults = .standard) {
        guard let build, UUID(uuidString: build) != nil, kind != .immersive else { return nil }
        guard kind == .launcher || kind == .coordinator || id?.isEmpty == false else { return nil }
        self.key = "slopzooka.dev.size.\(kind.rawValue).\(id ?? "")"
        self.build = build
        self.defaults = defaults
    }

    var priorSize: CGSize? {
        guard let record = defaults.dictionary(forKey: key), let stamp = record["build"] as? String,
              stamp != build, let width = record["width"] as? Double, let height = record["height"] as? Double,
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    func save(_ size: CGSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        defaults.set(["build": build, "width": size.width, "height": size.height], forKey: key)
    }

    func clear() { defaults.removeObject(forKey: key) }
}

/// One SwiftUI presenter can reattach to UIKit. Neither ID is a content ID.
struct SceneTrace: Equatable {
    let kind: SceneKind
    let windowID: String?
    let presenterID: UUID

    @MainActor var log: AppLog { logger(.shared) }

    @MainActor func logger(_ diagnostics: NativeDiagnostics) -> AppLog {
        var fields = ["kind": kind.rawValue, "presenterId": presenterID.uuidString]
        fields["windowId"] = windowID
        fields["bundleId"] = Bundle.main.bundleIdentifier
        fields["devBuild"] = Bundle.main.object(forInfoDictionaryKey: "SlopZookaDevBuild") as? String
        return AppLog("window-scene", fields: fields, diagnostics: diagnostics)
    }

    struct Attachment: Equatable {
        let trace: SceneTrace
        let sceneID: String
    }

    /// UIView updates repeat during polling. Only report actual transitions.
    @MainActor static func update(_ current: inout Attachment?, to next: Attachment?,
                                  previousKind: String?, savedReference: Bool, diagnostics: NativeDiagnostics) {
        guard current != next else { return }
        if let old = current {
            old.trace.logger(diagnostics).info("scene.detached", ["sceneId": old.sceneID])
        }
        current = next
        if let next {
            next.trace.logger(diagnostics).info("scene.attached", ["sceneId": next.sceneID,
                "previousKind": previousKind ?? "unknown", "savedReference": String(savedReference)])
        }
    }
}

enum LauncherSource: String { case terminal, thread, wrist, recovery, immersiveExit }

enum WindowCommand: Equatable {
    case open(WindowRecord)
    case openBranch(String)
    case closeBranch(String)
    case close(WindowRecord)
    case openLauncher(LauncherSource)
    case openCoordinator
    case closeCoordinator
}

struct WindowRecovery {
    enum Action: Equatable {
        case connect(hostID: String)
        case screenRecording(hostID: String, windowID: String)
        case retry(windowID: String)
    }
    let detail: String
    let active: Bool
    let action: Action?
}

/// The only entry point for window intent, content resolution, and restoration.
/// Views never persist payloads or call native window actions directly.
@MainActor
final class WindowGateway: ObservableObject {
    private let log = AppLog("windows")
    let immersiveWorkspace = ImmersiveWorkspaceState()
    let coordinator = CoordinatorState()
    let launcher: LauncherState
    let client: CompanionClient
    private let persistence: WindowPersistence
    @Published private var windows: [String: WindowState] = [:]
    @Published private var codexWriters: [String: [ThreadSummary]] = [:]
    @Published private var layoutErrors: [String: String] = [:]
    var persistenceError: String? { client.pairedHostIDs.sorted().compactMap { layoutErrors[$0] }.first }
    private var companionInstances: [String: (route: UUID, process: String?)] = [:]
    private var presenters: [UUID: (WindowCommand) -> Void] = [:]
    private struct LayoutSync {
        let route: ConnectedHost
        let task: Task<Void, Never>
        var refresh = false
    }
    private var layoutSyncs: [String: LayoutSync] = [:]
    private var closeRevision = 0
    private var lastInteraction: (window: WindowReference, time: ContinuousClock.Instant)?
    private enum Launch: Hashable {
        case project(String, LauncherState.WorkspaceSource, LaunchTarget)
        case workspace(String, String, WorktreeAction)
        case resume(ThreadWindowTarget)
    }
    private final class PendingLaunch {
        let id = UUID().uuidString
        var workspace: LaunchWorkspaceResponse?
        var inFlight = false
    }
    private var pendingLaunches: [Launch: PendingLaunch] = [:]

    private enum Restoration { case waitingForPresenter, settling, ready }
    private var restoration: Restoration

    init(persistence: WindowPersistence? = nil, client: CompanionClient? = nil, restoringScenes: Bool = false) {
        restoration = restoringScenes ? .waitingForPresenter : .ready
        self.client = client ?? CompanionClient()
        self.launcher = LauncherState(client: self.client)
        self.persistence = persistence ?? WindowPersistence()
        launcher.gateway = self
        for branch in self.persistence.pendingBranches {
            windows[branch.id] = WindowState(branch: BranchProgress(intent: branch,
                error: "The app restarted before the Mac confirmed this branch. Check Threads or retry the same request."))
        }
        self.client.onRouteRetiring = { [weak self] hostID in
            guard let self else { return }
            self.layoutSyncs.removeValue(forKey: hostID)?.task.cancel()
            self.layoutErrors[hostID] = nil
            self.codexWriters.removeValue(forKey: hostID)
            for (id, window) in self.windows where window.reference?.hostID == hostID {
                self.windows[id]?.invalidateContent()
                self.windows[id]?.content = nil
                self.windows[id]?.loadState = .idle
                self.windows[id]?.renameRequest = nil
            }
        }
        self.client.onFrontendSnapshot = { [weak self] hostID in
            self?.reconcilePreviews(hostID: hostID)
        }
        self.client.onSessionSnapshot = { [weak self] snapshot, target in
            guard let self else { return }
            let hostID = target.id
            let instance = (route: target.revision, process: snapshot.companionInstanceId)
            if let previous = self.companionInstances[hostID], previous != instance {
                for (id, window) in self.windows where window.reference?.hostID == hostID {
                    if window.reference?.window.kind == .preview || window.isPresented {
                        // Refresh the authenticated document and its WebSocket,
                        // keeping the native scene and Mac session unchanged.
                        self.windows[id]?.invalidateContent()
                    }
                }
            }
            self.companionInstances[hostID] = instance
            if self.codexWriters[hostID] != snapshot.codexWriters {
                self.codexWriters[hostID] = snapshot.codexWriters
            }
            let sessions = snapshot.sessions
            let ids = Set(sessions.map(\.id))
            for (id, window) in self.windows where window.reference?.hostID == hostID && window.reference?.window.kind == .terminal && !ids.contains(id) {
                self.markTerminalUnavailable(id: id)
            }
            for session in sessions { self.registerTerminal(session, hostID: hostID) }
            self.refreshLayouts(except: hostID)
            await self.synchronize(hostID: hostID)?.value
        }
    }

    func finishSceneRestoration() {
        guard restoration == .settling else { return }
        restoration = .ready
        // Read the latest intent, including closes received during the roll.
        restoreWindows()
    }

    func start() { client.start() }

    var terminalSessions: [TerminalSessionState] {
        windows.values.compactMap { window -> TerminalSessionState? in
            guard let payload = window.terminal else { return nil }
            return TerminalSessionState(payload: payload, isPresented: window.isPresented,
                isFocused: window.isFocused, isRunning: window.terminalRunning,
                loadState: window.loadState, lastFocusedAt: window.lastFocusedAt)
        }.sorted {
            if $0.isFocused != $1.isFocused { return $0.isFocused }
            if $0.isPresented != $1.isPresented { return $0.isPresented }
            if $0.lastFocusedAt != $1.lastFocusedAt { return $0.lastFocusedAt > $1.lastFocusedAt }
            return $0.id < $1.id
        }
    }
    func runningTerminals(hostID: String) -> [TerminalSessionState] {
        terminalSessions.filter { $0.isRunning && windows[$0.id]?.reference?.hostID == hostID }
    }
    func runningCodexThreads(hostID: String) -> [ThreadSummary]? { codexWriters[hostID] }

    func terminalPayload(for id: String) -> TerminalWindowPayload? { windows[id]?.terminal }

    func rename(id: String, name: String, target: TerminalVoiceController.NameTarget = .window) async throws {
        log.info("rename.requested", ["windowId": id, "hostId": windows[id]?.reference?.hostID ?? "", "target": target.subject])
        guard canRename(id), let reference = windows[id]?.reference else {
            throw CompanionError(message: "Reconnect to this window before renaming it.")
        }
        let chat = threadTarget(for: id)
        if let chat {
            guard target == .thread(chat.threadID), chat.provider == .codex else {
                throw CompanionError(message: "This chat changed. Pinch the title again.")
            }
        } else if target != .workspace && target.threadID != windows[id]?.terminal?.codexThreadId {
            throw CompanionError(message: "The terminal’s thread changed. Pinch the title again.")
        }
        let normalized = try validatedName(target.prepare(name))
        let token = UUID()
        windows[id]?.renameRequest = token
        defer { if windows[id]?.renameRequest == token { windows[id]?.renameRequest = nil } }
        if let chat {
            let viewer = threadViewerID(for: id)
            let result = try await client.renameThread(chat, name: normalized)
            guard windows[id]?.renameRequest == token, viewer == threadViewerID(for: id),
                threadTarget(for: id) == chat else { return }
            windows[id]?.threadTitle = result.title
            refreshNamedThread(hostID: chat.hostID)
            Task { await client.refreshSessions(hostID: chat.hostID, force: true) }
        } else if target == .workspace, let workspaceID = windows[id]?.terminal?.workspaceId {
            try await client.renameWorkspace(hostID: reference.hostID, id: workspaceID, name: normalized)
            await client.refreshSessions(hostID: reference.hostID, force: true)
            await launcher.loadWorkspaces(hostID: reference.hostID)
        } else {
            let result = try await client.renameSession(hostID: reference.hostID, id: id, name: normalized,
                codexThreadID: target.threadID)
            guard windows[id]?.renameRequest == token, windows[id]?.reference?.hostID == reference.hostID else { return }
            registerTerminal(result.session, hostID: reference.hostID)
            if target.threadID != nil { refreshNamedThread(hostID: reference.hostID) }
            await client.refreshSessions(hostID: reference.hostID, force: true)
        }
    }
    private func refreshNamedThread(hostID: String) {
        // Supersede a catalog request that may still contain the old name.
        guard launcher.catalogHostID == hostID, launcher.threadState.value != nil || launcher.threadState.requestID != nil else { return }
        Task { await launcher.loadThreads(hostID: hostID) }
    }
    func previewPayload(for id: String) -> PreviewWindowPayload? { windows[id]?.preview }
    func previewName(for id: String) -> String? { windows[id]?.reference?.window.name }
    func canRenamePreview(_ id: String) -> Bool {
        guard let window = windows[id], window.preview != nil,
            let reference = window.reference, window.openRequested != false else { return false }
        return persistence.windows(hostID: reference.hostID).contains { $0.sameContent(as: reference.window) }
    }
    func renamePreview(id: String, name: String) throws {
        guard canRenamePreview(id), let reference = reference(for: id) else {
            throw CompanionError(message: "Reconnect to this preview before renaming it.")
        }
        let name = try validatedName(WindowName.trimmedLabel(name))
        let updated = try persistence.rename(reference, name: name)
        windows[id]?.reference = updated
        synchronize(hostID: reference.hostID)
    }
    private func validatedName(_ name: String) throws -> String {
        guard WindowName.isValid(name) else {
            throw CompanionError(message: "Enter a name of 1–120 characters without control characters.")
        }
        return name
    }
    func isPreviewNamePending(_ id: String) -> Bool {
        guard let reference = reference(for: id) else { return false }
        return persistence.isNamePending(reference)
    }
    func reference(for id: String) -> WindowReference? { windows[id]?.reference }
    func remember(_ reference: WindowReference) {
        let id = reference.window.id
        guard windows[id]?.reference == nil else { return }
        resolvePendingBranch(reference)
        windows[id, default: WindowState()].reference = reference
        prepareThreadViewer(reference.window)
    }
    func recovery(for id: String?) -> WindowRecovery {
        guard let id else {
            return WindowRecovery(detail: "Open a terminal or frontend from the launcher.", active: false, action: nil)
        }
        let reference = windows[id]?.reference
        let owner = reference?.hostID
        // A selected route can still require pairing, including after a 401.
        if client.needsPairing, owner == client.current?.id || (owner == nil && client.pairedHostIDs.isEmpty) {
            return WindowRecovery(detail: "Open the launcher to pair with your Mac.", active: false, action: nil)
        }
        if let owner, client.pairedHost(owner) == nil {
            if client.isConnecting(to: owner) {
                return WindowRecovery(detail: "Reconnecting using \(client.connectionMethod.title)…", active: true, action: nil)
            }
            if let address = client.recoveryAddress(for: owner) {
                return WindowRecovery(detail: "This window belongs to the companion at \(address).",
                                      active: false, action: .connect(hostID: owner))
            }
            return WindowRecovery(detail: "Select the Mac that opened this window in the launcher.", active: false, action: nil)
        }
        if let reference, reference.window.kind == .preview, reference.window.targetID.hasPrefix("window:"),
           client.frontends(for: reference.hostID).windows?.state == "permissionRequired" {
            return WindowRecovery(detail: contentError(for: id) ?? "Allow Screen Recording on your Mac.",
                                  active: false, action: .screenRecording(hostID: reference.hostID, windowID: id))
        }
        let error = contentError(for: id) ?? owner.flatMap { layoutErrors[$0] }
        return WindowRecovery(detail: error ?? "Reconnecting to your Mac…", active: error == nil, action: .retry(windowID: id))
    }

    func contentError(for id: String) -> String? { windows[id]?.error }
    func reloadToken(for id: String) -> Int { windows[id]?.reloadRevision ?? 0 }
    func previewContentRevision(for id: String) -> Int { windows[id]?.resolvedPreviewRevision ?? 0 }
    func isRecoveringPreviewConnection(id: String) -> Bool { windows[id]?.attemptedPreviewRecovery == true }
    func previewNavigationSucceeded(id: String, revision: Int) {
        if windows[id]?.reloadRevision == revision, windows[id]?.attemptedPreviewRecovery == true {
            windows[id]?.attemptedPreviewRecovery = false
        }
    }
    func recoverPreviewConnection(id: String, revision: Int) {
        guard var window = windows[id], window.preview?.usesGateway == true,
            window.openRequested != false, window.resolvedPreviewRevision == revision,
            window.reloadRevision == revision, !window.attemptedPreviewRecovery else { return }
        window.invalidateContent()
        window.attemptedPreviewRecovery = true
        windows[id] = window
        log.info("preview.connection.recovering", ["windowId": id, "hostId": window.reference?.hostID ?? ""])
        if let hostID = window.reference?.hostID { synchronize(hostID: hostID) }
    }
    func updateTerminalLoadState(id: String, loadState: TerminalLoadState) {
        if windows[id]?.terminal != nil, windows[id]?.loadState != loadState { windows[id]?.loadState = loadState }
    }

    func hasUnreadNotification(_ id: String) -> Bool { windows[id]?.notifications.hasUnread == true }
    @discardableResult
    func receiveTerminalNotification(id: String, sequence: Int, serviceInstanceID: String) -> Bool {
        guard let window = windows[id], window.terminal != nil else { return false }
        var next = window.notifications
        let isNew = next.receive(sequence: sequence, serviceInstanceID: serviceInstanceID)
        if window.notifications != next { windows[id]?.notifications = next }
        if isNew { log.info("notification.received", ["windowId": id, "sequence": String(sequence)]) }
        return isNew
    }
    func readTerminalNotifications(id: String) {
        guard hasUnreadNotification(id) else { return }
        log.info("notification.read", ["windowId": id, "sequence": String(windows[id]?.notifications.sequence ?? 0)])
        windows[id]?.notifications.markRead()
    }

    // Terminal selection can fire for every keystroke. Report a change of
    // target immediately and coalesce repeated interactions with one window.
    func noteInteraction(id: String) {
        guard let window = windows[id], window.openRequested == true,
            let reference = window.reference, reference.window.kind != .preview else { return }
        let now = ContinuousClock.now
        if let lastInteraction, lastInteraction.window == reference,
            now - lastInteraction.time < .seconds(10) { return }
        lastInteraction = (reference, now)
        Task { await client.noteWindowFocus(reference) }
    }

    func canRename(_ id: String) -> Bool {
        guard let window = windows[id], let reference = window.reference else { return false }
        if window.terminal != nil { return true }
        // A saved conversation can be named without attaching its writer.
        return window.isPresented && window.threadViewerID != nil && window.threadTitle != nil
            && threadTarget(for: id)?.provider == .codex
            && persistence.windows(hostID: reference.hostID).contains(reference.window)
    }

    func canReceiveVoice(_ id: String) -> Bool {
        // Dictation addresses the mic’s original session even when keyboard focus moves.
        guard let window = windows[id], window.isPresented,
            let reference = window.reference, persistence.windows(hostID: reference.hostID).contains(reference.window),
            window.terminal != nil, case .loaded = window.loadState else { return false }
        return true
    }

    func submitVoiceInput(_ command: TerminalVoiceCommand) async throws {
        guard command.destination == .terminal, canReceiveVoice(command.targetID), let reference = windows[command.targetID]?.reference else {
            throw CompanionError(message: "Terminal is not connected. Reconnect, then retry.")
        }
        for attempt in 0..<2 {
            do {
                try await client.submitInput(hostID: reference.hostID, sessionID: command.targetID, commandID: command.commandID, text: command.text)
                return
            } catch let error as URLError
                where attempt == 0 && [.timedOut, .networkConnectionLost].contains(error.code) {
                try await Task.sleep(for: .milliseconds(300))
                guard canReceiveVoice(command.targetID) else { throw error }
            }
        }
    }

    func threadTitle(for id: String) -> String? { windows[id]?.threadTitle }

    func updateThreadTitle(_ id: String, viewerID: UUID, replacing previous: String?, with title: String) {
        // An older poll can finish after a successful rename.
        guard windows[id]?.threadViewerID == viewerID, windows[id]?.threadTitle == previous,
            previous != title else { return }
        windows[id]?.threadTitle = title
    }

    func updateThreadVoice(_ id: String, viewerID: UUID, available: Bool) {
        guard windows[id]?.threadViewerID == viewerID, windows[id]?.threadVoiceAvailable != available else { return }
        windows[id]?.threadVoiceAvailable = available
    }

    func canDictateThread(_ id: String) -> Bool {
        guard let window = windows[id], window.isPresented, window.threadViewerID != nil, window.threadVoiceAvailable,
            let reference = window.reference, persistence.windows(hostID: reference.hostID).contains(reference.window),
            threadTarget(for: id)?.provider == .codex else { return false }
        return true
    }

    func submitThreadDictation(_ command: TerminalVoiceCommand) async throws {
        let id = command.targetID
        guard command.destination == .thread, canDictateThread(id),
            let target = threadTarget(for: id), let viewerID = threadViewerID(for: id) else {
            throw CompanionError(message: "Reconnect to a writable chat before retrying.")
        }
        _ = try await client.sendThreadMessage(target, requestID: command.commandID, text: command.text,
            viewerID: viewerID, allowSteering: true)
    }

    func open(id: String) throws {
        guard let reference = windows[id]?.reference else { throw CompanionError(message: "Reconnect to your Mac before opening this window.") }
        log.info("window.open.requested", ["windowId": id, "hostId": reference.hostID, "kind": reference.window.kind.rawValue])
        try persistence.set(reference, isOpen: true)
        windows[id]?.error = nil
        prepareThreadViewer(reference.window)
        present(reference.window, explicit: true)
        synchronize(hostID: reference.hostID)
        noteInteraction(id: id)
    }
    func openThread(_ thread: ThreadSummary, hostID: String, startedAt: Int? = nil) throws {
        try openThread(ThreadWindowTarget(hostID: hostID, provider: thread.provider, threadID: thread.id), startedAt: startedAt)
    }
    func openThread(_ source: ThreadWindowTarget, startedAt: Int? = nil) throws {
        guard UUID(uuidString: source.threadID) != nil else { throw CompanionError(message: "Invalid thread identifier.") }
        let hostID = source.hostID
        let target = "\(source.provider.rawValue):\(source.threadID)"
        let id = existingThreadID(source) ?? "\(hostID):thread:\(target)"
        if let startedAt, (windows[id]?.lastCloseRevision ?? 0) > startedAt { return }
        remember(WindowReference(hostID: hostID, window: WindowRecord(id: id, kind: .thread, targetID: target)))
        try open(id: id)
    }
    // One entry owns both mutations. The workspace becomes another way
    // to find that entry once the Mac has acknowledged preparation.
    private func launch<Result>(_ intent: Launch, perform: (PendingLaunch, Int) async throws -> Result) async throws -> Result {
        let pending = pendingLaunches[intent] ?? PendingLaunch()
        guard !pending.inFlight else { throw CompanionError(message: "Launch already in progress") }
        pendingLaunches[intent] = pending
        pending.inFlight = true
        defer { pending.inFlight = false }
        do {
            let result = try await perform(pending, closeRevision)
            pendingLaunches[intent] = nil
            return result
        } catch {
            // A failed session start must not repeat a completed repo creation.
            if pending.workspace == nil, let status = (error as? CompanionError)?.statusCode, status == 400 || status == 409 {
                pendingLaunches[intent] = nil
            }
            throw error
        }
    }

    func launchProject(_ source: LauncherState.WorkspaceSource, hostID: String, target: LaunchTarget) async throws -> LaunchWorkspaceResponse {
        try await launch(.project(hostID, source, target)) { pending, startedAt in
            if pending.workspace == nil {
                pending.workspace = try await launcher.prepare(source, hostID: hostID, target: target, requestID: pending.id)
            }
            guard let workspace = pending.workspace else { throw CancellationError() }
            try await start(workspace.workspaceId, hostID: hostID, target: target, id: pending.id, startedAt: startedAt)
            return workspace
        }
    }

    func launchWorkspace(workspaceID: String, hostID: String, action: WorktreeAction) async throws {
        guard client.current?.id == hostID else { throw CancellationError() }
        let target = action.target
        if case .shared = action {
            _ = try await launchProject(.shared(workspaceID), hostID: hostID, target: target)
            return
        }
        let prepared = pendingLaunches.first { intent, pending in
            guard case .open = action, case .project(hostID, _, target) = intent else { return false }
            return pending.workspace?.workspaceId == workspaceID
        }
        try await launch(prepared?.key ?? .workspace(hostID, workspaceID, action)) { pending, startedAt in
            try await start(workspaceID, hostID: hostID, target: target, id: pending.id, startedAt: startedAt,
                            codexWorktree: action == .nativeCodex)
        }
    }

    private func start(_ workspaceID: String, hostID: String, target: LaunchTarget, id: String, startedAt: Int,
                       codexWorktree: Bool = false) async throws {
        try Task.checkCancellation()
        guard let selected = client.current, selected.id == hostID else { throw CancellationError() }
        if target == .codexThread {
            let result = try await client.createThread(hostID: hostID, workspaceID: workspaceID, requestID: id)
            try Task.checkCancellation()
            guard client.current == selected else { throw CancellationError() }
            try openThread(result.thread, hostID: hostID, startedAt: startedAt)
        } else {
            try await launchTerminal(workspaceID: workspaceID, hostID: hostID, profile: target.workspaceProfile,
                sessionID: id, selected: selected, codexWorktree: codexWorktree)
        }
    }
    private func existingThreadID(_ target: ThreadWindowTarget) -> String? {
        persistence.windows(hostID: target.hostID).first {
            $0.kind == .thread && $0.targetID == "\(target.provider.rawValue):\(target.threadID)"
        }?.id ?? windows.keys.first(where: { threadTarget(for: $0) == target })
    }

    func branchProgress(for id: String) -> BranchProgress? { windows[id]?.branch }

    func branchThread(_ source: ThreadWindowTarget, worktree: Bool = false) async throws {
        guard source.provider == .codex, UUID(uuidString: source.threadID) != nil else {
            throw CompanionError(message: "Invalid branch source.")
        }
        let existing = windows.values.compactMap(\.branch).first { $0.source == source && $0.worktree == worktree }
        if let existing, existing.error == nil { return }
        guard let presenter = presenters.values.first else {
            throw CompanionError(message: "Open a window before branching this chat.")
        }
        // Only a user gesture reaches this write. A replacement restores the
        // same scene and request as an explicit Retry, never as a running task.
        let intent = existing?.intent ?? BranchIntent(hostID: source.hostID, threadID: source.threadID,
                                                       worktree: worktree, requestID: UUID())
        let id = intent.id
        if existing == nil { try persistence.saveBranch(intent) }
        windows[id, default: WindowState()].branch = BranchProgress(intent: intent)
        if windows[id]?.openRequested != true {
            windows[id]?.openRequested = true
            presenter(.openBranch(id))
        }
        guard windows[id]?.branch != nil else { return }
        let startedAt = closeRevision
        do {
            let response = try await client.branchThread(source, requestID: intent.requestID.uuidString, worktree: worktree)
            guard windows[id]?.branch != nil else { return }
            let thread = response.thread
            guard thread.provider == .codex, UUID(uuidString: thread.id) != nil, thread.id != source.threadID else {
                throw CompanionError(message: "The Mac returned an invalid branch.")
            }
            let target = ThreadWindowTarget(hostID: source.hostID, provider: thread.provider, threadID: thread.id)
            if let other = existingThreadID(target) {
                // The catalog can expose a completed fork before its reply arrives.
                if (windows[other]?.lastCloseRevision ?? 0) <= startedAt { try openThread(target) }
                close(id: id)
            } else {
                let record = WindowRecord(id: id, kind: .thread, targetID: thread.key)
                let reference = WindowReference(hostID: source.hostID, window: record)
                try persistence.set(reference, isOpen: true)
                remember(reference)
                synchronize(hostID: source.hostID)
            }
        } catch {
            windows[id]?.branch?.error = error.localizedDescription
            return
        }
        if worktree { await launcher.loadWorkspaces(hostID: source.hostID) }
    }

    private func resolvePendingBranch(_ reference: WindowReference) {
        let id = reference.window.id
        guard let pending = windows[id]?.branch, reference.hostID == pending.source.hostID,
              reference.window.kind == .thread else { return }
        windows[id]?.branch = nil
        persistence.removeBranch(id)
    }

    func discardPendingBranch(_ id: String, replacing: Bool = false) {
        guard !replacing, windows[id]?.branch != nil else { return }
        persistence.removeBranch(id)
        windows[id] = nil
    }

    func threadTarget(for id: String) -> ThreadWindowTarget? {
        guard let reference = reference(for: id), reference.window.kind == .thread else { return nil }
        let parts = reference.window.targetID.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let provider = ThreadProvider(rawValue: parts[0]), UUID(uuidString: parts[1]) != nil else { return nil }
        return ThreadWindowTarget(hostID: reference.hostID, provider: provider, threadID: parts[1])
    }
    func threadViewerID(for id: String) -> UUID? { windows[id]?.threadViewerID }
    private func prepareThreadViewer(_ record: WindowRecord) {
        guard record.kind == .thread, windows[record.id]?.threadViewerID == nil else { return }
        windows[record.id]?.threadViewerID = UUID()
    }
    func resumeThreadTerminal(_ thread: ThreadSummary, hostID: String) async throws {
        let target = ThreadWindowTarget(hostID: hostID, provider: thread.provider, threadID: thread.id)
        guard let selected = client.current, selected.id == hostID else { throw CancellationError() }
        try await launch(.resume(target)) { pending, startedAt in
            let result = try await client.resumeThreadTerminal(target, sessionID: pending.id)
            try openLaunchedTerminal(result.session, hostID: hostID, selected: selected, startedAt: startedAt)
        }
    }
    func openPreview(_ frontend: FrontendSummary, hostID: String, sessionID: String? = nil) throws {
        if let message = client.frontendOpenError(id: frontend.id, hostID: hostID) { throw CompanionError(message: message) }
        let id = "\(hostID):\(frontend.id)"
        var record = persistence.windows(hostID: hostID).first { $0.id == id }
            ?? WindowRecord(id: id, kind: .preview, targetID: frontend.id, ownerSessionIds: sessionID.map { [$0] })
        if let sessionID, let owners = record.ownerSessionIds, !owners.contains(sessionID) {
            record.ownerSessionIds = owners + [sessionID]
        }
        windows[id, default: WindowState()].reference = WindowReference(hostID: hostID, window: record)
        try open(id: id)
    }
    func openWindowPreview(_ source: NativeWindowSource, hostID: String) throws {
        if let message = client.frontendOpenError(id: source.id, hostID: hostID) { throw CompanionError(message: message) }
        let id = "\(hostID):\(source.id)"
        remember(WindowReference(hostID: hostID, window: WindowRecord(id: id, kind: .preview, targetID: source.id)))
        try open(id: id)
    }
    func close(id: String) {
        if windows[id]?.branch != nil {
            discardPendingBranch(id)
            presenters.values.first?(.closeBranch(id))
            return
        }
        guard let reference = windows[id]?.reference else { return }
        close(reference)
    }
    func close(_ reference: WindowReference, dismiss: Bool = true) {
        log.info("window.close.requested", ["windowId": reference.window.id, "hostId": reference.hostID, "dismiss": String(dismiss)])
        do {
            try persistence.set(reference, isOpen: false)
            if windows[reference.window.id]?.reference == nil {
                windows[reference.window.id, default: WindowState()].reference = reference
            }
            retire(reference, dismiss: dismiss)
            synchronize(hostID: reference.hostID)
        } catch { layoutErrors[reference.hostID] = "Could not save the window layout: \(error.localizedDescription)" }
    }
    // Applies acknowledged remote intent as well as local closes; it never writes a layout.
    private func retire(_ reference: WindowReference, dismiss: Bool = true) {
        let id = reference.window.id
        if let kind = SceneKind(rawValue: reference.window.kind.rawValue) {
            DevSceneSize(kind: kind, id: id, build: Bundle.main.object(forInfoDictionaryKey: "SlopZookaDevBuild") as? String)?.clear()
        }
        let viewerID = windows[id]?.threadViewerID
        windows[id]?.threadViewerID = nil
        if let viewerID, let target = threadTarget(for: id), target.provider == .codex {
            Task {
                do { try await client.closeThreadViewer(target, viewerID: viewerID) }
                catch { log.error("thread.viewer-close.failed", error: error, ["windowId": id]) }
            }
        }
        windows[id]?.invalidateContent()
        windows[id]?.openRequested = false
        closeRevision += 1
        windows[id]?.lastCloseRevision = closeRevision
        if reference.window.kind == .preview { windows[id]?.content = nil }
        if dismiss { presenters.values.first?(.close(reference.window)) }
    }
    // Native discard may arrive on the next launch. A replacement can still be
    // archived, so the adapter supplies all surviving OS sessions, not just views.
    func discardScene(_ reference: WindowReference, remainingScenes: Set<WindowReference>, replacing: Bool = false) {
        if replacing {
            log.info("scene.discard.replaced", ["windowId": reference.window.id])
            return
        }
        guard !remainingScenes.contains(reference) else {
            log.info("scene.discard.superseded", ["windowId": reference.window.id, "hostId": reference.hostID])
            return
        }
        close(reference, dismiss: false)
    }
    func openLauncher(from source: LauncherSource) {
        guard let present = presenters.values.first else {
            log.warn("launcher.open.no-presenter", ["source": source.rawValue])
            return
        }
        present(.openLauncher(source))
    }
    func closeCoordinator() { presenters.values.first?(.closeCoordinator) }

    func openCoordinator(from terminalID: String? = nil) {
        let context: CoordinatorContext?
        if let terminalID {
            guard let payload = terminalPayload(for: terminalID), let reference = reference(for: terminalID) else { return }
            context = CoordinatorContext(hostID: reference.hostID, workspaceID: payload.workspaceId,
                sessionID: terminalID, label: payload.workspaceName ?? payload.title)
        } else {
            context = client.current.map { CoordinatorContext(hostID: $0.id) }
        }
        // A draft or uncertain submission keeps its captured destination even when
        // another window asks to reveal the same coordinator scene.
        let adopted = coordinator.select(context)
        log.info("coordinator.open.requested", [
            "hostId": coordinator.context?.hostID ?? "", "sessionId": coordinator.context?.sessionID ?? "",
            "selectedHostId": client.current?.id ?? "", "requestedHostId": context?.hostID ?? "",
            "origin": terminalID == nil ? "launcher" : "terminal", "originSessionId": terminalID ?? "",
            "contextAdopted": String(adopted),
        ])
        presenters.values.first?(.openCoordinator)
    }

    func newShell(for id: String) async throws {
        guard let payload = terminalPayload(for: id), let reference = windows[id]?.reference else { return }
        try await launchTerminal(workspaceID: payload.workspaceId, hostID: reference.hostID, profile: nil)
    }
    private func launchTerminal(workspaceID: String, hostID: String, profile: String?,
                                sessionID: String = UUID().uuidString, selected: ConnectedHost? = nil, codexWorktree: Bool = false) async throws {
        let startedAt = closeRevision
        try await log.operation("session.launch", ["workspaceId": workspaceID, "hostId": hostID]) {
            let result = try await client.launchSession(hostID: hostID, workspaceID: workspaceID,
                                                        sessionID: sessionID, profile: profile, codexWorktree: codexWorktree)
            try openLaunchedTerminal(result.session, hostID: hostID, selected: selected, startedAt: startedAt)
        }
    }
    private func openLaunchedTerminal(_ session: HostSession, hostID: String, selected: ConnectedHost?, startedAt: Int) throws {
        try Task.checkCancellation()
        if let selected, client.current != selected { throw CancellationError() }
        registerTerminal(session, hostID: hostID)
        if (windows[session.id]?.lastCloseRevision ?? 0) <= startedAt { try open(id: session.id) }
    }
    func endSession(id: String) async throws {
        guard let reference = windows[id]?.reference else { return }
        try await client.endSession(hostID: reference.hostID, id: id)
        close(id: id)
    }

    func endThreadSession(_ target: ThreadWindowTarget) async throws {
        let id = windows.keys.first { threadTarget(for: $0) == target }
        let viewerID = id.flatMap { threadViewerID(for: $0) }
        try await client.endThreadSession(target)
        if let id, let viewerID, viewerID == threadViewerID(for: id) { close(id: id) }
    }

    /// Reload content while preserving native scenes, placement, and running PTYs.
    func reload(id: String? = nil) {
        log.info("content.reload.requested", ["windowId": id ?? "all", "hostId": id.flatMap { windows[$0]?.reference?.hostID } ?? client.current?.id ?? ""])
        for windowID in id.map({ [$0] }) ?? windows.compactMap({ $0.value.isPresented ? $0.key : nil }) {
            windows[windowID]?.invalidateContent()
        }
        refreshLayouts()
    }

    // Called only by WindowScene. Presence is ephemeral and never writes close intent.
    func observe(id: String?, isPresented: Bool, isFocused: Bool) {
        guard let id else { return }
        guard windows[id]?.isPresented != isPresented || windows[id]?.isFocused != isFocused
            || windows[id]?.openRequested == nil else { return }
        let becameFocused = isPresented && isFocused && windows[id]?.isFocused != true
        var next = windows[id] ?? WindowState()
        // A background OS-restored scene already exists. Late observations after
        // an explicit close must not re-arm it and swallow a future reopen.
        if next.openRequested != false { next.openRequested = true }
        next.isPresented = isPresented
        next.isFocused = isFocused
        if becameFocused { next.lastFocusedAt = Date() }
        windows[id] = next
        if becameFocused {
            readTerminalNotifications(id: id)
            noteInteraction(id: id)
        }
    }
    func attachPresenter(_ id: UUID, action: @escaping (WindowCommand) -> Void) {
        presenters[id] = action
        // Dev rolls can deliver the Mac layout before visionOS reattaches the
        // saved scenes. An early open can bring a restoring window forward.
        if restoration == .waitingForPresenter {
            restoration = .settling
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.finishSceneRestoration()
            }
        }
        for window in windows.values where window.openRequested == false {
            if let reference = window.reference { action(.close(reference.window)) }
        }
        restoreWindows()
    }
    func detachPresenter(_ id: UUID) { presenters.removeValue(forKey: id) }

    private func markTerminalUnavailable(id: String) {
        let message = "This terminal is no longer available. Its session may have ended or the Mac session service restarted."
        guard var next = windows[id], next.content != nil || next.loadState != .idle
            || next.renameRequest != nil || next.error != message else { return }
        next.content = nil
        next.loadState = .idle
        next.notifications = TerminalNotifications()
        next.renameRequest = nil
        next.error = message
        windows[id] = next
    }

    private func registerTerminal(_ session: HostSession, hostID: String) {
        guard let base = try? client.endpoint(for: hostID) else { return }
        var url = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        url.path = "/terminal"
        url.queryItems = [URLQueryItem(name: "sessionId", value: session.id)]
        let payload = TerminalWindowPayload(id: session.id, workspaceId: session.workspaceId,
            title: session.codexThreadId != nil ? session.title : session.name ?? (session.workspaceName == nil ? "\(session.title) • \(URL(fileURLWithPath: session.cwd).lastPathComponent)" : session.title),
            urlString: url.url!.absoluteString, projectName: session.projectName, workspaceName: session.workspaceName,
            codexThreadId: session.codexThreadId)
        let reference = WindowReference(hostID: hostID,
            window: WindowRecord(id: session.id, kind: .terminal, targetID: session.id))
        guard windows[session.id]?.terminal != payload || windows[session.id]?.reference != reference
            || windows[session.id]?.terminalRunning != session.isRunning
            || windows[session.id]?.error != nil else { return }
        if windows[session.id]?.terminal?.workspaceId.hasPrefix("pending-") == true,
           session.workspaceId.hasPrefix("git-"), client.current?.id == hostID {
            Task { await launcher.loadWorkspaces(hostID: hostID) }
        }
        var next = windows[session.id] ?? WindowState()
        next.content = .terminal(payload)
        next.terminalRunning = session.isRunning
        next.reference = reference
        next.error = nil
        windows[session.id] = next
    }
    // Secondary Macs must be able to answer readiness probes independently.
    private func refreshLayouts(except excluded: String? = nil) {
        for hostID in client.pairedHostIDs where hostID != excluded {
            synchronize(hostID: hostID)
        }
    }

    @discardableResult
    private func synchronize(hostID: String) -> Task<Void, Never>? {
        guard let route = client.pairedHost(hostID) else { return nil }
        if layoutSyncs[hostID]?.route == route {
            layoutSyncs[hostID]?.refresh = true
            return layoutSyncs[hostID]?.task
        }
        // A new route immediately supersedes a suspended read, probe or save.
        layoutSyncs[hostID]?.task.cancel()
        let task = Task { await syncLayout(route) }
        layoutSyncs[hostID] = LayoutSync(route: route, task: task)
        return task
    }

    private func syncLayout(_ route: ConnectedHost) async {
        let hostID = route.id
        defer {
            if layoutSyncs[hostID]?.route == route { layoutSyncs[hostID] = nil }
        }
        repeat {
            guard !Task.isCancelled, client.pairedHost(hostID) == route else { return }
            layoutSyncs[hostID]?.refresh = false
            do {
                let pendingNames = persistence.hasPendingNames(hostID: hostID)
                try await persistence.synchronize(hostID: hostID, client: client, canPresent: { !self.presenters.isEmpty })
                guard !Task.isCancelled, client.pairedHost(hostID) == route else { return }
                if layoutErrors[hostID] != nil { layoutErrors[hostID] = nil }
                if pendingNames { objectWillChange.send() }
                reconcileRemoteCloses(hostID: hostID)
            } catch {
                guard !Task.isCancelled, client.pairedHost(hostID) == route else { return }
                log.error("recovery.failed", error: error, ["hostId": hostID])
                let message = "Window recovery needs attention: \(error.localizedDescription)"
                if layoutErrors[hostID] != message { layoutErrors[hostID] = message }
            }
            restoreWindows(hostID: hostID)
            reconcilePreviews(hostID: hostID)
        } while layoutSyncs[hostID]?.refresh == true
    }
    private func reconcileRemoteCloses(hostID: String) {
        // Only a successful sync is authoritative. Pending local intent is already
        // rebased by persistence; an outage or unknown initial layout is never a close.
        let desired = Set(persistence.windows(hostID: hostID).map(\.id))
        for window in windows.values {
            guard let reference = window.reference, reference.hostID == hostID,
                !desired.contains(reference.window.id), window.openRequested != false,
                window.openRequested == true || window.preview != nil || window.previewRequest != nil else { continue }
            log.info("window.closed.remotely", ["hostId": hostID, "windowId": reference.window.id])
            retire(reference)
        }
    }
    private func reconcilePreviews(hostID: String) {
        // An OS-restored scene may precede its layout. Show current capability
        // state immediately without creating any durable open intent for it.
        for window in windows.values where window.reference?.hostID == hostID && window.isPresented {
            if let record = window.reference?.window, record.kind == .preview,
               record.targetID.hasPrefix("window:"),
               let message = client.frontendOpenError(id: record.targetID, hostID: hostID),
               window.error != message || window.content != nil {
                windows[record.id]?.invalidateContent()
                windows[record.id]?.content = nil
                windows[record.id]?.error = message
            }
        }
        for record in persistence.windows(hostID: hostID) where record.kind == .preview {
            resolve(record, hostID: hostID)
        }
    }
    private func resolve(_ record: WindowRecord, hostID: String) {
        let revision = reloadToken(for: record.id)
        guard windows[record.id]?.resolvedPreviewRevision != revision,
            windows[record.id]?.previewRequest?.revision != revision else { return }
        windows[record.id]?.previewRequest?.task.cancel()
        // Restoration uses the same server-authored capability as the launcher.
        // Expected unavailability is state, not a failing Open every poll. A new
        // catalog/route can make it available again without another window cache.
        if record.targetID.hasPrefix("window:"), let message = client.frontendOpenError(id: record.targetID, hostID: hostID) {
            if windows[record.id]?.error != message { windows[record.id]?.error = message }
            return
        }
        if let availability = client.frontends(for: hostID).frontends.first(where: { $0.id == record.targetID })?.presentation,
           !availability.available {
            let message = availability.message ?? "Preview unavailable on this connection."
            if windows[record.id]?.error != message {
                windows[record.id]?.error = message
                log.info("preview.unavailable", ["hostId": hostID, "windowId": record.id, "reasonCode": availability.reasonCode ?? "unavailable"])
            }
            return
        }
        // Content availability never blocks intent persistence or other windows.
        let task = Task {
            defer { if windows[record.id]?.previewRequest?.revision == revision { windows[record.id]?.previewRequest = nil } }
            do {
                let payload = try await resolvePreview(record, hostID: hostID)
                guard !Task.isCancelled, reloadToken(for: record.id) == revision,
                    persistence.windows(hostID: hostID).contains(where: { $0.sameContent(as: record) }) else { return }
                windows[record.id]?.content = .preview(payload, revision: revision)
                windows[record.id]?.error = nil
            } catch {
                guard !Task.isCancelled, reloadToken(for: record.id) == revision else { return }
                log.error("preview.resolve.failed", error: error, ["hostId": hostID, "windowId": record.id, "revision": String(revision)])
                windows[record.id]?.error = error.localizedDescription
            }
        }
        windows[record.id]?.previewRequest = (revision, task)
    }
    private func restoreWindows(hostID: String? = nil) {
        for hostID in hostID.map({ [$0] }) ?? Array(client.knownHostIDs) {
            for record in persistence.windows(hostID: hostID) {
                let reference = WindowReference(hostID: hostID, window: record)
                resolvePendingBranch(reference)
                let previous = windows[record.id]?.reference
                // Presentation metadata can change without replacing the scene.
                if let reloadID = record.previewReloadID, windows[record.id]?.appliedPreviewReloadID != reloadID {
                    if previous == reference { windows[record.id]?.invalidateContent() }
                    windows[record.id, default: WindowState()].appliedPreviewReloadID = reloadID
                }
                if previous?.hostID != hostID || previous?.window != record {
                    windows[record.id, default: WindowState()].reference = reference
                }
                prepareThreadViewer(record)
                if record.kind == .terminal && windows[record.id]?.terminal == nil {
                    markTerminalUnavailable(id: record.id)
                }
                present(record)
            }
            guard restoration == .ready, let presenter = presenters.values.first else { continue }
            for (id, window) in windows where window.branch?.source.hostID == hostID && window.openRequested != true {
                windows[id]?.openRequested = true
                presenter(.openBranch(id))
            }
        }
    }
    private func present(_ record: WindowRecord, explicit: Bool = false) {
        guard explicit || (restoration == .ready && windows[record.id]?.openRequested != true),
              let action = presenters.values.first else { return }
        windows[record.id, default: WindowState()].openRequested = true
        action(.open(record))
    }
    private func resolvePreview(_ record: WindowRecord, hostID: String) async throws -> PreviewWindowPayload {
        if record.targetID.hasPrefix("window:") {
            let native = try await client.openWindowPreview(hostID: hostID, id: record.targetID)
            return PreviewWindowPayload(nativeWindow: native, id: record.id, title: native.source.title, urlString: "")
        }
        let result = try await client.openFrontend(hostID: hostID, id: record.targetID)
        guard var url = URLComponents(string: result.frontend.url) else { throw URLError(.badURL) }
        let usesGateway = result.exposedPort != nil && result.accessToken != nil
        if let port = result.exposedPort, let token = result.accessToken {
            url.scheme = result.gatewayScheme ?? "http"
            if result.frontend.url.hasPrefix("https://") && url.scheme != "https" {
                throw CompanionError(message: "Update the Mac companion to open this HTTPS app securely.")
            }
            let hostname = try client.previewHostname(for: hostID)
            url.host = hostname
            url.port = port
            url.path = "/__slz_access"
            url.fragment = nil
            url.queryItems = [URLQueryItem(name: "token", value: token)]
        }
        guard let resolved = url.url else { throw URLError(.badURL) }
        return PreviewWindowPayload(id: record.id, title: result.frontend.displayTitle,
            urlString: resolved.absoluteString, certificateAuthority: result.certificateAuthority, usesGateway: usesGateway)
    }
}

/// Only the first launch of a different Dev build can receive replacement
/// discards. Native scene metadata identifies the old session. Pending closes
/// remain authoritative in WindowPersistence and are never cleared here.
struct SceneReplacement {
    var isUpgrade: Bool { previous != nil }
    private let previous: UUID?
    private let deadline: TimeInterval

    init(build: String?, defaults: UserDefaults, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let key = "slopzooka.dev.previousBuild"
        let old = defaults.string(forKey: key).flatMap(UUID.init(uuidString:))
        let current = build.flatMap(UUID.init(uuidString:))
        previous = current != nil && old != current ? old : nil
        deadline = now + 90
        if let current { defaults.set(current.uuidString, forKey: key) }
    }

    func covers(_ builds: [String?], now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let previous, now < deadline, builds.count == 1, let stamp = builds[0] else { return false }
        return UUID(uuidString: stamp) == previous
    }
}
