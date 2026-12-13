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

private struct WindowState {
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
    var renameRequest: UUID?
    var previewRequest: (revision: Int, task: Task<Void, Never>)?
    var attemptedPreviewRecovery = false
    var appliedPreviewReloadID: String?

    var terminal: TerminalWindowPayload? { if case .terminal(let payload) = content { return payload }; return nil }
    var preview: PreviewWindowPayload? { if case .preview(let payload, _) = content { return payload }; return nil }
    var resolvedPreviewRevision: Int? { if case .preview(_, let revision) = content { return revision }; return nil }

    mutating func invalidateContent() {
        threadVoiceAvailable = false
        if preview?.nativeWindow != nil { content = nil } // Retire capture before a new resolve; preserve the native scene.
        reloadRevision += 1
        previewRequest?.task.cancel()
        previewRequest = nil
        attemptedPreviewRecovery = false
        error = nil
    }
}

enum WindowCommand: Equatable {
    case open(WindowRecord)
    case close(WindowRecord)
    case openLauncher
    case openCoordinator
    case closeCoordinator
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
    @Published private(set) var persistenceError: String?
    private var companionInstances: [String: (route: UUID, process: String?)] = [:]
    private var presenters: [UUID: (WindowCommand) -> Void] = [:]
    private var isSynchronizing = false
    private var closeRevision = 0
    // Retain uncertain launch intent so a retry uses the same server operation.
    private var threadResumeIDs: [String: String] = [:]
    private struct BranchRequest: Hashable {
        let source: ThreadWindowTarget
        let worktree: Bool
    }
    private var branchRequests: [BranchRequest: String] = [:]
    private struct WorktreeRequest: Hashable {
        let hostID: String
        let sourceID: String
        let action: WorktreeAction
    }
    private var worktreeRequests: [WorktreeRequest: String] = [:]
    private var branching: Set<ThreadWindowTarget> = []

