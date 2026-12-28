import Foundation
import Combine

// No discovery or process launch in these checks. Production gateway/persistence/
// launcher code runs against a controllable transport, including delayed replies.
@MainActor
enum Fixture {
    static var layouts: [String: WindowLayout] = [:]
    static var presentationProbe: String?
    static var presentationReplies: [Bool] = []
    static var beforeProbeReply: (() async -> Void)?
    static var loseLaunchReply = false
    static var threadLaunchIDs: [String] = []
    static var preparations: [String] = []
    static var beforeLayout: (() async throws -> Void)?
    static var beforePut: (() async -> Void)?
    static var beforePreview: (() async -> Void)?
    static var frontends: [[String: Any]] = []
    static var nativeWindows: [String: Any]?
    static var beforeFrontends: (() async throws -> Void)?
    static var beforeSessions: (() async throws -> Void)?
    static var sessions: [String: [HostSession]] = [:]
    static var sessionEndpoints: [URL] = []
    static var replyVersion = 1
    static var putReplyVersion = 1
    static var loseReply = false
    static var worktreeIDs: [String] = []
    static var toolIDs: [String] = []
    static var loseToolReply = false
    static var previewPort = 12345
    static var requests: [String] = []
    static var inputBodies: [Data] = []
    static var timeOutInputReply = false
    static var beforeEndSessionReply: (() async throws -> Void)?
    static var beforeRenameReply: (() async throws -> Void)?
    static var beforeResumeReply: (() async throws -> Void)?
    static var resumeIDs: [String] = []
    static var closedThreadViewers: [String] = []
    static var threadVoiceBodies: [[String: Any]] = []
    static var api: CompanionClient {
        let client = CompanionClient(defaults: CompanionTestPreferences.defaults, credentials: testCredentials(), exchange: exchange)
        let base = URL(string: "http://fixture.invalid:7777")!
        try! client.accept(fixtureHealth("host-1", endpoint: base), endpoint: base, authenticated: true)
        return client
    }
    static func exchange(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await reply(request) }
        catch let error as CompanionError where error.statusCode != nil {
            return try json(["error": error.message], for: request, status: error.statusCode!)
        }
    }
    private static func reply(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let base = origin(request.url!)
        let path = request.url!.path, method = request.httpMethod ?? "GET", body = request.httpBody
        requests.append("\(method) \(path)")
        if method == "POST", path == "/api/workspaces/launch" {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: String]
            let requestID = input["requestId"]!
            preparations.append(requestID)
            return try json(["workspaceId": "worktree-" + requestID, "branchName": "test",
                "repo": ["nameWithOwner": "test/project", "isPrivate": false, "owner": ["avatarUrl": ""]]], for: request)
        }
        if method == "POST", path == "/api/threads/codex" {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: String]
            precondition(input["workspaceId"] == "codex-directory" || input["workspaceId"] == "worktree-" + input["requestId"]!)
            threadLaunchIDs.append(input["requestId"]!)
            if loseLaunchReply { loseLaunchReply = false; throw URLError(.networkConnectionLost) }
            return try json(["thread": ["provider": "codex", "id": "00000000-0000-4000-8000-000000000003",
                "title": "New thread", "cwd": "/original/folder", "updatedAt": 2000, "canResumeTerminal": true]], for: request)
        }
        if method == "POST", path == "/api/workspaces/codex-directory/shared-worktree" {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: String]
            worktreeIDs.append(input["requestId"]!)
            return try json(["workspaceId": "shared", "branchName": "shared-test",
                "repo": ["nameWithOwner": "test/project", "isPrivate": false, "owner": ["avatarUrl": ""]]], for: request)
        }
        if method == "POST", path == "/api/workspaces/shared/sessions" {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: String]
            let id = input["sessionId"]!
            toolIDs.append(id)
            if loseToolReply {
                loseToolReply = false
                throw URLError(.networkConnectionLost)
            }
            let session = HostSession(id: id, workspaceId: "shared", title: "Claude Code", cwd: "/shared")
            return try json(["session": sessionJSON(session)], for: request)
        }
        if method == "POST", path == "/api/workspaces/codex-directory/sessions" {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: Any]
            precondition(input["profile"] as? String == "codex" || input["profile"] is NSNull)
            let session = HostSession(id: input["sessionId"] as! String, workspaceId: "codex-directory", title: "Codex CLI", cwd: "/original/folder")
            if sessions[base.host!]?.contains(where: { $0.id == session.id }) != true {
                sessions[base.host!, default: []].append(session)
            }
            if loseLaunchReply { loseLaunchReply = false; throw URLError(.networkConnectionLost) }
            return try json(["session": sessionJSON(session)], for: request)
        }
        if method == "POST", path.hasPrefix("/api/threads/"), path.hasSuffix("/viewer-close") {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: String]
            closedThreadViewers.append(input["viewerId"]!)
            return try json(["ok": true], for: request)
        }
        if method == "POST", path.hasPrefix("/api/threads/codex/"), path.hasSuffix("/rename") {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: String]
            return try json(["title": input["name"]!], for: request)
        }
        if method == "POST", path.hasPrefix("/api/threads/codex/"), path.hasSuffix("/turns") {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: Any]
            threadVoiceBodies.append(input)
            return try json(["ok": true], for: request)
        }
        if method == "POST", path.hasPrefix("/api/threads/"), path.hasSuffix("/resume") {
            let input = try JSONSerialization.jsonObject(with: body!) as! [String: String]
            let id = input["sessionId"]!
            resumeIDs.append(id)
            let key = base.host!
            if sessions[key, default: []].isEmpty {
                sessions[key] = [HostSession(id: id, workspaceId: "codex-directory", title: "Codex Coordinator",
                    cwd: "/original/folder", codexThreadId: "00000000-0000-4000-8000-000000000001")]
            }
            if let callback = beforeResumeReply { beforeResumeReply = nil; try await callback() }
            return try json(["session": sessionJSON(sessions[key]![0])], for: request)
        }
        if method == "DELETE", path.hasPrefix("/api/sessions/") {
            if let callback = beforeEndSessionReply { beforeEndSessionReply = nil; try await callback() }
            let key = base.host!, id = String(path.dropFirst("/api/sessions/".count))
            sessions[key]?.removeAll { $0.id == id }
            return try json(["ok": true], for: request)
        }
        if path == "/api/workspaces" || (method == "PATCH" && path.hasPrefix("/api/workspaces/")) {
            let key = base.host!
            if method == "PATCH" {
                let id = String(path.dropFirst("/api/workspaces/".count))
                let input = try JSONSerialization.jsonObject(with: body!) as! [String: String]
                for index in sessions[key, default: []].indices where sessions[key]![index].workspaceId == id {
                    sessions[key]![index].workspaceName = input["name"]
                }
            }
            let workspaces: [[String: Any]] = (sessions[key] ?? []).map { session in
                ["workspaceId": session.workspaceId, "repo": ["nameWithOwner": "test/project", "isPrivate": false, "owner": ["avatarUrl": ""]],
                    "branchName": "unchanged", "name": session.workspaceName ?? "Default", "existsOnDisk": true]
            }
            return try json(method == "PATCH" ? ["workspace": workspaces[0]] : ["workspaces": workspaces], for: request)
        }
        if method == "PATCH", path.hasPrefix("/api/sessions/") {
            let key = base.host!, id = String(path.dropFirst("/api/sessions/".count))
            guard let index = sessions[key]?.firstIndex(where: { $0.id == id }) else {
                throw CompanionError(message: "Missing session", statusCode: 404)
            }
            let body = try JSONSerialization.jsonObject(with: body!) as! [String: Any]
            precondition(body["codexThreadId"] as? String == sessions[key]![index].codexThreadId)
            sessions[key]![index].name = body["name"] as? String
            let response = sessionJSON(sessions[key]![index])
            if let callback = beforeRenameReply { beforeRenameReply = nil; try await callback() }
            return try json(["session": response], for: request)
        }
        if method == "POST", path.hasSuffix("/input") {
            inputBodies.append(body!)
            if timeOutInputReply { timeOutInputReply = false; throw URLError(.timedOut) }
            return try json(["ok": true], for: request)
        }
        if path == "/api/window-layout/availability", method == "POST" {
            let answer = try JSONSerialization.jsonObject(with: body!) as! [String: Any]
            precondition(answer["probe"] as? String == presentationProbe)
            precondition(answer["previewReloadAvailable"] as? Bool == true)
            presentationReplies.append(answer["available"] as! Bool)
            if let callback = beforeProbeReply { beforeProbeReply = nil; await callback() }
            return try json(["ok": true], for: request)
        }
        if path == "/api/window-layout" {
            if method == "GET", let callback = beforeLayout { beforeLayout = nil; try await callback() }
            let key = base.host!
            if method == "PUT" {
                var next = try JSONDecoder().decode(WindowLayout.self, from: body!)
                if let callback = beforePut { beforePut = nil; await callback() }
                guard next.revision == layouts[key, default: WindowLayout()].revision else {
                    throw CompanionError(message: "Conflict", statusCode: 409)
                }
                next.revision += 1
                layouts[key] = next
                if loseReply { loseReply = false; throw URLError(.networkConnectionLost) }
            }
            var reply = layouts[key, default: WindowLayout()]
            reply.version = method == "PUT" ? putReplyVersion : replyVersion
            if method == "GET" { reply.presentationProbe = presentationProbe }
            return response(try JSONEncoder().encode(reply), for: request)
        }
        if path == "/api/sessions" {
            sessionEndpoints.append(base)
            if let callback = beforeSessions { beforeSessions = nil; try await callback() }
            return try json(["sessions": (sessions[base.host!] ?? []).map(sessionJSON)], for: request)
        }
        if path == "/api/frontends" {
            if let callback = beforeFrontends { beforeFrontends = nil; try await callback() }
            var result: [String: Any] = ["frontends": frontends, "warning": "Frontend fixture"]
            if let nativeWindows { result["windows"] = nativeWindows }
            return try json(result, for: request)
        }
        if path == "/api/window-previews/open" {
            if let callback = beforePreview { beforePreview = nil; await callback() }
            return try json(["source": (nativeWindows!["sources"] as! [[String: Any]])[0]], for: request)
        }
        if path == "/api/frontends/open" {
            let port = previewPort
            if let callback = beforePreview { beforePreview = nil; await callback() }
            return response(Data("""
                {"frontend":{"id":"web","hostname":"localhost","url":"https://localhost/app","transport":"gateway"},
                 "exposedPort":\(port),"accessToken":"transient-secret","gatewayScheme":"https","certificateAuthority":"public-ca"}
                """.utf8), for: request)
        }
        throw CompanionError(message: "Unexpected request: \(method) \(path)")
    }
}

@main
struct WindowGatewayChecks {
    @MainActor
    static func checkSceneTrace() throws {
        let diagnostics = NativeDiagnostics()
        let launcher = SceneTrace(kind: .launcher, windowID: nil, presenterID: UUID())
        var attached: SceneTrace.Attachment?
        for id in ["original", "original", "replacement"] {
            SceneTrace.update(&attached, to: .init(trace: launcher, sceneID: id),
                              previousKind: nil, savedReference: false, diagnostics: diagnostics)
        }
        SceneTrace.update(&attached, to: nil, previousKind: nil, savedReference: false, diagnostics: diagnostics)
        let thread = SceneTrace(kind: .thread, windowID: "thread-id", presenterID: UUID())
        SceneTrace.update(&attached, to: .init(trace: thread, sceneID: "restored"),
                          previousKind: "thread", savedReference: true, diagnostics: diagnostics)
        diagnostics.bind(to: "dev")
        let events = try diagnostics.batch(for: "dev").map { try JSONSerialization.jsonObject(with: $0.data) as! [String: Any] }
        let fields = events.map { $0["fields"] as! [String: String] }
        precondition(events.compactMap { $0["event"] as? String } == [
            "scene.attached", "scene.detached", "scene.attached", "scene.detached", "scene.attached"
        ])
        precondition(fields.map { $0["sceneId"] } == ["original", "original", "replacement", "replacement", "restored"])
        precondition(fields.prefix(4).allSatisfy {
            $0["kind"] == "launcher" && $0["windowId"] == nil && $0["presenterId"] == launcher.presenterID.uuidString
        })
        precondition(fields.last?["windowId"] == "thread-id" && fields.last?["savedReference"] == "true")
        print("PASS: scene traces distinguish launcher sessions, deduplicate redraws and preserve content IDs")
    }