    init(persistence: WindowPersistence? = nil, client: CompanionClient? = nil) {
        self.client = client ?? CompanionClient()
        self.launcher = LauncherState(client: self.client)
        self.persistence = persistence ?? WindowPersistence()
        launcher.launchWindow = { [weak self] sourceID, hostID, action in
            guard let self else { throw CancellationError() }
            try await self.launchWorktree(WorktreeRequest(hostID: hostID, sourceID: sourceID, action: action))
        }
        self.client.onRouteRetiring = { [weak self] hostID in
            guard let self else { return }
            self.codexWriters.removeValue(forKey: hostID)
            for (id, window) in self.windows where window.reference?.hostID == hostID {
                self.windows[id]?.invalidateContent()
                self.windows[id]?.content = nil
                self.windows[id]?.loadState = .idle
                self.windows[id]?.renameRequest = nil
                self.windows[id]?.error = "Reconnecting using \(self.client.connectionMethod.title)…"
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
            await self.synchronize()
        }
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
        log.info("rename.requested", ["windowId": id, "hostId": windows[id]?.reference?.hostID ?? "", "target": target.rawValue])
        guard canRename(id), let reference = windows[id]?.reference else {
            throw CompanionError(message: "Reconnect to this terminal before renaming it.")
        }
        let normalized = try validatedName(WindowName.normalized(name))
        let token = UUID()
        windows[id]?.renameRequest = token
        defer { if windows[id]?.renameRequest == token { windows[id]?.renameRequest = nil } }
        if target == .workspace, let workspaceID = windows[id]?.terminal?.workspaceId {
            try await client.renameWorkspace(hostID: reference.hostID, id: workspaceID, name: normalized)
            await client.refreshSessions(hostID: reference.hostID, force: true)
            await launcher.loadWorkspaces(hostID: reference.hostID)
        } else {
            let result = try await client.renameSession(hostID: reference.hostID, id: id, name: normalized)
            guard windows[id]?.renameRequest == token, windows[id]?.reference?.hostID == reference.hostID else { return }
            registerTerminal(result.session, hostID: reference.hostID)
            await client.refreshSessions(hostID: reference.hostID, force: true)
        }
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
        let name = try validatedName(WindowName.trimmedPreviewLabel(name))
        let updated = try persistence.rename(reference, name: name)
        windows[id]?.reference = updated
        Task { await synchronize() }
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
        windows[id, default: WindowState()].reference = reference
        prepareThreadViewer(reference.window)
    }
    func message(for id: String) -> String { windows[id]?.error ?? persistenceError ?? "Reconnecting to your Mac…" }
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
        Task { await synchronize() }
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

    func canRename(_ id: String) -> Bool {
        windows[id]?.terminal != nil && windows[id]?.reference != nil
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
        Task { await synchronize() }
    }
    func openThread(_ thread: ThreadSummary, hostID: String) throws {
        try openThread(ThreadWindowTarget(hostID: hostID, provider: thread.provider, threadID: thread.id))
    }
    func openThread(_ source: ThreadWindowTarget) throws {
        guard UUID(uuidString: source.threadID) != nil else { throw CompanionError(message: "Invalid thread identifier.") }
        let hostID = source.hostID
        let target = "\(source.provider.rawValue):\(source.threadID)"
        let id = "\(hostID):thread:\(target)"
        remember(WindowReference(hostID: hostID, window: WindowRecord(id: id, kind: .thread, targetID: target)))
        try open(id: id)
    }
    func launchThread(workspaceID: String, hostID: String, requestID: String = UUID().uuidString) async throws {
        let response = try await client.createThread(hostID: hostID, workspaceID: workspaceID, requestID: requestID)
        try Task.checkCancellation()
        guard client.current?.id == hostID else { throw CancellationError() }
        try openThread(response.thread, hostID: hostID)
    }
    func branchThread(_ source: ThreadWindowTarget, worktree: Bool = false) async throws {
        guard branching.insert(source).inserted else { return }
        defer { branching.remove(source) }
        let key = BranchRequest(source: source, worktree: worktree)
        let requestID = branchRequests[key] ?? UUID().uuidString
        branchRequests[key] = requestID
        let response = try await client.branchThread(source, requestID: requestID, worktree: worktree)
        try Task.checkCancellation()
        try openThread(response.thread, hostID: source.hostID)
        branchRequests[key] = nil
        if worktree { await launcher.loadWorkspaces(hostID: source.hostID) }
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
        let startedAtCloseRevision = closeRevision
        let key = "\(hostID)/\(thread.key)"
        let requestID = threadResumeIDs[key] ?? UUID().uuidString
        threadResumeIDs[key] = requestID
        do {
            let result = try await client.resumeThreadTerminal(target, sessionID: requestID)
            try Task.checkCancellation()
            guard client.current?.id == hostID else { throw CancellationError() }
            registerTerminal(result.session, hostID: hostID)
            if (windows[result.session.id]?.lastCloseRevision ?? 0) <= startedAtCloseRevision {
                try open(id: result.session.id)
            }
            threadResumeIDs[key] = nil
        } catch {
            if let response = error as? CompanionError, let status = response.statusCode, (400..<500).contains(status) {
                threadResumeIDs[key] = nil
            }
            throw error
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
            Task { await synchronize() }
        } catch { persistenceError = "Could not save the window layout: \(error.localizedDescription)" }
    }
    // Applies acknowledged remote intent as well as local closes; it never writes a layout.
    private func retire(_ reference: WindowReference, dismiss: Bool = true) {
        let id = reference.window.id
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
    func discardScene(_ reference: WindowReference, remainingScenes: Set<WindowReference>) {
        guard !remainingScenes.contains(reference) else {
            log.info("scene.discard.superseded", ["windowId": reference.window.id, "hostId": reference.hostID])
            return
        }
        close(reference, dismiss: false)
    }
    func openLauncher() { presenters.values.first?(.openLauncher) }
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
    // A lost response at either step must reuse both the checkout and its
    // terminal or thread. A different tool or source is a different intent.
    private func launchWorktree(_ request: WorktreeRequest) async throws {
        let hostID = request.hostID
        guard client.current?.id == hostID else { throw CancellationError() }
        let requestID = worktreeRequests[request] ?? UUID().uuidString
        worktreeRequests[request] = requestID
        var destination = request.sourceID
        if case .shared = request.action {
            let created = try await client.createSharedWorktree(hostID: hostID, workspaceID: destination, requestID: requestID)
            try Task.checkCancellation()
            guard client.current?.id == hostID else { throw CancellationError() }
            destination = created.workspaceId
        }
        let target = request.action.target
        if target == .codexThread {
            try await launchThread(workspaceID: destination, hostID: hostID, requestID: requestID)
        } else {
            try await launchTerminal(workspaceID: destination, hostID: hostID, profile: target.workspaceProfile,
                                     requestID: requestID, codexWorktree: request.action == .nativeCodex)
        }
        worktreeRequests[request] = nil
    }

    private func launchTerminal(workspaceID: String, hostID: String, profile: String?,
                                requestID: String = UUID().uuidString, codexWorktree: Bool = false) async throws {
        try await log.operation("session.launch", ["workspaceId": workspaceID, "hostId": hostID]) {
            let result = try await client.launchSession(hostID: hostID, workspaceID: workspaceID,
                                                        sessionID: requestID, profile: profile, codexWorktree: codexWorktree)
            try Task.checkCancellation()
            registerTerminal(result.session, hostID: hostID)
            try open(id: result.session.id)
        }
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
        Task { await synchronize() }
    }

    // Called only by WindowScene. Presence is ephemeral and never writes close intent.
    func observe(id: String?, isPresented: Bool, isFocused: Bool) {
        guard let id else { return }
        guard windows[id]?.isPresented != isPresented || windows[id]?.isFocused != isFocused
            || windows[id]?.openRequested == nil else { return }
        log.info("scene.observed", ["windowId": id, "hostId": windows[id]?.reference?.hostID ?? "", "presented": String(isPresented), "focused": String(isFocused)])
        let becameFocused = isPresented && isFocused && windows[id]?.isFocused != true
        var next = windows[id] ?? WindowState()
        // A background OS-restored scene already exists. Late observations after
        // an explicit close must not re-arm it and swallow a future reopen.
        if next.openRequested != false { next.openRequested = true }
        next.isPresented = isPresented
        next.isFocused = isFocused
        if becameFocused { next.lastFocusedAt = Date() }
        windows[id] = next
        if becameFocused { readTerminalNotifications(id: id) }
    }
    func attachPresenter(_ id: UUID, action: @escaping (WindowCommand) -> Void) {
        presenters[id] = action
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
            title: session.name ?? (session.workspaceName == nil ? "\(session.title) • \(URL(fileURLWithPath: session.cwd).lastPathComponent)" : session.title),
            urlString: url.url!.absoluteString, projectName: session.projectName, workspaceName: session.workspaceName,
            compactTitle: session.name == nil && session.codexThreadId != nil ? "codex" : nil)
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
    private func synchronize() async {
        guard !isSynchronizing else { return }
        isSynchronizing = true
        defer { isSynchronizing = false }
        var firstError: String?
        for hostID in client.pairedHostIDs {
            do {
                let pendingNames = persistence.hasPendingNames(hostID: hostID)
                try await persistence.synchronize(hostID: hostID, client: client, canPresent: { !self.presenters.isEmpty })
                if pendingNames { objectWillChange.send() }
                reconcileRemoteCloses(hostID: hostID)
            } catch {
                log.error("recovery.failed", error: error, ["hostId": hostID])
                firstError = firstError ?? "Window recovery needs attention: \(error.localizedDescription)"
            }
            restoreWindows(hostID: hostID)
            reconcilePreviews(hostID: hostID)
        }
        if persistenceError != firstError { persistenceError = firstError }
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
        }
    }
    private func present(_ record: WindowRecord, explicit: Bool = false) {
        guard (explicit || windows[record.id]?.openRequested != true), let action = presenters.values.first else { return }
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