    @MainActor
    static func main() async throws {
        if let mode = CommandLine.arguments.dropFirst().first, ["--window-layout-replay", "--window-route-replay", "--terminal-command-replay", "--launch-replay"].contains(mode) {
            do {
                if mode == "--window-route-replay" {
                    try await WindowRouteReplay.run(trace: CommandLine.arguments[2])
                } else if mode == "--launch-replay" {
                    try await LaunchReplay.run(trace: CommandLine.arguments[2], origin: CommandLine.arguments[3])
                } else if mode == "--terminal-command-replay" {
                    try await TerminalCommandReplay.run(trace: CommandLine.arguments[2], origin: CommandLine.arguments[3])
                } else {
                    try await WindowLayoutReplay.run(trace: CommandLine.arguments[2], origin: CommandLine.arguments[3])
                }
            } catch {
                let message = (error as? CompanionError)?.message ?? String(describing: error)
                FileHandle.standardError.write(Data("Model replay failed: \(message)\n".utf8))
                exit(1)
            }
            return
        }
        defer { CompanionTestPreferences.clean() }
        try checkSceneTrace()
        let suite = "WindowGatewayChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let oldBuild = UUID().uuidString, newBuild = UUID().uuidString
        precondition(!SceneReplacement(build: oldBuild, defaults: defaults).covers([nil]))
        let original = DevSceneSize(kind: .thread, id: "first", build: oldBuild, defaults: defaults)!
        original.save(CGSize(width: 1024, height: 712))
        original.save(.zero)
        precondition(original.priorSize == nil)
        precondition(DevSceneSize(kind: .thread, id: "second", build: newBuild, defaults: defaults)?.priorSize == nil)
        precondition(DevSceneSize(kind: .terminal, id: "first", build: newBuild, defaults: defaults)?.priorSize == nil)
        precondition(DevSceneSize(kind: .thread, id: nil, build: newBuild, defaults: defaults) == nil)
        precondition(DevSceneSize(kind: .thread, id: "first", build: nil, defaults: defaults) == nil)
        let restoredSizePreference = DevSceneSize(kind: .thread, id: "first", build: newBuild, defaults: defaults)!
        precondition(restoredSizePreference.priorSize == CGSize(width: 1024, height: 712))
        restoredSizePreference.clear()
        precondition(restoredSizePreference.priorSize == nil)
        let replacement = SceneReplacement(build: newBuild, defaults: defaults, now: 0)
        precondition(replacement.isUpgrade)
        precondition(replacement.covers([oldBuild], now: 1))
        precondition(!replacement.covers([newBuild], now: 1))
        precondition(!replacement.covers([nil], now: 1))
        precondition(!replacement.covers([oldBuild, oldBuild], now: 1))
        precondition(!replacement.covers([oldBuild], now: 90))
        precondition(!SceneReplacement(build: newBuild, defaults: defaults).isUpgrade)
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = URL(string: "http://fixture.invalid:7777")!
        let hostID = "host-1"
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let contract = try JSONDecoder().decode(WindowLayout.self, from: data).validated()
        let encodedContract = try JSONSerialization.jsonObject(with: JSONEncoder().encode(contract)) as! NSDictionary
        let expectedContract = try JSONSerialization.jsonObject(with: data)
        precondition(encodedContract.isEqual(expectedContract))
        let terminal = contract.windows[0], preview = contract.windows[1]
        precondition(terminal.kind == .terminal && preview.kind == .preview)
        try await checkRecovery(preview: preview, terminal: terminal, defaults: defaults)
        let target = ConnectedHost(id: hostID)
        let reference = WindowReference(hostID: hostID, window: terminal)
        let store = WindowPersistence(defaults: defaults)
        try store.set(reference, isOpen: true)
        // Process replacement before upload still has its unacknowledged open.
        let restored = WindowPersistence(defaults: defaults)
        precondition(restored.windows(hostID: hostID) == [terminal])
        try await restored.synchronize(hostID: hostID, client: Fixture.api)
        let fromMac = WindowPersistence(defaults: defaults)
        try await fromMac.synchronize(hostID: hostID, client: Fixture.api)
        precondition(fromMac.windows(hostID: hostID) == [terminal])
        precondition(fromMac.windows(hostID: "another-mac").isEmpty)

        Fixture.replyVersion = 2
        do { try await fromMac.synchronize(hostID: hostID, client: Fixture.api); preconditionFailure("Expected unsupported version") }
        catch {}
        Fixture.replyVersion = 1
        try fromMac.set(reference, isOpen: true)
        Fixture.putReplyVersion = 2
        do { try await fromMac.synchronize(hostID: hostID, client: Fixture.api); preconditionFailure("Expected unsupported acknowledgement") }
        catch {}
        precondition(WindowPersistence(defaults: defaults).windows(hostID: hostID) == [terminal], "An unsupported acknowledgement cannot clear pending intent")
        Fixture.putReplyVersion = 1
        try await fromMac.synchronize(hostID: hostID, client: Fixture.api)

        var release: CheckedContinuation<Void, Never>?
        Fixture.beforePut = { await withCheckedContinuation { release = $0 } }
        try fromMac.set(reference, isOpen: true)
        let upload = Task { try await fromMac.synchronize(hostID: hostID, client: Fixture.api) }
        await until { release != nil }
        try fromMac.set(reference, isOpen: false)
        release!.resume()
        try await upload.value
        precondition(fromMac.windows(hostID: hostID).isEmpty, "A late open acknowledgement cannot erase a newer close")
        Fixture.loseReply = true
        do { try await fromMac.synchronize(hostID: hostID, client: Fixture.api); preconditionFailure("Expected dropped reply") }
        catch {}
        let afterLostReply = WindowPersistence(defaults: defaults)
        precondition(afterLostReply.windows(hostID: hostID).isEmpty)
        try await afterLostReply.synchronize(hostID: hostID, client: Fixture.api)
        precondition(Fixture.layouts[base.host!]!.windows.isEmpty)

        try afterLostReply.set(reference, isOpen: true)
        Fixture.beforePut = {
            var concurrent = Fixture.layouts[base.host!]!
            concurrent.windows = [preview]
            concurrent.revision += 1
            Fixture.layouts[base.host!] = concurrent
        }
        do { try await afterLostReply.synchronize(hostID: hostID, client: Fixture.api); preconditionFailure("Expected revision conflict") }
        catch {}
        try await afterLostReply.synchronize(hostID: hostID, client: Fixture.api)
        precondition(Set(afterLostReply.windows(hostID: hostID)) == Set([terminal, preview]), "Retry rebases only local intent, preserving other saved windows")
        print("PASS: restart, in-flight close, lost replies, host isolation, and revision conflicts preserve intent")

        let gatewayStore = WindowPersistence(defaults: defaults)
        let gateway = WindowGateway(persistence: gatewayStore, client: Fixture.api)
        var opened: [String] = []
        var dismissed: [String] = []
        let presenterID = UUID()
        gateway.observe(id: terminal.id, isPresented: true, isFocused: true)
        var commands: [WindowCommand] = []
        gateway.attachPresenter(presenterID) { command in
            commands.append(command)
            switch command {
            case .open(let window): opened.append(window.id)
            case .close(let window): dismissed.append(window.id)
            case .openLauncher, .openCoordinator, .closeCoordinator, .openBranch, .closeBranch: break
            }
        }
        gateway.closeCoordinator()
        precondition(commands.last == .closeCoordinator, "Ask closes through the native scene presenter")
        let session = HostSession(id: terminal.id, workspaceId: "workspace",
            title: "Shell", cwd: "/project")
        let closedSession = HostSession(id: "closed-session", workspaceId: "workspace",
            title: "Detached", cwd: "/project")
        let exitedSession = HostSession(id: "exited-session", workspaceId: "workspace",
            title: "Exited", cwd: "/project", status: "exited")
        let endingSession = HostSession(id: "ending-session", workspaceId: "workspace",
            title: "Ending", cwd: "/project", status: "running", ending: true)
        let writer = ThreadSummary(provider: .codex, id: "00000000-0000-4000-8000-000000000009",
            title: "Idle writer", cwd: "/project", updatedAt: 2000, canResumeTerminal: true, pinned: nil, live: false)
        let runningSnapshot = HostSessionsResponse(
            sessions: [session, closedSession, exitedSession, endingSession], codexWriters: [writer])
        await gateway.client.onSessionSnapshot?(runningSnapshot, target)
        await until { gateway.previewPayload(for: preview.id) != nil }
        precondition(opened == [preview.id], "An OS-restored scene is reused; only missing windows are opened")
        precondition(gateway.terminalPayload(for: terminal.id) != nil)
        precondition(gateway.runningTerminals(hostID: hostID).map(\.id) == [terminal.id, closedSession.id])
        precondition(gateway.runningCodexThreads(hostID: hostID) == [writer])
        precondition(gateway.runningTerminals(hostID: "another-mac").isEmpty)
        precondition(gateway.runningCodexThreads(hostID: "another-mac") == nil)
        var idleUpdates = 0
        let idleObserver = gateway.objectWillChange.sink { idleUpdates += 1 }
        gateway.observe(id: terminal.id, isPresented: true, isFocused: true)
        await gateway.client.onSessionSnapshot?(runningSnapshot, target)
        idleObserver.cancel()
        precondition(idleUpdates == 0, "Unchanged polling and repeated scene observation must not invalidate every launcher/window")
        let beforeCoordinator = Fixture.requests
        gateway.openCoordinator(from: terminal.id)
        precondition(commands.last == .openCoordinator)
        precondition(gateway.coordinator.context?.workspaceID == "workspace" && gateway.coordinator.context?.sessionID == terminal.id)
        let capturedCoordinator = gateway.coordinator.context
        gateway.coordinator.canChangeContext = { false }
        gateway.openCoordinator()
        precondition(gateway.coordinator.context == capturedCoordinator, "Revealing an active composer must not redirect its draft")
        gateway.coordinator.canChangeContext = { true }
        gateway.openCoordinator()
        precondition(gateway.coordinator.context?.sessionID == nil && gateway.coordinator.context?.hostID == hostID)
        precondition(Fixture.requests == beforeCoordinator, "Opening the coordinator creates no PTY, worktree, or layout record")
        precondition(gateway.terminalSessions.first?.id == terminal.id)
        precondition(gateway.terminalSessions.first?.isFocused == true, "Presence observed before payload resolution is retained")
        precondition(gateway.receiveTerminalNotification(id: terminal.id, sequence: 1, serviceInstanceID: "test"))
        precondition(gateway.hasUnreadNotification(terminal.id))
        gateway.readTerminalNotifications(id: "other-window")
        precondition(gateway.hasUnreadNotification(terminal.id))
        gateway.observe(id: terminal.id, isPresented: true, isFocused: true)
        precondition(gateway.hasUnreadNotification(terminal.id), "Repeated focus observations cannot dismiss new alerts")
        gateway.observe(id: terminal.id, isPresented: true, isFocused: false)
        precondition(gateway.hasUnreadNotification(terminal.id), "Deactivation must not acknowledge an alert")
        gateway.observe(id: terminal.id, isPresented: true, isFocused: true)
        precondition(!gateway.hasUnreadNotification(terminal.id), "Foregrounding is sufficient without input or clicks")
        precondition(!gateway.receiveTerminalNotification(id: terminal.id, sequence: 1, serviceInstanceID: "test"))
        precondition(!gateway.hasUnreadNotification(terminal.id), "reattachment cannot re-alert after selection")
        let lastFocused = gateway.terminalSessions.first!.lastFocusedAt
        gateway.openLauncher(from: .terminal)
        precondition(commands.last == .openLauncher(.terminal))
        precondition(gateway.previewPayload(for: preview.id)?.url?.scheme == "https")
        Fixture.previewPort = 12346
        gateway.reload(id: preview.id)
        precondition(gateway.reloadToken(for: preview.id) == 1, "Existing content reloads without waiting for the companion")
        await until { gateway.previewPayload(for: preview.id)?.url?.port == 12346 }
        precondition(gateway.receiveTerminalNotification(id: terminal.id, sequence: 2, serviceInstanceID: "test"))
        gateway.reload(id: terminal.id)
        precondition(gateway.hasUnreadNotification(terminal.id), "content reload retains unread state")
        precondition(gateway.reloadToken(for: terminal.id) == 1)
        precondition(opened == [preview.id], "Content reload must not reopen scenes or open detached sessions")
        gateway.observe(id: terminal.id, isPresented: false, isFocused: false)
        gateway.detachPresenter(presenterID)
        await gateway.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session]), target)
        precondition(gateway.runningCodexThreads(hostID: hostID) == nil, "An older service clears stale writer data")
        precondition(Fixture.layouts[base.host!]!.windows.count == 2, "Background and disconnect never close saved windows")
        precondition(opened.count == 1)
        precondition(gateway.terminalSessions.first?.isPresented == false)
        precondition(gateway.terminalSessions.first?.isFocused == false)
        precondition(gateway.terminalSessions.first?.lastFocusedAt == lastFocused, "Catalog refresh does not reset scene activity")
        gateway.discardScene(WindowReference(hostID: hostID, window: preview), remainingScenes: [], replacing: true)
        precondition(gatewayStore.windows(hostID: hostID).count == 2)
        gateway.discardScene(WindowReference(hostID: hostID, window: preview), remainingScenes: [])
        await until { Fixture.layouts[base.host!]!.windows.count == 1 }
        precondition(dismissed.isEmpty, "System discard must not recursively request another dismissal")

        // Restored scenes may be discarded before connection/bootstrap completes.
        let next = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: Fixture.api)
        next.discardScene(reference, remainingScenes: [])
        next.attachPresenter(UUID()) { if case .open(let window) = $0 { opened.append(window.id) } }
        await next.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session]), target)
        await until { Fixture.layouts[base.host!]!.windows.isEmpty }
        precondition(opened == [preview.id], "A cold-start discard must win over the remote snapshot")
        precondition(!Fixture.requests.contains(where: { $0.contains("/sessions") }), "Recovery never spawns replacement processes")
        print("PASS: independent scene recovery, deduplicated presentation, and explicit closure")

        Fixture.layouts[base.host!] = WindowLayout(windows: [terminal])
        let missing = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: Fixture.api)
        var missingOpens = 0
        missing.attachPresenter(UUID()) { if case .open = $0 { missingOpens += 1 } }
        await missing.client.onSessionSnapshot?(HostSessionsResponse(sessions: []), target)
        await missing.client.onSessionSnapshot?(HostSessionsResponse(sessions: []), target)
        precondition(missingOpens == 1 && missing.terminalPayload(for: terminal.id) == nil)
        precondition(missing.recovery(for: terminal.id).detail.contains("no longer available"))
        let background = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: Fixture.api)
        background.observe(id: terminal.id, isPresented: false, isFocused: false)
        background.attachPresenter(UUID()) { if case .open = $0 { missingOpens += 1 } }
        await background.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session]), target)
        precondition(missingOpens == 1, "A restored background scene must not be pulled forward")
        print("PASS: missing sessions stay unavailable and restored background scenes stay in place")

        // Mac layout beats the native scenes on a Dev upgrade. Re-read the
        // latest layout when the grace period ends, even without a launcher.
        let late = WindowRecord(id: "late", kind: .terminal, targetID: "late")
        let manual = WindowRecord(id: "manual", kind: .terminal, targetID: "manual")
        let closing = WindowRecord(id: "closing", kind: .terminal, targetID: "closing")
        Fixture.layouts[base.host!] = WindowLayout(windows: [terminal, late, manual, closing])
        let rolling = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: Fixture.api, restoringScenes: true)
        var rollOpens: [String] = []
        rolling.attachPresenter(UUID()) { if case .open(let record) = $0 { rollOpens.append(record.id) } }
        await rolling.client.onSessionSnapshot?(runningSnapshot, target)
        precondition(rollOpens.isEmpty)
        rolling.observe(id: late.id, isPresented: true, isFocused: true)
        rolling.close(id: closing.id)
        try rolling.open(id: manual.id)
        precondition(rollOpens == [manual.id], "User opens must not wait for native restoration")
        rolling.finishSceneRestoration()
        rolling.finishSceneRestoration()
        precondition(rollOpens == [manual.id, terminal.id], "Only the missing window should open once")
        await rolling.client.onSessionSnapshot?(runningSnapshot, target)
        precondition(rollOpens == [manual.id, terminal.id])
        print("PASS: a Dev roll honors late scenes, explicit opens and closes, and restores only missing windows")

        // The reopened replacement is in UIKit's archived open-session inventory,
        // but no view has connected/observed yet. A stale discard must not queue
        // an offline close that later removes the replacement from the Mac layout.
        let archiveSuite = "ArchivedReplacement.\(UUID().uuidString)"
        let archiveDefaults = UserDefaults(suiteName: archiveSuite)!
        defer { archiveDefaults.removePersistentDomain(forName: archiveSuite) }
        Fixture.layouts[base.host!] = WindowLayout(windows: [terminal])
        let archived = WindowGateway(persistence: WindowPersistence(defaults: archiveDefaults), client: Fixture.api)
        archived.discardScene(reference, remainingScenes: [reference])
        await archived.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session]), target)
        precondition(Fixture.layouts[base.host!]!.windows == [terminal], "An archived replacement must survive a delayed discard of its old scene")
        let afterArchiveRestart = WindowGateway(persistence: WindowPersistence(defaults: archiveDefaults), client: Fixture.api)
        await afterArchiveRestart.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session]), target)
        precondition(Fixture.layouts[base.host!]!.windows == [terminal], "Ignoring an old discard must not leave a persisted close in the outbox")
        // Matching content on another Mac is not a replacement for this window.
        archived.discardScene(reference, remainingScenes: [WindowReference(hostID: "another-host", window: terminal)])
        await until { Fixture.layouts[base.host!]!.windows.isEmpty }
        print("PASS: archived replacement sessions survive delayed cold-start discards; genuine final closes still persist")

        // Closing a preview while its gateway is being resolved cannot resurrect it.
        Fixture.layouts[base.host!] = WindowLayout(windows: [preview])
        var releasePreview: CheckedContinuation<Void, Never>?
        var finishedPreview = false
        Fixture.beforePreview = {
            await withCheckedContinuation { releasePreview = $0 }
            finishedPreview = true
        }
        let latePreview = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: Fixture.api)
        let refresh = Task { await latePreview.client.onSessionSnapshot?(HostSessionsResponse(sessions: []), target) }
        await until { releasePreview != nil }
        latePreview.close(WindowReference(hostID: hostID, window: preview), dismiss: false)
        await until { Fixture.layouts[base.host!]!.windows.isEmpty }
        releasePreview!.resume()
        await refresh.value
        await until { finishedPreview }
        precondition(latePreview.previewPayload(for: preview.id) == nil)
        await latePreview.client.onSessionSnapshot?(HostSessionsResponse(sessions: []), target)
        precondition(Fixture.layouts[base.host!]!.windows.isEmpty)
        let encoded = try JSONEncoder().encode(Fixture.layouts[base.host!]!)
        precondition(!String(decoding: encoded, as: UTF8.self).contains("transient-secret"))
        print("PASS: late preview resolution cannot resurrect a closed window")

        // A new HTTP process refreshes preview routing and presented terminal
        // documents, preserving desired windows and terminal process identity.
        Fixture.layouts[base.host!] = WindowLayout(windows: [terminal, preview])
        let restarted = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: Fixture.api)
        await restarted.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session, closedSession], companionInstanceId: "before"), target)
        restarted.observe(id: terminal.id, isPresented: true, isFocused: true)
        precondition(restarted.reloadToken(for: terminal.id) == 0)
        await until { restarted.previewPayload(for: preview.id) != nil }
        Fixture.previewPort = 23456
        await restarted.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session, closedSession], companionInstanceId: "after"), target)
        await until { restarted.previewPayload(for: preview.id)?.urlString.contains(":23456/") == true }
        precondition(restarted.terminalPayload(for: session.id) != nil)
        precondition(restarted.reloadToken(for: terminal.id) == 1, "A new HTTP process refreshes terminal authentication and transport in the same scene")
        precondition(restarted.reloadToken(for: closedSession.id) == 0, "Detached sessions must not load content or launch processes")
        await restarted.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session], companionInstanceId: "after"), target)
        precondition(restarted.reloadToken(for: terminal.id) == 1, "Repeated snapshots cannot keep reloading a healthy terminal")
        precondition(Fixture.layouts[base.host!]!.windows.count == 2)
        try accept(target, in: restarted.client)
        Fixture.beforeSessions = { throw CompanionError(message: "Session service unavailable", statusCode: 503) }
        Fixture.requests.removeAll()
        await restarted.client.refreshSessions()
        await restarted.client.refreshFrontends(hostID: hostID)
        precondition(Fixture.requests.contains("GET /api/frontends"), "Session failure cannot block frontend refresh")
        precondition(restarted.client.frontends(for: hostID).warning == "Frontend fixture")
        precondition(restarted.terminalPayload(for: session.id) != nil, "A service outage is not an empty snapshot")
        precondition(Fixture.layouts[base.host!]!.windows.count == 2)
        Fixture.sessions[base.host!] = [session]
        Fixture.beforeFrontends = { throw CompanionError(message: "Frontend unavailable", statusCode: 503) }
        await restarted.client.refreshSessions()
        await restarted.client.refreshFrontends(hostID: hostID)
        precondition(restarted.client.frontends(for: hostID).warning == "GET /api/frontends — HTTP 503: Frontend unavailable")
        Fixture.beforeSessions = { throw CompanionError(message: "Pair again", statusCode: 401) }
        Fixture.requests.removeAll()
        await restarted.client.refreshSessions()
        await restarted.client.refreshFrontends(hostID: hostID)
        precondition(restarted.client.needsPairing && !Fixture.requests.contains("GET /api/frontends"))
        print("PASS: companion restarts and independent catalog failures preserve window intent and authentication")

        gateway.attachPresenter(presenterID) { commands.append($0) }
        gateway.close(reference)
        precondition(commands.last == .close(terminal))
        await gateway.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session]), target)
        print("PASS: shared layout contract and typed scene commands preserve identity")

        // Poll the accepted connection while the next address is being edited.
        let otherBase = URL(string: "http://other.invalid:7777")!
        let otherWindow = WindowRecord(id: "terminal-2", kind: .terminal, targetID: "terminal-2")
        let otherSession = HostSession(id: otherWindow.id, workspaceId: "workspace",
            title: "Other shell", cwd: "/other")
        Fixture.layouts[base.host!] = WindowLayout(windows: [terminal])
        Fixture.layouts[otherBase.host!] = WindowLayout(windows: [otherWindow])
        Fixture.sessions = [base.host!: [session], otherBase.host!: [otherSession]]
        let switchingStore = WindowPersistence(defaults: defaults)
        let switching = WindowGateway(persistence: switchingStore, client: Fixture.api)
        try accept(target, in: switching.client)
        switching.client.host = otherBase.absoluteString
        await switching.client.refreshSessions()
        precondition(Fixture.sessionEndpoints.last == base, "Editing an address never changes the accepted host")
        precondition(switchingStore.windows(hostID: hostID) == [terminal])

        let otherTarget = ConnectedHost(id: "host-2")
        let lateSession = HostSession(id: "late", workspaceId: "workspace",
            title: "Stale", cwd: "/old")
        Fixture.sessions[base.host!] = [lateSession]
        for fail in [false, true] {
            try accept(target, in: switching.client)
            var releaseSessions: CheckedContinuation<Void, Never>?
            Fixture.beforeSessions = {
                await withCheckedContinuation { releaseSessions = $0 }
                if fail { throw CompanionError(message: "Old host needs pairing", statusCode: 401) }
            }
            let oldRefresh = Task { await switching.client.refreshSessions() }
            await until { releaseSessions != nil }
            try accept(otherTarget, in: switching.client)
            releaseSessions!.resume()
            await oldRefresh.value
            precondition(switching.terminalPayload(for: lateSession.id) == nil)
            precondition(!switching.client.needsPairing, "A stale failure cannot change the new host's pairing state")
        }
        await switching.client.refreshSessions()
        precondition(switchingStore.windows(hostID: "host-2") == [otherWindow])
        switching.openCoordinator(from: terminal.id)
        precondition(switching.coordinator.context?.hostID == hostID && switching.coordinator.context?.sessionID == terminal.id,
            "Ask from a restored terminal must retain that terminal's Mac when a different Mac is selected")
        precondition(switching.client.destinationName(for: hostID) != switching.client.destinationName(for: otherTarget.id),
            "Older companions on different endpoints must remain distinguishable")
        switching.openCoordinator()
        precondition(switching.coordinator.context?.hostID == otherTarget.id && switching.coordinator.context?.sessionID == nil,
            "Opening Ask from the launcher explicitly selects its current Mac")
        switching.close(reference, dismiss: false)
        await until { Fixture.layouts[base.host!]!.windows.isEmpty }
        precondition(Fixture.layouts[otherBase.host!]!.windows == [otherWindow], "Closing on one Mac never changes another Mac's layout")
        print("PASS: accepted hosts stay paired with endpoints; stale replies and failures cannot cross hosts")

        // Voice uses the existing gateway and stable session ID, including retries.
        let voiceStore = WindowPersistence(defaults: defaults)
        try voiceStore.set(reference, isOpen: true)
        let voiceGateway = WindowGateway(persistence: voiceStore, client: Fixture.api)
        await voiceGateway.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session]), target)
        voiceGateway.observe(id: terminal.id, isPresented: true, isFocused: true)
        voiceGateway.updateTerminalLoadState(id: terminal.id, loadState: .loaded)
        precondition(voiceGateway.canReceiveVoice(terminal.id))
        let input = TerminalVoiceCommand(targetID: terminal.id, commandID: UUID().uuidString, text: "hello")
        voiceGateway.observe(id: terminal.id, isPresented: true, isFocused: false)
        precondition(voiceGateway.canReceiveVoice(terminal.id), "Looking elsewhere preserves the original dictation destination")
        Fixture.timeOutInputReply = true
        try await voiceGateway.submitVoiceInput(input)
        precondition(Fixture.inputBodies.count == 2 && Fixture.inputBodies[0] == Fixture.inputBodies[1])
        let body = try JSONSerialization.jsonObject(with: Fixture.inputBodies[0]) as! [String: Any]
        precondition(body["commandId"] as? String == input.commandID && body["text"] as? String == "hello")
        precondition(body["sendReturn"] as? Bool == true)
        precondition(Fixture.requests.last == "POST /api/sessions/\(terminal.id)/input")
        voiceGateway.observe(id: terminal.id, isPresented: false, isFocused: false)
        precondition(!voiceGateway.canReceiveVoice(terminal.id))
        do { try await voiceGateway.submitVoiceInput(input); preconditionFailure("Disconnected scenes cannot receive voice") }
        catch {}
        precondition(Fixture.inputBodies.count == 2)
        voiceGateway.observe(id: terminal.id, isPresented: true, isFocused: true)
        voiceGateway.close(reference, dismiss: false)
        await until { !Fixture.layouts[base.host!]!.windows.contains(where: { $0.id == terminal.id }) }
        precondition(!voiceGateway.canReceiveVoice(terminal.id), "Close intent takes effect before native disappearance")
        print("PASS: voice input resolves through the gateway, retries identical commands, and respects scene availability and close intent")

        let names = try JSONDecoder().decode(HostSessionsResponse.self,
            from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))).sessions
        precondition(names[0].name == "Fix-the-login-flow" && names[1].name == nil)
        let nameSuite = "TerminalNameChecks.\(UUID().uuidString)"
        let nameDefaults = UserDefaults(suiteName: nameSuite)!
        defer { nameDefaults.removePersistentDomain(forName: nameSuite) }
        let nameBase = URL(string: "http://names.invalid:7777")!
        let nameTarget = ConnectedHost(id: "names-host")
        Fixture.sessions[nameBase.host!] = names
        Fixture.layouts[nameBase.host!] = WindowLayout(windows: names.map {
            WindowRecord(id: $0.id, kind: .terminal, targetID: $0.id)
        })
        let naming = WindowGateway(persistence: WindowPersistence(defaults: nameDefaults), client: Fixture.api)
        naming.observe(id: names[1].id, isPresented: true, isFocused: true)
        try accept(nameTarget, in: naming.client)
        await naming.client.onSessionSnapshot?(HostSessionsResponse(sessions: names), nameTarget)
        naming.updateTerminalLoadState(id: names[1].id, loadState: .loaded)
        precondition(naming.terminalPayload(for: names[0].id)?.title == "Fix-the-login-flow")
        precondition(naming.terminalPayload(for: names[1].id)?.title == "Terminal • project",
            "Older companions and unnamed sessions retain their original title")
        for index in Fixture.sessions[nameBase.host!]!.indices {
            Fixture.sessions[nameBase.host!]![index].projectName = "project"
            Fixture.sessions[nameBase.host!]![index].workspaceName = "Default"
        }
        naming.updateTerminalLoadState(id: names[1].id, loadState: .loading("Legacy renderer reconnecting"))
        precondition(!naming.canReceiveVoice(names[1].id) && naming.canRename(names[1].id),
            "Legacy terminal input readiness must not block metadata naming")
        try await naming.rename(id: names[1].id, name: "Shared workspace", target: .workspace)
        naming.updateTerminalLoadState(id: names[1].id, loadState: .loaded)
        precondition(names.allSatisfy { naming.terminalPayload(for: $0.id)?.workspaceName == "Shared-workspace" })
        precondition(naming.terminalPayload(for: names[0].id)?.title == "Fix-the-login-flow")
        precondition(naming.launcher.recentWorkspaces.first?.name == "Shared-workspace")
        precondition(naming.terminalPayload(for: names[0].id)?.displayTitle == "project / Shared-workspace / Fix-the-login-flow")
        precondition(!Fixture.requests.contains(where: { $0.hasPrefix("POST /api/workspaces/") }), "Workspace naming cannot create sessions")
        print("PASS: workspace voice naming refreshes all sibling windows and project catalog without changing window names or creating processes")
        var nameCommands: [WindowCommand] = []
        naming.attachPresenter(UUID()) { nameCommands.append($0) }
        nameCommands.removeAll()
        let originalTerminal = naming.terminalPayload(for: names[1].id)
        let originalReference = naming.reference(for: names[1].id)
        let originalReload = naming.reloadToken(for: names[1].id)
        for invalid in [" \t ", String(repeating: "👋", count: 61), "Bad\u{0}name"] {
            let requests = Fixture.requests.count
            do { try await naming.rename(id: names[1].id, name: invalid); preconditionFailure("Invalid name accepted") }
            catch let error as CompanionError { precondition(error.statusCode == nil) }
            precondition(Fixture.requests.count == requests, "Locally invalid names must not reach the Mac")
        }
        try await naming.rename(id: names[1].id, name: names[0].name!)
        precondition(names.allSatisfy { naming.terminalPayload(for: $0.id)?.title == names[0].name })
        precondition(naming.reference(for: names[1].id) == originalReference
            && naming.terminalPayload(for: names[1].id)?.url == originalTerminal?.url
            && naming.terminalPayload(for: names[1].id)?.workspaceId == originalTerminal?.workspaceId
            && naming.reloadToken(for: names[1].id) == originalReload,
            "Duplicate labels must still route by the original host, session and worktree IDs")
        try await naming.rename(id: names[1].id, name: "  Fix\tthe\nsearch  ")
        precondition(naming.terminalPayload(for: names[1].id)?.title == "Fix-the-search")
        precondition(naming.terminalSessions.contains(where: { $0.payload.title == "Fix-the-search" }))
        precondition(Fixture.sessions[nameBase.host!]![1].name == "Fix-the-search")
        var releaseName: CheckedContinuation<Void, Never>?
        Fixture.beforeRenameReply = { await withCheckedContinuation { releaseName = $0 } }
        let olderRename = Task { try await naming.rename(id: names[1].id, name: "Older name") }
        await until { releaseName != nil }
        try await naming.rename(id: names[1].id, name: "Newest name")
        releaseName!.resume()
        try await olderRename.value
        precondition(naming.terminalPayload(for: names[1].id)?.title == "Newest-name", "Late rename replies cannot replace a newer name")
        await naming.client.onSessionSnapshot?(HostSessionsResponse(sessions: Fixture.sessions[nameBase.host!]!), nameTarget)
        let recoveredName = WindowGateway(persistence: WindowPersistence(defaults: nameDefaults), client: Fixture.api)
        try accept(nameTarget, in: recoveredName.client)
        await recoveredName.client.onSessionSnapshot?(HostSessionsResponse(sessions: Fixture.sessions[nameBase.host!]!), nameTarget)
        precondition(recoveredName.terminalPayload(for: names[1].id)?.title == "Newest-name", "Saved names recover without the launcher")
        precondition(nameCommands.isEmpty, "Rename must not reopen, close, or replace native scenes")
        releaseName = nil
        Fixture.beforeRenameReply = { await withCheckedContinuation { releaseName = $0 } }
        let endedRename = Task { try await naming.rename(id: names[1].id, name: "Ended session") }
        await until { releaseName != nil }
        Fixture.sessions[nameBase.host!]!.removeAll { $0.id == names[1].id }
        await naming.client.onSessionSnapshot?(HostSessionsResponse(sessions: Fixture.sessions[nameBase.host!]!), nameTarget)
        releaseName!.resume()
        try await endedRename.value
        precondition(naming.terminalPayload(for: names[1].id) == nil && !naming.canReceiveVoice(names[1].id),
            "An old rename acknowledgement cannot resurrect a session already reported as ended")
        naming.close(id: names[1].id)
        let requestCount = Fixture.requests.count
        do { try await naming.rename(id: names[1].id, name: "Closed"); preconditionFailure("Closed windows cannot rename") }
        catch {}
        precondition(!Fixture.requests.dropFirst(requestCount).contains(where: { $0.hasPrefix("PATCH") }))
        print("PASS: shared names and legacy fallback reach launcher payloads, reject stale replies, and recover without replacing scenes or processes")

        try await checkClosingAndEnding()

        let routeSuite = "WindowRouteChecks.\(UUID().uuidString)"
        let routeDefaults = UserDefaults(suiteName: routeSuite)!
        defer { routeDefaults.removePersistentDomain(forName: routeSuite) }
        Fixture.layouts[base.host!] = WindowLayout(windows: [terminal, preview])
        let routed = WindowGateway(persistence: WindowPersistence(defaults: routeDefaults), client: Fixture.api)
        routed.observe(id: terminal.id, isPresented: true, isFocused: false)
        let sameInstance = HostSessionsResponse(sessions: [session], companionInstanceId: "same-service")
        await routed.client.onSessionSnapshot?(sameInstance, routed.client.current!)
        await until { routed.previewPayload(for: preview.id) != nil }
        var routeCommands: [WindowCommand] = []
        routed.attachPresenter(UUID()) { routeCommands.append($0) }
        let presentedCount = routeCommands.count
        let routeReloads = routed.reloadToken(for: terminal.id)
        Fixture.layouts[otherBase.host!] = Fixture.layouts[base.host!]
        Fixture.previewPort = 34567
        try routed.client.accept(fixtureHealth(hostID, endpoint: otherBase), endpoint: otherBase, authenticated: true)
        await routed.client.onSessionSnapshot?(sameInstance, routed.client.current!)
        await until { routed.previewPayload(for: preview.id)?.url?.host == otherBase.host }
        precondition(routed.terminalPayload(for: terminal.id)?.url?.host == otherBase.host)
        precondition(routed.reloadToken(for: terminal.id) > routeReloads)
        precondition(routed.reference(for: terminal.id)?.hostID == hostID && routeCommands.count == presentedCount)
        print("PASS: route replacement refreshes terminal and preview content while preserving host, session, and scene identity")

        let stalePreviewRevision = routed.previewContentRevision(for: preview.id)
        let recoveryCommands = routeCommands.count
        let oldPort = routed.previewPayload(for: preview.id)?.url?.port
        Fixture.previewPort += 1
        let recoveredPort = Fixture.previewPort
        routed.recoverPreviewConnection(id: preview.id, revision: stalePreviewRevision)
        routed.recoverPreviewConnection(id: preview.id, revision: stalePreviewRevision)
        precondition(routed.previewPayload(for: preview.id)?.url?.port == oldPort)
        await until { routed.previewPayload(for: preview.id)?.url?.port == recoveredPort }
        let recoveredRevision = routed.previewContentRevision(for: preview.id)
        routed.recoverPreviewConnection(id: preview.id, revision: recoveredRevision)
        precondition(routed.reloadToken(for: preview.id) == recoveredRevision && recoveredRevision == stalePreviewRevision + 1)
        precondition(routeCommands.count == recoveryCommands)
        routed.previewNavigationSucceeded(id: preview.id, revision: recoveredRevision)
        precondition(!routed.isRecoveringPreviewConnection(id: preview.id))
        print("PASS: stale gateway connection recovers once without reloading the old address or recreating the scene")

        let remoteReloadCommands = routeCommands.count
        let remoteReloadRevision = routed.reloadToken(for: preview.id)
        let layoutHost = otherBase.host!
        let remotePreview = Fixture.layouts[layoutHost]!.windows.firstIndex { $0.id == preview.id }!
        Fixture.layouts[layoutHost]!.windows[remotePreview].previewReloadID = UUID().uuidString
        Fixture.layouts[layoutHost]!.revision += 1
        Fixture.previewPort += 1
        let remoteReloadPort = Fixture.previewPort
        await routed.client.onSessionSnapshot?(sameInstance, routed.client.current!)
        await until { routed.previewPayload(for: preview.id)?.url?.port == remoteReloadPort }
        await routed.client.onSessionSnapshot?(sameInstance, routed.client.current!)
        precondition(routed.reloadToken(for: preview.id) == remoteReloadRevision + 1)
        precondition(routeCommands.count == remoteReloadCommands)
        print("PASS: remote preview reload refreshes content in place and applies each saved marker once")

        // A replacement resolution must not wait for a cancelled request to finish.
        for closeAndReopen in [false, true] {
            var release: CheckedContinuation<Void, Never>?
            var finished = false
            Fixture.beforePreview = {
                await withCheckedContinuation { release = $0 }
                finished = true
            }
            routed.reload(id: preview.id)
            await until { release != nil }
            let previous = routed.previewPayload(for: preview.id)
            let commandsBefore = routeCommands.count
            var releaseLatest: CheckedContinuation<Void, Never>?
            Fixture.beforePreview = { await withCheckedContinuation { releaseLatest = $0 } }
            Fixture.previewPort += 1
            let expectedPort = Fixture.previewPort
            if closeAndReopen {
                routed.close(id: preview.id)
                try routed.open(id: preview.id)
            } else {
                routed.reload(id: preview.id)
                precondition(routed.previewPayload(for: preview.id)?.urlString == previous?.urlString,
                    "Resolving a replacement keeps the existing WebView content available")
            }
            await until { releaseLatest != nil }
            release!.resume()
            await until { finished }
            let reads = Fixture.requests.filter { $0 == "POST /api/frontends/open" }.count
            await routed.client.onSessionSnapshot?(sameInstance, routed.client.current!)
            precondition(Fixture.requests.filter { $0 == "POST /api/frontends/open" }.count == reads,
                "Finishing an old request cannot make recovery start a duplicate of the newer pending request")
            precondition(routeCommands.count == commandsBefore + (closeAndReopen ? 2 : 0),
                "Recovery must not add native opens or closes beyond the requested close/reopen")
            releaseLatest!.resume()
            await until { routed.previewPayload(for: preview.id)?.url?.port == expectedPort }
            precondition(routed.previewPayload(for: preview.id)?.url?.port == expectedPort,
                "A late resolution cannot replace newer content or clear its pending work")
        }
        print("PASS: repeated reload and close/reopen replace stalled preview work without losing content or accepting late results")

        // A connection-method switch removes the live documents, not the scenes
        // or saved intent. Exercise it with a preview resolution still in flight.
        var releaseSwitch: CheckedContinuation<Void, Never>?
        Fixture.beforePreview = { await withCheckedContinuation { releaseSwitch = $0 } }
        routed.reload(id: preview.id)
        await until { releaseSwitch != nil }
        let commandsBeforeSwitch = routeCommands.count
        let mutationsBeforeSwitch = Fixture.requests.filter { $0.hasPrefix("POST /api/workspaces") || $0.hasPrefix("DELETE /api/sessions") }.count
        let retiringHostID = routed.client.current!.id
        await routed.client.setConnectionMethod(.direct)
        precondition(routed.previewPayload(for: preview.id) == nil)
        precondition(routed.terminalPayload(for: terminal.id) == nil)
        precondition(routeCommands.count == commandsBeforeSwitch, "Transport retirement never dismisses native scenes")
        let staleFrontend = try JSONDecoder().decode(FrontendSummary.self, from: Data("""
            {"id":"stale-preview","hostname":"example.com","url":"https://example.com","transport":"direct"}
            """.utf8))
        do {
            try routed.openPreview(staleFrontend, hostID: retiringHostID)
            preconditionFailure("A stale caller must not create a preview window during route retirement")
        } catch is CompanionError {}
        precondition(routed.reference(for: "\(retiringHostID):stale-preview") == nil)
        precondition(routeCommands.count == commandsBeforeSwitch)
        routed.close(id: preview.id)
        releaseSwitch?.resume()
        for _ in 0..<20 { await Task.yield() }
        precondition(routed.previewPayload(for: preview.id) == nil, "A late payload cannot revive the retired document")
        precondition(Fixture.requests.filter { $0.hasPrefix("POST /api/workspaces") || $0.hasPrefix("DELETE /api/sessions") }.count == mutationsBeforeSwitch,
            "Changing method or closing an unavailable preview must not create or end a process")
        print("PASS: method switch retires documents without scene/process mutation; late preview replies and explicit close stay closed")

        let unavailableSuite = "UnavailablePreviewChecks.\(UUID().uuidString)"
        let unavailableDefaults = UserDefaults(suiteName: unavailableSuite)!
        defer { unavailableDefaults.removePersistentDomain(forName: unavailableSuite); Fixture.frontends = [] }
        Fixture.layouts[base.host!] = WindowLayout(windows: [terminal, preview])
        let unavailable = WindowGateway(persistence: WindowPersistence(defaults: unavailableDefaults), client: Fixture.api)
        let unavailableTarget = unavailable.client.current!
        Fixture.frontends = [["id": preview.targetID, "hostname": "localhost", "url": "https://localhost/app", "transport": "gateway",
            "presentation": ["presentation": "web", "available": false, "reasonCode": "presentation_unsupported_on_route", "message": "Use Local Network for this preview", "alternatives": []]]]
        await unavailable.client.refreshFrontends(hostID: hostID)
        let opensBefore = Fixture.requests.filter { $0 == "POST /api/frontends/open" }.count
        for _ in 0..<4 { await unavailable.client.onSessionSnapshot?(sameInstance, unavailableTarget) }
        for _ in 0..<10 { await Task.yield() }
        precondition(Fixture.requests.filter { $0 == "POST /api/frontends/open" }.count == opensBefore,
            "A restored unavailable preview must not repeatedly invoke Open or produce 409/error logs")
        precondition(unavailable.previewPayload(for: preview.id) == nil && unavailable.recovery(for: preview.id).detail == "Use Local Network for this preview")
        precondition(unavailable.terminalPayload(for: terminal.id) != nil && unavailable.reference(for: preview.id) != nil,
            "Unavailable preview intent and independent terminal recovery survive")
        Fixture.frontends[0]["presentation"] = ["presentation": "web", "available": true, "alternatives": []]
        await unavailable.client.refreshFrontends(hostID: hostID)
        await unavailable.client.onSessionSnapshot?(sameInstance, unavailableTarget)
        await until { unavailable.previewPayload(for: preview.id) != nil }
        precondition(Fixture.requests.filter { $0 == "POST /api/frontends/open" }.count == opensBefore + 1,
            "A newly available catalog resolves the same saved preview exactly once")
        print("PASS: known unavailable previews retain intent without repeated Open requests, then recover when the catalog permits them")

        let nativeJSON = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]))
        Fixture.nativeWindows = try JSONSerialization.jsonObject(with: nativeJSON) as? [String: Any]
        defer { Fixture.nativeWindows = nil }
        let nativeClient = Fixture.api
        let transport = CompanionTransportRoute.legacyLocalNetwork(base, token: "fixture-native-token")
        try nativeClient.accept(fixtureHealth(hostID, endpoint: base), endpoint: base, authenticated: true, transport: transport)
        let nativeGateway = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: nativeClient)
        await nativeClient.refreshFrontends(hostID: hostID)
        let nativeSource = nativeClient.frontends(for: hostID).windows!.sources[0]
        try nativeGateway.openWindowPreview(nativeSource, hostID: hostID)
        let nativeID = "\(hostID):\(nativeSource.id)"
        await until { nativeGateway.previewPayload(for: nativeID)?.nativeWindow != nil }
        precondition(nativeGateway.reference(for: nativeID)?.window.kind == .preview)
        precondition(nativeGateway.previewPayload(for: nativeID)!.nativeWindow!.source.contentWidth == 390)
        let nativeRecord = nativeGateway.reference(for: nativeID)!
        let encodedNative = String(data: try JSONEncoder().encode(nativeRecord), encoding: .utf8)!
        precondition(!encodedNative.contains("token") && !encodedNative.contains("http") && !encodedNative.contains("contentWidth"))
        let opens = Fixture.requests.filter { $0 == "POST /api/window-previews/open" }.count
        nativeGateway.observe(id: nativeID, isPresented: false, isFocused: false)
        precondition(nativeGateway.reference(for: nativeID) != nil, "View disconnect is not native preview close")
        Fixture.nativeWindows!["presentation"] = ["presentation": "window", "available": false, "reasonCode": "desktop_locked", "message": "Unlock Mac", "alternatives": []]
        await nativeClient.refreshFrontends(hostID: hostID)
        nativeGateway.reload(id: nativeID)
        for _ in 0..<20 { await Task.yield() }
        precondition(Fixture.requests.filter { $0 == "POST /api/window-previews/open" }.count == opens,
            "Known unavailable native windows do not repeatedly request capture")
        nativeGateway.close(id: nativeID)
        await until { !Fixture.layouts[base.host!, default: WindowLayout()].windows.contains(where: { $0.id == nativeID }) }
        precondition(nativeGateway.previewPayload(for: nativeID) == nil)
        precondition(!Fixture.requests.contains(where: { $0.contains("window-previews/end") }), "Viewer closure never quits a source app")
        print("PASS: native preview shares the gateway, persists only source identity, respects capture availability, and separates disconnect from close")

        // A late disappearance after explicit close is not a new scene. Remote
        // desired-open must still be deliverable through a remaining presenter.
        Fixture.nativeWindows!["presentation"] = ["presentation": "window", "available": true, "alternatives": []]
        await nativeClient.refreshFrontends(hostID: hostID)
        nativeGateway.observe(id: nativeID, isPresented: false, isFocused: false)
        var remoteOpens = 0
        var remoteCloses = 0
        nativeGateway.attachPresenter(UUID()) { command in
            if case .open(let record) = command, record.id == nativeID { remoteOpens += 1 }
            if case .close(let record) = command, record.id == nativeID { remoteCloses += 1 }
        }
        Fixture.layouts[base.host!]!.windows.append(nativeRecord.window)
        Fixture.layouts[base.host!]!.revision += 1
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        await until { nativeGateway.previewPayload(for: nativeID) != nil }
        precondition(remoteOpens == 1, "Late hidden observations cannot swallow a later remote reopen")

        let closeBaseline = remoteCloses
        let captureBaseline = Fixture.requests.filter { $0 == "POST /api/window-previews/open" }.count
        let reloadBaseline = nativeGateway.reloadToken(for: nativeID)
        try nativeGateway.renamePreview(id: nativeID, name: "  \u{FEFF}Boss Preview  ")
        precondition(nativeGateway.previewName(for: nativeID) == "Boss Preview" && nativeGateway.isPreviewNamePending(nativeID))
        await until { Fixture.layouts[base.host!]!.windows.first(where: { $0.id == nativeID })?.name == "Boss Preview" }
        await until { !nativeGateway.isPreviewNamePending(nativeID) }
        precondition(nativeGateway.reference(for: nativeID) == nativeRecord && remoteOpens == 1 && remoteCloses == closeBaseline)
        precondition(nativeGateway.reloadToken(for: nativeID) == reloadBaseline
            && Fixture.requests.filter { $0 == "POST /api/window-previews/open" }.count == captureBaseline)
        var namedNative = nativeRecord.window
        namedNative.name = "Login verification"
        Fixture.layouts[base.host!]!.windows = [namedNative]
        Fixture.layouts[base.host!]!.revision += 1
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        precondition(nativeGateway.previewName(for: nativeID) == "Login verification")
        precondition(nativeGateway.reloadToken(for: nativeID) == reloadBaseline)
        precondition(Fixture.requests.filter { $0 == "POST /api/window-previews/open" }.count == captureBaseline)
        let renamedReference = WindowReference(hostID: hostID, window: namedNative)
        nativeGateway.discardScene(nativeRecord, remainingScenes: [renamedReference])
        precondition(remoteCloses == closeBaseline, "Old archived names do not change scene identity")
        precondition(nativeRecord == renamedReference && nativeRecord.window != namedNative,
            "Scene identity ignores labels; pending-write comparison must retain them")

        Fixture.layouts[base.host!]!.windows = []
        Fixture.layouts[base.host!]!.revision += 1
        Fixture.beforeLayout = { throw URLError(.networkConnectionLost) }
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        precondition(remoteCloses == closeBaseline && nativeGateway.previewPayload(for: nativeID) != nil,
            "Failed layout reads never dismiss a stream")
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        precondition(remoteCloses == closeBaseline + 1 && nativeGateway.previewPayload(for: nativeID) == nil,
            "Acknowledged remote close dismisses and releases capture without a launcher")
        let closedRevision = Fixture.layouts[base.host!]!.revision
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        precondition(remoteCloses == closeBaseline + 1 && Fixture.layouts[base.host!]!.revision == closedRevision,
            "Remote close is not another layout write or repeated dismissal")

        Fixture.layouts[base.host!]!.windows = [namedNative]
        Fixture.layouts[base.host!]!.revision += 1
        var remoteResolve: CheckedContinuation<Void, Never>?
        Fixture.beforePreview = { await withCheckedContinuation { remoteResolve = $0 } }
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        await until { remoteResolve != nil }
        Fixture.layouts[base.host!]!.windows = []
        Fixture.layouts[base.host!]!.revision += 1
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        remoteResolve?.resume()
        for _ in 0..<20 { await Task.yield() }
        precondition(nativeGateway.previewPayload(for: nativeID) == nil, "Late capture resolve cannot undo a remote close")
        precondition(!Fixture.requests.contains("POST /api/sessions"), "Remote preview intent never creates a PTY")
        print("PASS: remote rename preserves capture and archived scene identity; remote close cancels late work without a launcher")

        let unpairedBase = URL(string: "http://unpaired.invalid:7777")!
        try nativeClient.accept(fixtureHealth("unpaired-host", endpoint: unpairedBase), endpoint: unpairedBase, authenticated: false)
        try nativeClient.accept(fixtureHealth(hostID, endpoint: base), endpoint: base, authenticated: true, transport: transport)
        await nativeClient.refreshFrontends(hostID: hostID)
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        precondition(nativeGateway.persistenceError == nil, "An unrelated discovered unpaired Mac must not poison paired-Mac window recovery")

        // Native scene restoration can precede layout arrival. Its existing
        // reference must still render the current route's availability reason.
        let emptySuite = "RestoredPreviewAvailability.\(UUID().uuidString)"
        let emptyDefaults = UserDefaults(suiteName: emptySuite)!
        defer { emptyDefaults.removePersistentDomain(forName: emptySuite) }
        Fixture.layouts[base.host!] = WindowLayout()
        Fixture.nativeWindows!["presentation"] = ["presentation": "window", "available": false,
            "reasonCode": "presentation_unsupported_on_route", "message": "Older companion: native preview unavailable on Direct", "alternatives": []]
        let restoredNative = WindowGateway(persistence: WindowPersistence(defaults: emptyDefaults), client: nativeClient)
        restoredNative.remember(nativeRecord)
        restoredNative.observe(id: nativeID, isPresented: true, isFocused: false)
        await nativeClient.refreshFrontends(hostID: hostID)
        await nativeClient.onSessionSnapshot?(sameInstance, nativeClient.current!)
        precondition(restoredNative.recovery(for: nativeID).detail == "Older companion: native preview unavailable on Direct",
            "A restored scene must not claim to reconnect to an unsupported preview route")
        precondition(Fixture.layouts[base.host!]!.windows.isEmpty, "Availability repair must not create desired-open intent")
        print("PASS: remote reopen survives late observations, unpaired Macs cannot poison recovery, and restored previews show route availability")
        try await checkPresentationReadiness()
        try await checkDelayedProbe()
        try await checkPreviewRenameRebase()

        try await checkCodexResume()
        try await checkBranchWindows()
        try await checkBranchReplacement()
        checkThreadApprovalObservation()
    }

    @MainActor
    static func checkRecovery(preview: WindowRecord, terminal: WindowRecord, defaults: UserDefaults) async throws {
        let owner = "host-1", base = URL(string: "http://fixture.invalid:7777")!
        var release: CheckedContinuation<Void, Never>?
        let client = CompanionClient(defaults: defaults, credentials: testCredentials()) { request in
            if request.url?.path == "/health" {
                await withCheckedContinuation { release = $0 }
                return try json(healthJSON(owner, endpoint: base, paired: false), for: request)
            }
            return try await Fixture.exchange(request)
        }
        let gateway = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: client)
        let missing = gateway.recovery(for: nil)
        precondition(!missing.active && missing.action == nil, "A missing scene ID must never offer a global reload")
        gateway.remember(WindowReference(hostID: owner, window: preview))
        try client.accept(fixtureHealth(owner, endpoint: base), endpoint: base, authenticated: false)
        client.host = base.absoluteString
        let connection = Task { await client.connect() }
        await until { release != nil }
        let connecting = gateway.recovery(for: preview.id)
        precondition(connecting.active && connecting.action == nil, "Show progress during the owner's live connection check")
        release?.resume()
        _ = await connection.value
        let pairing = gateway.recovery(for: preview.id)
        precondition(!pairing.active && pairing.action == nil && pairing.detail.contains("pair"),
            "An unpaired owner needs the launcher to pair")
        try client.accept(fixtureHealth(owner, endpoint: base), endpoint: base, authenticated: true)
        let restoring = gateway.recovery(for: preview.id)
        precondition(restoring.active && restoring.action == .retry(windowID: preview.id))
        Fixture.beforeLayout = { throw CompanionError(message: "Pair again", statusCode: 401) }
        await client.onSessionSnapshot?(HostSessionsResponse(sessions: []), client.current!)
        let expired = gateway.recovery(for: preview.id)
        precondition(client.needsPairing && !expired.active && expired.action == nil && expired.detail == pairing.detail,
            "A rejected credential must show pairing guidance even on a previously paired route")
        try client.accept(fixtureHealth(owner, endpoint: base), endpoint: base, authenticated: true)
        Fixture.beforeLayout = { throw URLError(.networkConnectionLost) }
        await client.onSessionSnapshot?(HostSessionsResponse(sessions: []), client.current!)
        let failed = gateway.recovery(for: preview.id)
        precondition(!failed.active && failed.detail == gateway.persistenceError && failed.action == .retry(windowID: preview.id))

        let other = URL(string: "http://second.invalid:7777")!
        try client.accept(fixtureHealth("other", endpoint: other), endpoint: other, authenticated: true)
        gateway.remember(WindowReference(hostID: "other", window: terminal))
        precondition(gateway.recovery(for: terminal.id).active, "Another Mac's layout outage must not block restoration")
        try client.accept(fixtureHealth(owner, endpoint: base), endpoint: base, authenticated: false)
        precondition(gateway.recovery(for: terminal.id).active, "Another Mac's pairing must not block restoration")
        print("PASS: recovery routes pairing, retry and layout errors to the correct window")
    }

    static func checkThreadApprovalObservation() {
        let suite = "ApprovalChime.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        precondition(ThreadApprovalObservation.chimeEnabled(in: preferences))
        preferences.set(false, forKey: ThreadApprovalObservation.chimeEnabledKey)
        precondition(!ThreadApprovalObservation.chimeEnabled(in: preferences), "An explicit mute overrides the default")
        var approvals = ThreadApprovalObservation()
        precondition(!approvals.hasPending)
        precondition(!approvals.observe(["already-pending"]) && approvals.hasPending,
            "Restoring a window should show existing approvals silently")
        precondition(!approvals.observe(["already-pending"]))
        precondition(approvals.observe(["new-approval", "already-pending"]))
        precondition(!approvals.observe(["already-pending", "new-approval"]),
            "Replayed or reordered snapshots should be silent")
        precondition(!approvals.observe(["new-approval"]) && approvals.hasPending)
        precondition(!approvals.observe([]) && !approvals.hasPending,
            "Resolving the last approval should clear the badge silently")
        precondition(approvals.observe(["next-approval"]))
        print("PASS: thread approvals show a silent baseline, cue new requests, and clear on resolution")
    }

    @MainActor
    static func checkPreviewRenameRebase() async throws {
        let suite = "PreviewRenameRebase.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = URL(string: "http://rename-rebase.invalid:7777")!
        let hostID = "rename-rebase-host"
        let client = Fixture.api
        try client.accept(fixtureHealth(hostID, endpoint: base), endpoint: base, authenticated: true)
        let record = WindowRecord(id: "preview", kind: .preview, targetID: "web", ownerSessionIds: ["first"])
        let other = WindowRecord(id: "other", kind: .preview, targetID: "window:other", name: "Boss Preview")
        let reference = WindowReference(hostID: hostID, window: record)
        Fixture.layouts[base.host!] = WindowLayout(windows: [record, other])
        let store = WindowPersistence(defaults: defaults)
        try await store.synchronize(hostID: hostID, client: client)
        _ = try store.rename(reference, name: "Boss Preview")

        // Conflict with an owner change after the fetched revision. The name
        // remains pending across an app restart and merges onto the new owners.
        Fixture.beforePut = {
            Fixture.layouts[base.host!]!.revision += 1
            Fixture.layouts[base.host!]!.windows[0].ownerSessionIds = ["second"]
        }
        do {
            try await store.synchronize(hostID: hostID, client: client)
            preconditionFailure("Expected a competing layout write")
        } catch let error as CompanionError { precondition(error.statusCode == 409) }
        let restarted = WindowPersistence(defaults: defaults)
        precondition(restarted.isNamePending(reference))
        try await restarted.synchronize(hostID: hostID, client: client)
        let saved = Fixture.layouts[base.host!]!.windows
        precondition(saved.count == 2 && saved.allSatisfy { $0.name == "Boss Preview" })
        precondition(saved.first(where: { $0.sameContent(as: record) })?.ownerSessionIds == ["second"])

        _ = try restarted.rename(reference, name: "Late rename")
        Fixture.layouts[base.host!]!.windows = [other]
        Fixture.layouts[base.host!]!.revision += 1
        try await restarted.synchronize(hostID: hostID, client: client)
        precondition(Fixture.layouts[base.host!]!.windows == [other] && !restarted.isNamePending(reference),
            "A queued rename must never reopen a remotely closed preview")
        print("PASS: preview name intent survives a restart, rebases over owner changes, allows duplicate labels, and respects remote close")
    }

    @MainActor
    static func checkBranchWindows() async throws {
        let suite = "BranchWindowChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = URL(string: "http://branch.invalid:7777")!
        let source = ThreadWindowTarget(hostID: "branch-host", provider: .codex, threadID: UUID().uuidString)
        let result = ThreadWindowTarget(hostID: source.hostID, provider: .codex, threadID: UUID().uuidString)
        let worktree = ThreadWindowTarget(hostID: source.hostID, provider: .codex, threadID: UUID().uuidString)
        let store = WindowPersistence(defaults: defaults)
        var commands: [WindowCommand] = []
        var requests: [String] = []
        var beforeReply: (() async throws -> Void)?
        let client = CompanionClient(defaults: defaults, credentials: testCredentials()) { request in
            let path = request.url!.path
            let inWorktree = path == source.apiPath + "/branch-worktree"
            guard request.httpMethod == "POST", inWorktree || path == source.apiPath + "/branch" else {
                return try await Fixture.exchange(request)
            }
            guard case .openBranch = commands.last else {
                preconditionFailure("Present the branch scene before asking the Mac to fork")
            }
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody!)
            requests.append(body["requestId"]!)
            if let callback = beforeReply { beforeReply = nil; try await callback() }
            return try json(["thread": ["provider": "codex", "id": inWorktree ? worktree.threadID : result.threadID,
                "title": "Branch", "cwd": "/project", "updatedAt": 2000, "canResumeTerminal": true]], for: request)
        }
        try client.accept(fixtureHealth(source.hostID, endpoint: base), endpoint: base, authenticated: true)
        let gateway = WindowGateway(persistence: store, client: client)
        gateway.attachPresenter(UUID()) { commands.append($0) }

        var release: CheckedContinuation<Void, Never>?
        beforeReply = { await withCheckedContinuation { release = $0 } }
        let closing = Task { try await gateway.branchThread(source, worktree: false) }
        await until { release != nil }
        guard case .openBranch(let closingID) = commands.first else { preconditionFailure("Missing pending window") }
        precondition(gateway.branchProgress(for: closingID)?.worktree == false)
        precondition(gateway.threadViewerID(for: closingID) == nil && store.windows(hostID: source.hostID).isEmpty)
        try await gateway.branchThread(source, worktree: false)
        precondition(requests.count == 1 && commands == [.openBranch(closingID)], "A second tap must not fork twice")
        gateway.close(id: closingID)
        release!.resume(); release = nil
        try await closing.value
        precondition(commands == [.openBranch(closingID), .closeBranch(closingID)])
        precondition(gateway.branchProgress(for: closingID) == nil && gateway.threadViewerID(for: closingID) == nil)
        precondition(store.windows(hostID: source.hostID).isEmpty, "A late response must not reopen a closed branch")

        beforeReply = { await withCheckedContinuation { release = $0 } }
        let disconnected = Task { try await gateway.branchThread(source, worktree: true) }
        await until { release != nil }
        guard case .openBranch(let sceneID) = commands.last else { preconditionFailure("Missing worktree branch") }
        precondition(gateway.branchProgress(for: sceneID)?.worktree == true)
        gateway.observe(id: sceneID, isPresented: true, isFocused: true)
        gateway.observe(id: sceneID, isPresented: false, isFocused: false)
        let beforeSuccess = commands
        release!.resume(); release = nil
        try await disconnected.value
        let record = WindowRecord(id: sceneID, kind: .thread, targetID: "codex:\(worktree.threadID)")
        precondition(commands == beforeSuccess, "A successful branch must resolve inside the existing scene")
        precondition(gateway.branchProgress(for: sceneID) == nil && gateway.threadTarget(for: sceneID) == worktree)
        let viewer = gateway.threadViewerID(for: sceneID)
        precondition(viewer != nil && store.windows(hostID: source.hostID) == [record])
        await until { Fixture.layouts[base.host!]?.windows == [record] }
        try gateway.openThread(worktree)
        precondition(commands.last == .open(record) && gateway.threadViewerID(for: sceneID) == viewer)
        precondition(store.windows(hostID: source.hostID) == [record], "Reopening by canonical ID must reuse the scene")

        beforeReply = { throw URLError(.networkConnectionLost) }
        try await gateway.branchThread(source, worktree: false)
        guard case .openBranch(let retryID) = commands.last else { preconditionFailure("Missing retry scene") }
        precondition(gateway.branchProgress(for: retryID)?.error?.isEmpty == false)
        precondition(gateway.threadViewerID(for: retryID) == nil && store.windows(hostID: source.hostID) == [record])
        let beforeRetry = commands
        try await gateway.branchThread(source, worktree: false)
        precondition(requests.count == 4 && requests[2] == requests[3], "A lost response must retain the request ID")
        precondition(commands == beforeRetry && gateway.branchProgress(for: retryID) == nil)
        precondition(gateway.threadTarget(for: retryID) == result && gateway.threadViewerID(for: retryID) != nil)
        precondition(store.windows(hostID: source.hostID).count == 2)
        print("PASS: pending branch scenes survive disconnect, honor close, and resolve or retry without duplicate forks")
    }

    @MainActor
    static func checkBranchReplacement() async throws {
        let suite = "BranchReplacement.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = URL(string: "http://branch-replacement.invalid:7777")!
        let source = ThreadWindowTarget(hostID: "replacement-host", provider: .codex, threadID: UUID().uuidString)
        let target = ThreadWindowTarget(hostID: source.hostID, provider: .codex, threadID: UUID().uuidString)
        var requests: [String] = []
        var commands: [WindowCommand] = []
        var loseReply = true
        let client = CompanionClient(defaults: defaults, credentials: testCredentials()) { request in
            guard request.url?.path == source.apiPath + "/branch-worktree" else { return try await Fixture.exchange(request) }
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody!)
            requests.append(body["requestId"]!)
            let saved = WindowPersistence(defaults: defaults).pendingBranches
            precondition(saved.count == 1 && saved.first?.requestID.uuidString == requests.last,
                "The intent must already be on disk when dispatch begins")
            if loseReply { throw URLError(.networkConnectionLost) }
            return try json(["thread": ["provider": "codex", "id": target.threadID, "title": "Fork", "cwd": "/project",
                "updatedAt": 2000, "canResumeTerminal": true]], for: request)
        }
        try client.accept(fixtureHealth(source.hostID, endpoint: base), endpoint: base, authenticated: true)
        func launch(replacing: Bool = false) -> WindowGateway {
            commands.removeAll()
            let gateway = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: client, restoringScenes: replacing)
            gateway.attachPresenter(UUID()) { commands.append($0) }
            return gateway
        }

        try await launch().branchThread(source, worktree: true)
        guard case .openBranch(let id) = commands.first else { preconditionFailure("Missing original pending branch") }
        let replacement = launch(replacing: true)
        replacement.discardPendingBranch(id, replacing: true)
        precondition(commands.isEmpty, "Give system-restored scenes time to reattach")
        replacement.finishSceneRestoration()
        precondition(commands == [.openBranch(id)] && requests.count == 1)
        precondition(replacement.branchProgress(for: id)?.error != nil && replacement.branchProgress(for: id)?.source == source)
        precondition(replacement.branchProgress(for: id)?.worktree == true && replacement.threadViewerID(for: id) == nil)
        replacement.observe(id: id, isPresented: true, isFocused: true)
        replacement.observe(id: id, isPresented: false, isFocused: false)

        let restored = launch(replacing: true)
        restored.observe(id: id, isPresented: true, isFocused: true)
        restored.finishSceneRestoration()
        precondition(commands.isEmpty && requests.count == 1, "A restored scene must not reopen or repeat the write")
        loseReply = false
        try await restored.branchThread(source, worktree: true)
        let record = WindowRecord(id: id, kind: .thread, targetID: "codex:\(target.threadID)")
        precondition(requests.count == 2 && requests[0] == requests[1] && commands.isEmpty)
        precondition(restored.threadTarget(for: id) == target && restored.threadViewerID(for: id) != nil)
        precondition(WindowPersistence(defaults: defaults).pendingBranches.isEmpty)
        await until { Fixture.layouts[base.host!]?.windows == [record] }

        // Open the catalog entry before the next app has fetched the saved
        // layout. Rebase onto its established scene instead of saving a second ID.
        let cold = launch()
        try cold.openThread(target)
        await until { cold.threadTarget(for: id) == target }
        precondition(Fixture.layouts[base.host!]?.windows == [record] && cold.branchProgress(for: id) == nil)
        try cold.openThread(target)
        precondition(commands.last == .open(record) && requests.count == 2)
        loseReply = true
        try await cold.branchThread(source, worktree: true)
        guard case .openBranch(let discardedID) = commands.last else { preconditionFailure("Missing second pending window") }
        precondition(discardedID != id && requests[2] != requests[1])
        cold.discardPendingBranch(discardedID)
        let afterClose = launch()
        precondition(afterClose.branchProgress(for: discardedID) == nil && requests.count == 3)
        precondition(!commands.contains(.openBranch(discardedID)) && WindowPersistence(defaults: defaults).pendingBranches.isEmpty)
        // A crash between queuing the real open and removing its placeholder
        // must not restore the placeholder once the outbox is acknowledged.
        let interrupted = WindowPersistence(defaults: defaults)
        try interrupted.set(WindowReference(hostID: source.hostID, window: record), isOpen: true)
        let stale = BranchIntent(hostID: source.hostID, threadID: source.threadID,
                                 worktree: true, requestID: UUID(uuidString: requests[0])!)
        try interrupted.saveBranch(stale)
        let recovered = WindowPersistence(defaults: defaults)
        precondition(recovered.pendingBranches.isEmpty)
        try await recovered.synchronize(hostID: source.hostID, client: client)
        precondition(WindowPersistence(defaults: defaults).pendingBranches.isEmpty)
        print("PASS: replacement recovers the same branch only for explicit retry, preserves canonical identity, and respects permanent discard")
    }

    @MainActor
    static func checkCodexResume() async throws {
        let suite = "CodexResumeChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = URL(string: "http://codex.invalid:7777")!
        let client = Fixture.api
        try client.accept(fixtureHealth("codex-host", endpoint: base), endpoint: base, authenticated: true)
        let gateway = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: client)
        var opened: [String] = []
        gateway.attachPresenter(UUID()) { if case .open(let window) = $0 { opened.append(window.id) } }
        let thread = ThreadSummary(provider: .codex, id: "00000000-0000-4000-8000-000000000001", title: "Saved thread",
            cwd: "/original/folder", updatedAt: 2000, canResumeTerminal: true, pinned: nil, live: nil)
        Fixture.beforeResumeReply = { throw URLError(.networkConnectionLost) }
        do {
            try await gateway.resumeThreadTerminal(thread, hostID: "codex-host")
            preconditionFailure("Expected lost reply")
        } catch {}
        precondition(opened.isEmpty)
        try await gateway.resumeThreadTerminal(thread, hostID: "codex-host")
        precondition(Fixture.resumeIDs.count == 2 && Fixture.resumeIDs[0] == Fixture.resumeIDs[1],
            "A lost resume reply must retain the operation ID")
        let id = Fixture.resumeIDs[0]
        precondition(opened == [id] && gateway.terminalPayload(for: id)?.workspaceId == "codex-directory")
        precondition(gateway.terminalPayload(for: id)?.title == "Codex Coordinator")
        let threadID = gateway.terminalPayload(for: id)!.codexThreadId!
        do {
            try await gateway.rename(id: id, name: "Wrong thread", target: .thread("stale"))
            preconditionFailure("Should reject a stale thread")
        } catch is CompanionError {}
        try await gateway.rename(id: id, name: "  Boss Notes  ", target: .thread(threadID))
        precondition(opened == [id] && gateway.terminalPayload(for: id)?.title == "Boss Notes")
        precondition(Fixture.sessions[base.host!]!.first?.codexThreadId == thread.id)
        gateway.observe(id: id, isPresented: true, isFocused: true)
        gateway.close(id: id)
        try await gateway.resumeThreadTerminal(thread, hostID: "codex-host")
        precondition(opened == [id, id] && Fixture.sessions[base.host!]?.count == 1,
            "Resuming after an explicit close must reopen the existing terminal")
        gateway.observe(id: id, isPresented: true, isFocused: true)
        gateway.observe(id: id, isPresented: false, isFocused: false)
        precondition(WindowPersistence(defaults: defaults).windows(hostID: "codex-host").count == 1,
            "A disconnect must not remove resume window intent")
        let recovered = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: client)
        recovered.attachPresenter(UUID()) { _ in }
        await client.refreshSessions(hostID: "codex-host", force: true)
        precondition(recovered.terminalPayload(for: id) != nil,
            "Thread terminals must recover from session snapshots without a launcher action")
        precondition(recovered.terminalPayload(for: id)?.title == "Boss Notes")
        precondition(Fixture.resumeIDs.count == 3, "Restoration must not launch another Codex process")

        var closeRelease: CheckedContinuation<Void, Never>?
        Fixture.beforeResumeReply = { await withCheckedContinuation { closeRelease = $0 } }
        let closing = Task { try await gateway.resumeThreadTerminal(thread, hostID: "codex-host") }
        await until { closeRelease != nil }
        gateway.close(id: id)
        closeRelease!.resume()
        try await closing.value
        precondition(opened == [id, id] && WindowPersistence(defaults: defaults).windows(hostID: "codex-host").isEmpty,
            "An explicit close must win over an older resume reply")

        let other = ThreadSummary(provider: .codex, id: "00000000-0000-4000-8000-000000000002", title: "Other",
            cwd: "/original/folder", updatedAt: 2000, canResumeTerminal: true, pinned: nil, live: nil)
        var release: CheckedContinuation<Void, Never>?
        Fixture.beforeResumeReply = { await withCheckedContinuation { release = $0 } }
        let late = Task { try? await gateway.resumeThreadTerminal(other, hostID: "codex-host") }
        await until { release != nil }
        let elsewhere = URL(string: "http://elsewhere.invalid:7777")!
        try client.accept(fixtureHealth("other-host", endpoint: elsewhere), endpoint: elsewhere, authenticated: true)
        release!.resume()
        _ = await late.value
        precondition(opened == [id, id], "A late resume cannot open a window after switching Macs")
        let threadStore = WindowPersistence(defaults: defaults)
        let threadRecord = WindowRecord(id: "codex-thread-scene", kind: .thread, targetID: thread.key)
        try threadStore.set(WindowReference(hostID: "codex-host", window: threadRecord), isOpen: true)
        let threadGateway = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: client)
        var restoredThreads: [WindowRecord] = []
        threadGateway.attachPresenter(UUID()) { if case .open(let window) = $0 { restoredThreads.append(window) } }
        precondition(restoredThreads == [threadRecord])
        precondition(threadGateway.threadTarget(for: threadRecord.id)?.threadID == thread.id)
        let viewerID = threadGateway.threadViewerID(for: threadRecord.id)!
        threadGateway.observe(id: threadRecord.id, isPresented: true, isFocused: true)
        precondition(!threadGateway.canDictateThread(threadRecord.id))
        threadGateway.updateThreadTitle(threadRecord.id, viewerID: viewerID, replacing: nil, with: thread.title)
        precondition(threadGateway.canRename(threadRecord.id))
        let priorInputs = Fixture.threadVoiceBodies.count
        try await threadGateway.rename(id: threadRecord.id, name: "  Shared chat title  ", target: .thread(thread.id))
        threadGateway.updateThreadTitle(threadRecord.id, viewerID: viewerID, replacing: thread.title, with: "Old poll")
        precondition(threadGateway.threadTitle(for: threadRecord.id) == "Shared chat title")
        precondition(Fixture.threadVoiceBodies.count == priorInputs && !threadGateway.canDictateThread(threadRecord.id))
        precondition(Fixture.requests.contains("POST /api/threads/codex/\(thread.id)/rename"))
        threadGateway.updateThreadTitle(threadRecord.id, viewerID: viewerID, replacing: "Shared chat title", with: "Desktop edit")
        precondition(threadGateway.threadTitle(for: threadRecord.id) == "Desktop edit")
        threadGateway.updateThreadVoice(threadRecord.id, viewerID: viewerID, available: true)
        precondition(threadGateway.canDictateThread(threadRecord.id))
        let dictated = TerminalVoiceCommand(targetID: threadRecord.id, commandID: UUID().uuidString,
            text: "Review the changes", destination: .thread)
        try await threadGateway.submitThreadDictation(dictated)
        let sent = Fixture.threadVoiceBodies.last!
        precondition(sent["viewerId"] as? String == viewerID.uuidString)
        precondition(sent["requestId"] as? String == dictated.commandID && sent["text"] as? String == dictated.text)
        precondition(sent["allowSteering"] as? Bool == true)
        precondition(Fixture.requests.contains("POST /api/threads/codex/\(thread.id)/turns"))
        threadGateway.observe(id: threadRecord.id, isPresented: false, isFocused: false)
        precondition(!threadGateway.canDictateThread(threadRecord.id))
        precondition(threadGateway.threadViewerID(for: threadRecord.id) == viewerID)
        precondition(Fixture.closedThreadViewers.isEmpty)
        precondition(WindowPersistence(defaults: defaults).windows(hostID: "codex-host") == [threadRecord])
        threadGateway.close(id: threadRecord.id)
        precondition(threadGateway.threadViewerID(for: threadRecord.id) == nil)
        precondition(WindowPersistence(defaults: defaults).windows(hostID: "codex-host").isEmpty)
        try threadGateway.open(id: threadRecord.id)
        precondition(threadGateway.threadViewerID(for: threadRecord.id) != viewerID)
        threadGateway.updateThreadTitle(threadRecord.id, viewerID: viewerID, replacing: nil, with: "Retired")
        precondition(threadGateway.threadTitle(for: threadRecord.id) == nil)
        threadGateway.observe(id: threadRecord.id, isPresented: true, isFocused: true)
        threadGateway.updateThreadVoice(threadRecord.id, viewerID: viewerID, available: true)
        precondition(!threadGateway.canDictateThread(threadRecord.id), "A retired viewer cannot enable dictation")
        await until { Fixture.closedThreadViewers == [viewerID.uuidString] }
        print("PASS: Codex resumes preserve retry identity, and explicit thread close retires only the old viewer")

        func retry(_ target: LaunchTarget) async throws {
            Fixture.loseLaunchReply = true
            do {
                try await threadGateway.launchWorkspace(workspaceID: "codex-directory", hostID: "other-host", action: .open(target))
                preconditionFailure("Expected a lost launch reply")
            } catch let error as URLError where error.code == .networkConnectionLost {}
            try await threadGateway.launchWorkspace(workspaceID: "codex-directory", hostID: "other-host", action: .open(target))
        }
        try await retry(.codexThread)
        precondition(restoredThreads.last?.kind == .thread)
        precondition(!Fixture.requests.contains("POST /api/workspaces/codex-directory/sessions"))
        try await retry(.codex)
        precondition(restoredThreads.last?.kind == .terminal)
        precondition(Fixture.threadLaunchIDs.count == 2 && Set(Fixture.threadLaunchIDs).count == 1)
        precondition(Fixture.sessions[elsewhere.host!]?.count == 1)
        try await threadGateway.newShell(for: restoredThreads.last!.id)
        precondition(Fixture.sessions[elsewhere.host!]?.count == 2, "New Shell must have a fresh ID")
        print("PASS: Codex and Codex CLI open different windows in the selected worktree")
        Fixture.loseToolReply = true
        do {
            try await threadGateway.launchWorkspace(workspaceID: "codex-directory", hostID: "other-host", action: .shared(.claude))
            preconditionFailure("Expected a lost terminal response")
        } catch {}
        try await threadGateway.launchWorkspace(workspaceID: "codex-directory", hostID: "other-host", action: .shared(.claude))
        precondition(Fixture.toolIDs.count == 2 && Fixture.worktreeIDs == [Fixture.toolIDs[0]])
        precondition(Fixture.toolIDs[0] == Fixture.toolIDs[1])
        try await threadGateway.launchWorkspace(workspaceID: "codex-directory", hostID: "other-host", action: .shared(.claude))
        precondition(Fixture.toolIDs[2] != Fixture.toolIDs[1] && Fixture.worktreeIDs == [Fixture.toolIDs[0], Fixture.toolIDs[2]])
        print("PASS: shared worktree and terminal reuse one ID through a lost reply and retire it after success")

        // Repos loses the reply. Threads completes the launch for that same
        // worktree. The next tap in Repos must start a fresh launch.
        let repo = RecentRepoSummary(nameWithOwner: "test/project", isPrivate: false,
            defaultBranch: "main", owner: .init(avatarUrl: ""))
        threadGateway.launcher.selectedTool = .codexThread
        Fixture.loseLaunchReply = true
        await threadGateway.launcher.launch(repo)
        let first = Fixture.preparations[0]
        try await threadGateway.launchWorkspace(workspaceID: "worktree-" + first, hostID: "other-host", action: .open(.codexThread))
        await threadGateway.launcher.launch(repo)
        guard Set(Fixture.preparations).count == 2,
              Fixture.threadLaunchIDs.suffix(3) == [first, first, Fixture.preparations[1]] else {
            throw CompanionError(message: "Threads acknowledged the launch but Repos reused its ID")
        }
        print("PASS: completing a repo launch through Threads retires the shared request ID")
    }

    @MainActor
    static func checkPresentationReadiness() async throws {
        let suite = "PresentationReadiness.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); Fixture.presentationProbe = nil }
        let client = Fixture.api
        let gateway = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: client)
        Fixture.layouts["fixture.invalid"] = WindowLayout()
        Fixture.presentationProbe = UUID().uuidString
        Fixture.presentationReplies = []
        let snapshot = HostSessionsResponse(sessions: [])
        await client.onSessionSnapshot?(snapshot, client.current!)
        precondition(Fixture.presentationReplies.last == false, "Background or absent scenes cannot claim availability")
        let launcher = UUID(), terminal = UUID()
        gateway.attachPresenter(launcher) { _ in }
        gateway.attachPresenter(terminal) { _ in }
        gateway.detachPresenter(launcher)
        await client.onSessionSnapshot?(snapshot, client.current!)
        precondition(Fixture.presentationReplies.last == true, "A terminal presenter can respond with the launcher closed")
        Fixture.beforeLayout = { gateway.detachPresenter(terminal) }
        await client.onSessionSnapshot?(snapshot, client.current!)
        precondition(Fixture.presentationReplies.last == false, "Evaluate readiness after the reply; a delayed read cannot reuse foreground state")
        precondition(Fixture.layouts["fixture.invalid"]!.windows.isEmpty && Fixture.layouts["fixture.invalid"]!.presentationProbe == nil,
            "Availability creates no desired windows or persisted challenges")
        print("PASS: fresh presentation probes follow active scene adapters, survive launcher closure, and reject background/late readiness")
    }

    @MainActor
    static func checkDelayedProbe() async throws {
        let suite = "DelayedProbe.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); Fixture.presentationProbe = nil }
        let client = Fixture.api
        let store = WindowPersistence(defaults: defaults)
        let gateway = WindowGateway(persistence: store, client: client)
        client.onConnected = nil
        let host = client.current!.id
        let first = URL(string: "http://fixture.invalid:7777")!
        let second = URL(string: "http://probe.invalid:7777")!
        defer { Fixture.layouts[first.host!] = nil; Fixture.layouts[second.host!] = nil }
        let stale = WindowRecord(id: "stale", kind: .terminal, targetID: "stale")
        let local = WindowRecord(id: "local", kind: .terminal, targetID: "local")
        var commands: [WindowCommand] = []
        gateway.attachPresenter(UUID()) { commands.append($0) }
        Fixture.layouts[first.host!] = WindowLayout(windows: [stale])
        Fixture.presentationProbe = UUID().uuidString
        var release: CheckedContinuation<Void, Never>?
        Fixture.beforeProbeReply = { await withCheckedContinuation { release = $0 } }
        let old = Task { await client.refreshSessions() }
        await until { release != nil }
        let replies = Fixture.presentationReplies.count
        try client.accept(fixtureHealth("secondary", endpoint: second), endpoint: second, authenticated: true)
        await client.refreshSessions()
        precondition(Fixture.presentationReplies.count > replies, "Another Mac must be able to answer while the first is held")
        Fixture.layouts[first.host!] = WindowLayout()
        try client.accept(fixtureHealth(host, endpoint: first), endpoint: first, authenticated: true)
        await client.refreshSessions()
        precondition(Fixture.presentationReplies.count >= replies + 2, "The new revision must supersede the old probe")
        try store.set(WindowReference(hostID: host, window: local), isOpen: true)
        release!.resume()
        await old.value
        precondition(commands.isEmpty && store.windows(hostID: host) == [local])
        precondition(Fixture.layouts[first.host!]!.windows.isEmpty && WindowPersistence(defaults: defaults).windows(hostID: host) == [local])
        await client.refreshSessions()
        precondition(Fixture.layouts[first.host!]!.windows == [local] && commands == [.open(local)])
        // A reopen during a held close needs a follow-up save without another poll.
        var finishClose: CheckedContinuation<Void, Never>?
        Fixture.beforePut = { await withCheckedContinuation { finishClose = $0 } }
        gateway.close(id: local.id)
        await until { finishClose != nil }
        try gateway.open(id: local.id)
        finishClose!.resume()
        await until { Fixture.layouts[first.host!]?.revision == 3 }
        precondition(Fixture.layouts[first.host!]!.windows == [local])
        precondition(commands == [.open(local), .close(local), .open(local)])
        print("PASS: retired probes cannot present or save, and overlapping changes flush on the current route")
    }

    @MainActor
    static func checkClosingAndEnding() async throws {
        let suite = "WindowGatewayStopChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = URL(string: "http://stop-fixture.invalid:7777")!
        let target = ConnectedHost(id: "stop-host")
        let window = WindowRecord(id: "stop-session", kind: .terminal, targetID: "stop-session")
        let reference = WindowReference(hostID: target.id, window: window)
        let session = HostSession(id: window.id, workspaceId: "workspace",
            title: "Shell", cwd: "/project")
        let other = HostSession(id: "other-session", workspaceId: "workspace",
            title: "Other shell", cwd: "/project")
        Fixture.layouts[base.host!] = WindowLayout(windows: [window])
        Fixture.sessions[base.host!] = [session, other]
        let store = WindowPersistence(defaults: defaults)
        try store.set(reference, isOpen: true)
        let client = Fixture.api
        try client.accept(fixtureHealth(target.id, endpoint: base), endpoint: base, authenticated: true)
        let gateway = WindowGateway(persistence: store, client: client)
        var dismissals = 0
        gateway.attachPresenter(UUID()) { if case .close = $0 { dismissals += 1 } }
        await gateway.client.onSessionSnapshot?(HostSessionsResponse(sessions: [session, other]), target)
        gateway.observe(id: window.id, isPresented: true, isFocused: true)
        let requestStart = Fixture.requests.count

        gateway.close(id: window.id)
        precondition(dismissals == 1 && store.windows(hostID: target.id).isEmpty)
        precondition(Fixture.sessions[base.host!]?.count == 2, "Close Window keeps every Mac session")
        precondition(!Fixture.requests.dropFirst(requestStart).contains(where: { $0.hasPrefix("DELETE") }))

        gateway.observe(id: window.id, isPresented: false, isFocused: false)
        let reopen = gateway.runningTerminals(hostID: target.id).first { $0.id == window.id }
        precondition(reopen != nil && reopen?.isPresented == false)
        try gateway.open(id: reopen!.id)
        gateway.observe(id: window.id, isPresented: true, isFocused: true)
        Fixture.beforeEndSessionReply = { throw URLError(.networkConnectionLost) }
        do { try await gateway.endSession(id: window.id); preconditionFailure("Expected end-session failure") }
        catch {}
        precondition(dismissals == 1 && store.windows(hostID: target.id) == [window],
            "Failed termination must leave the window open for retry")
        precondition(Fixture.sessions[base.host!]?.count == 2)

        try await gateway.endSession(id: window.id)
        precondition(dismissals == 2 && store.windows(hostID: target.id).isEmpty)
        precondition(Fixture.sessions[base.host!]?.map(\.id) == [other.id], "End Session stops only its target")
        let requests = Array(Fixture.requests.dropFirst(requestStart))
        precondition(requests.filter { $0 == "DELETE /api/sessions/\(window.id)" }.count == 2)
        precondition(!requests.contains(where: { $0.hasPrefix("POST /api/workspaces/") }),
            "Closing and reopening must not create replacement processes")
        print("PASS: closing preserves Mac sessions; ending waits for acknowledgement, survives failure, and stops only its target")
    }

    @MainActor
    static func accept(_ target: ConnectedHost, in connection: CompanionClient) throws {
        let hostname = ["host-1": "fixture", "host-2": "other", "names-host": "names"][target.id]!
        let endpoint = URL(string: "http://\(hostname).invalid:7777")!
        try connection.accept(fixtureHealth(target.id, endpoint: endpoint), endpoint: endpoint, authenticated: true)
    }

    @MainActor
    static func until(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Condition timed out")
    }
}
