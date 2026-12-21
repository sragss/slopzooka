import Foundation

// Compile with the production client, launcher, and models.
// This transport deliberately returns after cancellation to exercise stale completions.
@MainActor
enum Fixture {
    static var pending: [CheckedContinuation<Void, Never>] = []
    static var sessionIDs: [String] = []
    static var creationIDs: [String] = []
    static var pairRequests = 0
    static var pendingPair: CheckedContinuation<Void, Never>?
    static var healthRequests: [URL] = []
    static var healthReply: ((URL) async throws -> CompanionHealthResponse)?
    static var api: CompanionClient { CompanionClient(defaults: CompanionTestPreferences.defaults, credentials: testCredentials(), exchange: exchange) }
    static func exchange(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let base = origin(request.url!)
        let path = request.url!.path
        if path == "/api/pair" {
            pairRequests += 1
            await withCheckedContinuation { pendingPair = $0 }
            throw CompanionError(message: "Wrong code")
        }
        if path == "/health", let reply = healthReply {
            healthRequests.append(base)
            let health = try await reply(base)
            return try json(["hostId": health.hostId, "paired": health.paired,
                "protocolVersion": health.protocolVersion, "controlOrigin": health.controlOrigin,
                "logFilePath": health.logFilePath], for: request)
        }
        if path == "/api/repos/create-and-launch" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            creationIDs.append(body["requestId"] as! String)
            if creationIDs.count <= 2 { await withCheckedContinuation { pending.append($0) } }
            return try json(["localCheckoutPath": "/fixture", "worktreePath": "/fixture", "branchName": "test",
                "baseRef": "main", "wasCloned": false, "workspaceId": "fixture",
                "repo": ["name": "fixture", "nameWithOwner": "test/fixture", "url": "", "sshUrl": "",
                    "pushedAt": "2026-01-01T00:00:00Z", "isPrivate": true, "defaultBranch": "main",
                    "owner": ["login": "test", "avatarUrl": ""]]], for: request)
        }
        if path == "/api/workspaces/fixture/sessions" {
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let id = body["sessionId"] as! String
            sessionIDs.append(id)
            if sessionIDs.count > 1 {
                let session = HostSession(id: id, workspaceId: "fixture", title: "Shell", cwd: "/fixture")
                return try json(["session": sessionJSON(session)], for: request)
            }
        }
        throw CompanionError(message: "fixture failure")
    }
}
@main
struct LauncherStateChecks {
    @MainActor
    static func main() async throws {
        defer { CompanionTestPreferences.clean() }
        try checkWidgetProjects()
        var speech = SpeechEndpoint()
        precondition(!speech.shouldFinish(at: 100), "Silence without words must never send")
        speech.received("hello", at: 100)
        precondition(!speech.shouldFinish(at: 101.4), "Short pauses must not send")
        speech.heardVoice(at: 101.3)
        precondition(!speech.shouldFinish(at: 102), "Continuing speech extends the pause window")
        precondition(speech.shouldFinish(at: 102.8), "A completed phrase should send after a pause")
        speech.received("hello world", at: 103)
        precondition(!speech.shouldFinish(at: 104), "Late recognition results get time to settle")
        speech = SpeechEndpoint()
        precondition(!speech.shouldFinish(at: 200), "A new recording must not inherit old words")
        print("PASS: dictation waits for words and a pause, extends for speech, and resets between recordings")
        var meter = SpeechLevelMeter()
        func measure(_ samples: [Float]) -> [Double] {
            samples.withUnsafeBufferPointer { meter.receive(samples: $0, sampleRate: 48_000) }
        }
        precondition(measure(Array(repeating: 0, count: 960)).allSatisfy { $0 == 0 })
        let quiet = measure(Array(repeating: 0.005, count: 960))
        let loud = measure(Array(repeating: 0.1, count: 960))
        precondition(zip(loud, quiet).allSatisfy { $0 > $1 && $1 > 0 },
            "Every bar must react to current microphone energy in the first callback")
        let onset = Array(repeating: Float(0), count: 3840) + Array(repeating: Float(0.1), count: 960)
        precondition(measure(onset) == loud, "Older silence in a large input buffer must not dilute a new onset")
        let ended = Array(repeating: Float(0.1), count: 3840) + Array(repeating: Float(0), count: 960)
        precondition(measure(ended).allSatisfy { $0 == 0 }, "Old speech must not linger across four later callbacks")
        precondition(measure(Array(repeating: 10, count: 960)).allSatisfy { $0 >= 0 && $0 <= 1 })
        precondition(measure([]).allSatisfy { $0 == 0 })
        print("PASS: all five waveform bars use the newest 20 ms, react to onset immediately, stay bounded, and drop old speech")
        let terminal = URL(string: "http://Mac:7777/terminal?sessionId=fixture")!
        precondition(TerminalNavigation.allows(URL(string: "http://mac:7777/terminal?sessionId=fixture")!, document: terminal))
        precondition(TerminalNavigation.allows(URL(string: "http://mac/terminal")!, document: URL(string: "http://Mac:80/terminal")!))
        for rejected in ["http://other:7777/terminal", "https://mac:7777/terminal", "http://mac:7778/terminal", "http://mac:7777/dashboard", "http://user:pass@mac:7777/terminal"] {
            precondition(!TerminalNavigation.allows(URL(string: rejected)!, document: terminal))
        }
        precondition(LaunchTarget.antigravity.workspaceProfile == "antigravity")
        precondition(LaunchTarget.codexThread.openTitle == "New Codex Chat")
        precondition(LaunchTarget.allCases.filter { $0 != .codexThread }.allSatisfy {
            $0.openTitle.hasPrefix("Open") && $0.openTitle.contains($0.title)
        }, "Each worktree action must identify the tool it actually launches")
        let gateway = WindowGateway(persistence: WindowPersistence(defaults: CompanionTestPreferences.defaults), client: Fixture.api)
        defer { withExtendedLifetime(gateway) {} }
        let state = gateway.launcher
        state.selectedTool = .terminal
        let fixtureBase = URL(string: "http://fixture.invalid")!
        try! state.client.accept(fixtureHealth("fixture", endpoint: fixtureBase), endpoint: fixtureBase, authenticated: true)
        state.client.host = "fixture.invalid"
        let first = Task { await state.createRepoAndLaunch(owner: "test", repoName: "one", isPrivate: true) }
        while Fixture.pending.count < 1 { await Task.yield() }
        precondition(state.isMutatingWorkspace)
        first.cancel()
        state.cancelRepoCreation()
        precondition(!state.isMutatingWorkspace, "Dismissal must immediately unlock project controls")
        let second = Task { await state.createRepoAndLaunch(owner: "test", repoName: "two", isPrivate: true) }
        while Fixture.pending.count < 2 { await Task.yield() }
        Fixture.pending[0].resume()
        let firstResult = await first.value
        precondition(!firstResult)
        precondition(state.isCreatingRepo, "An old completion must not unlock a newer operation")
        precondition(Fixture.sessionIDs.isEmpty, "Cancellation must not launch a late terminal")
        Fixture.pending[1].resume()
        let secondResult = await second.value
        precondition(!secondResult)
        precondition(!state.isMutatingWorkspace)
        precondition(state.repoCreationError == "fixture failure", "Creation errors must remain visible inside the sheet")

        let retried = await state.createRepoAndLaunch(owner: "test", repoName: "two", isPrivate: true)
        precondition(retried && Fixture.creationIDs.count == 2 && Fixture.sessionIDs == [Fixture.creationIDs[1], Fixture.creationIDs[1]],
            "Retry must reuse the prepared repo and launch identity")
        let fresh = await state.createRepoAndLaunch(owner: "test", repoName: "two", isPrivate: true)
        precondition(fresh && Set(Fixture.creationIDs).count == 3 && Fixture.sessionIDs.suffix(2) == Fixture.creationIDs.suffix(2),
            "Acknowledgement must retire the pending identity")

        state.client.host = "fixture.invalid:17777"
        let pairingBase = URL(string: "http://fixture.invalid:17777")!
        try! state.client.accept(fixtureHealth("fixture", endpoint: pairingBase), endpoint: pairingBase, authenticated: false)
        state.client.pairingCode = "1234"
        let pairing = Task { await state.client.pair() }
        while Fixture.pendingPair == nil { await Task.yield() }
        await state.client.pair()
        precondition(Fixture.pairRequests == 1, "Auto-submit must not send duplicate requests")
        Fixture.pendingPair?.resume()
        await pairing.value
        precondition(!state.client.isPairing && state.client.pairingCode.isEmpty)
        precondition(state.client.pairingError == "http://fixture.invalid:17777\nWrong code")
        print("PASS: cancellation unlocks controls, stale completions cannot launch or reset newer work, errors remain visible, pairing submits once")

        // Both startup paths share one queue, even when Bonjour arrives first.
        let saved = "mac.local:7777", discovered = "mac.local:17777"
        let savedPreference = UserDefaults.standard.object(forKey: "companionHost")
        defer { UserDefaults.standard.set(savedPreference, forKey: "companionHost") }
        for savedFails in [false, true] {
            let startup = Fixture.api
            startup.host = saved
            Fixture.healthRequests = []
            var release: CheckedContinuation<Void, Never>?
            Fixture.healthReply = { base in
                if base.port == 7777 {
                    await withCheckedContinuation { release = $0 }
                    if savedFails { throw URLError(.cannotConnectToHost) }
                }
                return health(base: base)
            }
            let attempt = Task { await startup.maybeAutoConnect(candidateHosts: [discovered]) }
            while release == nil { await Task.yield() }
            await startup.maybeAutoConnect(candidateHosts: [startup.normalizedHost])
            await startup.maybeAutoConnect(candidateHosts: [discovered])
            precondition(Fixture.healthRequests.map(\.port) == [7777], "Discovery and retries must not race the saved host")
            release!.resume()
            await attempt.value
            precondition(Fixture.healthRequests.map(\.port) == (savedFails ? [7777, 17777] : [7777]))
            precondition((try? startup.endpoint(for: startup.current!.id).port) == (savedFails ? 17777 : 7777))
            precondition(startup.needsPairing, "An unpaired saved host remains selected instead of falling through to another instance")
        }
        print("PASS: saved-host priority, serialized discovery/retries, and fallback distinguish companions on different ports")

        let cancellationClient = Fixture.api
        var releaseCancelledCheck: CheckedContinuation<Void, Never>?
        Fixture.healthReply = { base in
            if base.port == 7777 {
                await withCheckedContinuation { releaseCancelledCheck = $0 }
            }
            return health(base: base)
        }
        let cancelledCheck = Task {
            await cancellationClient.select(DiscoveredCompanion(id: "mac", name: "Studio Mac",
                candidateHosts: ["mac.local:7777", "mac.local:17777"]))
        }
        while releaseCancelledCheck == nil { await Task.yield() }
        precondition(cancellationClient.isChecking && !cancellationClient.isActivelyReconnecting)
        await cancellationClient.cancelConnection()
        precondition(!cancellationClient.isChecking && cancellationClient.current == nil && cancellationClient.host.isEmpty)
        releaseCancelledCheck!.resume()
        await cancelledCheck.value
        precondition(cancellationClient.current == nil, "Cancellation suppresses both stale replies and address fallback")
        Fixture.healthReply = { base in
            if base.port == 7777 { throw URLError(.cannotConnectToHost) }
            return health(base: base)
        }
        await cancellationClient.select(DiscoveredCompanion(id: "mac", name: "Studio Mac",
            candidateHosts: ["mac.local:7777", "mac.local:17777"]))
        precondition(cancellationClient.needsPairing && cancellationClient.normalizedHost == "mac.local:17777")
        Fixture.pendingPair = nil
        cancellationClient.pairingCode = "1234"
        let cancelledPair = Task { await cancellationClient.pair() }
        while Fixture.pendingPair == nil { await Task.yield() }
        await cancellationClient.cancelConnection()
        let oldPairReply = Fixture.pendingPair
        Fixture.pendingPair = nil
        cancellationClient.pairingCode = "6543"
        let replacementPair = Task { await cancellationClient.pair() }
        while Fixture.pendingPair == nil { await Task.yield() }
        oldPairReply?.resume()
        await cancelledPair.value
        precondition(cancellationClient.isPairing && cancellationClient.pairingError == nil,
            "A cancelled pairing reply cannot clear or overwrite its replacement")
        Fixture.pendingPair?.resume()
        await replacementPair.value
        print("PASS: Cancel restores Mac selection and rejects late discovery and pairing completions")

        // A manual selection supersedes discovery or a previous manual request.
        for oldFails in [false, true] {
            let client = Fixture.api
            var release: CheckedContinuation<Void, Never>?
            var connected: [Int] = []
            client.onConnected = { connected.append(try! client.endpoint(for: $0.id).port!) }
            Fixture.healthReply = { base in
                if base.port == 7777 {
                    await withCheckedContinuation { release = $0 }
                    if oldFails { throw URLError(.cannotConnectToHost) }
                }
                return health(base: base)
            }
            let old = Task { await client.select("mac.local:7777") }
            while release == nil { await Task.yield() }
            await client.select("mac.local:17777")
            release!.resume()
            await old.value
            precondition((try? client.endpoint(for: client.current!.id).port) == 17777 && connected == [17777])
            precondition(client.needsPairing && client.host == "mac.local:17777")
            guard case .success = client.healthState else { preconditionFailure("Old reply replaced selection") }
            precondition(client.health?.hostId == "host-17777")
        }
        let client = Fixture.api
        Fixture.healthReply = { base in health(base: base) }
        await client.select("mac.local:7777")
        client.pairingCode = "1234"
        Fixture.pendingPair = nil
        let oldPair = Task { await client.pair() }
        while Fixture.pendingPair == nil { await Task.yield() }
        await client.select("mac.local:17777")
        client.pairingCode = "6543"
        Fixture.pendingPair!.resume()
        await oldPair.value
        precondition(client.pairingError == nil && client.pairingCode == "6543")
        precondition((try? client.endpoint(for: client.current!.id).port) == 17777 && !client.isPairing)
        let accepted = client.current
        do {
            try client.accept(health(base: try! client.endpoint(for: accepted!.id), version: 2), endpoint: try! client.endpoint(for: accepted!.id), authenticated: true)
            preconditionFailure("Incompatible protocol must be rejected")
        } catch { precondition(client.current == accepted) }
        do {
            let url = try client.endpoint(for: accepted!.id)
            var otherChannel = health(base: url)
            otherChannel.devBuild = UUID().uuidString
            try client.accept(otherChannel, endpoint: url, authenticated: false)
            preconditionFailure("Prod must reject a Dev companion before pairing")
        } catch { precondition(client.current == accepted) }
        print("PASS: delayed health and pairing replies cannot overwrite a new selection; incompatible hosts cannot replace the accepted host")
        try await runningRefreshChecks()
        try await catalogRefreshChecks()
        for sharedHostIdentity in [false, true] {
            try! await catalogSwitchChecks(sharedHostIdentity: sharedHostIdentity)
        }
        try! await catalogSwitchChecks(sharedHostIdentity: false, mutateDuringLoad: true)
    }

    private static func checkWidgetProjects() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("slz-widget-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try LauncherWidgetCatalog.publish(hostID: "mac-a", repositories: ["owner/Repo", "owner/other"], to: file)
        try LauncherWidgetCatalog.publish(hostID: "mac-a", workspaceRepositories: ["owner/repo", "owner/workspace"], to: file)
        let catalog = LauncherWidgetCatalog.read(from: file)
        precondition(Set(catalog?.projects.map(\.repository) ?? []) == ["owner/Repo", "owner/other", "owner/workspace"])

        let project = LauncherWidgetProject(hostID: "mac-a", repository: "owner/Repo")!
        precondition(LauncherWidgetProject(url: project.url) == project)
        let escaped = LauncherWidgetProject(hostID: "mac+other&host", repository: "owner/repo+% #")!
        precondition(LauncherWidgetProject(url: escaped.url) == escaped)
        precondition(project.matches(hostID: "mac-a", repository: "Owner/repo"))
        precondition(!project.matches(hostID: "mac-b", repository: "owner/Repo"))
        precondition(!project.matches(hostID: "mac-a", repository: "owner/RepoFork"))
        precondition(LauncherWidgetProject(url: LauncherWidgetProject.launcherURL) == nil)
        precondition(LauncherWidgetProject(url: URL(string: "slopzooka://launcher/project?host=a&host=b&repo=owner/name")!) == nil)
        precondition(LauncherWidgetProject(url: URL(string: "slopzooka://launcher/open?host=a&repo=owner/name")!) == nil)

        try LauncherWidgetCatalog.publish(hostID: "mac-b", workspaceRepositories: ["owner/new"], to: file)
        let next = LauncherWidgetCatalog.read(from: file)
        precondition(next?.projects == [LauncherWidgetProject(hostID: "mac-b", repository: "owner/new")!])
        precondition(LauncherWidgetProject(url: project.url) == project, "Placed widgets retain their original project")
        print("PASS: widget project links round-trip, match the exact repository and Mac, and survive catalog replacement")
    }

    @MainActor
    static func runningRefreshChecks() async throws {
        let endpoint = URL(string: "http://running.invalid")!
        let health = fixtureHealth("running", endpoint: endpoint)
        var replies: [CheckedContinuation<Bool, Never>] = []
        let client = CompanionClient(defaults: CompanionTestPreferences.defaults, credentials: testCredentials()) { request in
            precondition(request.url?.path == "/api/sessions")
            let success = await withCheckedContinuation { replies.append($0) }
            guard success else { throw CompanionError(message: "Sessions unavailable") }
            return try json(["sessions": [], "codexWriters": []], for: request)
        }
        try client.accept(health, endpoint: endpoint, authenticated: true)
        func refresh() async -> Task<Void, Never> {
            let count = replies.count
            let task = Task { await client.refreshSessions(hostID: "running", force: true) }
            while replies.count == count { await Task.yield() }
            return task
        }
        let initial = await refresh()
        precondition(!client.hasSessionSnapshot(for: "running") && client.sessionLoadError(for: "running") == nil)
        replies[0].resume(returning: false)
        await initial.value
        precondition(!client.hasSessionSnapshot(for: "running") && client.sessionLoadError(for: "running") != nil,
            "Failed discovery must end the initial skeleton without claiming there are no sessions")
        let stale = await refresh()
        let recovery = await refresh()
        replies[2].resume(returning: true)
        await recovery.value
        replies[1].resume(returning: false)
        await stale.value
        precondition(client.hasSessionSnapshot(for: "running") && client.sessionLoadError(for: "running") == nil,
            "A late failure cannot displace a successful empty snapshot")
        let cancelled = await refresh()
        cancelled.cancel()
        replies[3].resume(returning: false)
        await cancelled.value
        precondition(client.sessionLoadError(for: "running") == nil, "Cancelling a view task is not a session failure")
        let interrupted = await refresh()
        replies[4].resume(returning: false)
        await interrupted.value
        precondition(client.hasSessionSnapshot(for: "running") && client.sessionLoadError(for: "running") != nil,
            "A refresh failure must preserve the last known sessions")
        try client.accept(health, endpoint: endpoint, authenticated: true)
        precondition(client.sessionLoadError(for: "running") == nil, "A new route must not inherit the old error")
        print("PASS: Running distinguishes failed discovery, empty results, cancellation, late failures and recovery")
    }

    @MainActor
    static func catalogRefreshChecks() async throws {
        let endpoint = URL(string: "http://refresh.invalid")!
        let health = fixtureHealth("refresh", endpoint: endpoint)
        var replies: [CheckedContinuation<Bool, Never>] = []
        let client = CompanionClient(defaults: CompanionTestPreferences.defaults, credentials: testCredentials()) { request in
            guard request.url?.path == "/api/threads" else { throw CompanionError(message: "unused") }
            let index = replies.count
            let success = await withCheckedContinuation { replies.append($0) }
            guard success else { throw CompanionError(message: "Refresh failed") }
            let thread: [String: Any] = ["id": "thread-\(index)", "title": "Thread", "cwd": "/project",
                "updatedAt": 2000, "provider": "codex", "canResumeTerminal": true]
            return try json(["threads": [thread], "warnings": [:], "workspaces": [], "canStartCodex": true], for: request)
        }
        let state = LauncherState(client: client)
        try client.accept(health, endpoint: endpoint, authenticated: true)
        func beginRefresh() async -> Task<Void, Never> {
            let count = replies.count
            let task = Task { await state.loadThreads(hostID: "refresh") }
            while replies.count == count { await Task.yield() }
            precondition(state.threadState.requestID != nil)
            return task
        }
        let initial = await beginRefresh()
        precondition(state.threadState.value == nil)
        replies[0].resume(returning: true)
        await initial.value

        try client.accept(health, endpoint: endpoint, authenticated: true)
        precondition(state.threadState.value?.threads.first?.id == "thread-0", "A reconnect keeps the same Mac's threads")
        let cancelled = await beginRefresh()
        precondition(state.threadState.value?.threads.first?.id == "thread-0", "Refreshing must keep visible rows")
        cancelled.cancel()
        replies[1].resume(returning: true)
        await cancelled.value
        precondition(state.threadState.requestID == nil && state.threadState.value?.threads.first?.id == "thread-0",
            "Cancelling must stop the spinner without applying a late reply")

        let failed = await beginRefresh()
        replies[2].resume(returning: false)
        await failed.value
        precondition(state.threadState.error == "Refresh failed" && state.threadState.value?.threads.first?.id == "thread-0")
        let stale = await beginRefresh()
        let newest = await beginRefresh()
        let newestID = state.threadState.requestID
        replies[3].resume(returning: true)
        await stale.value
        precondition(state.threadState.requestID == newestID && state.threadState.value?.threads.first?.id == "thread-0")
        replies[4].resume(returning: true)
        await newest.value
        precondition(state.threadState.error == nil && state.threadState.value?.threads.first?.id == "thread-4")
        try client.accept(health, endpoint: endpoint, authenticated: false)
        precondition(state.threadState.value == nil, "Pairing must not reveal previously loaded rows")
        print("PASS: refresh keeps rows through reconnect, cancellation, failure, and superseded replies until fresh data arrives")
    }

    @MainActor
    static func catalogSwitchChecks(sharedHostIdentity: Bool, mutateDuringLoad: Bool = false) async throws {
        let first = URL(string: "http://first.invalid")!, second = URL(string: "http://second.invalid")!
        let secondID = sharedHostIdentity ? "first" : "second"
        let credentials = testCredentials()
        try credentials.pair(first, hostID: "first", token: "secret")
        try credentials.pair(second, hostID: secondID, token: "secret")
        var releaseSessions: CheckedContinuation<Void, Never>?
        var releaseWorkspaces: CheckedContinuation<Void, Never>?
        var releaseThreads: CheckedContinuation<Void, Never>?
        var pruned = false
        var finishedOldLoad = false
        var finishedOldThreadLoad = false
        let client = CompanionClient(defaults: CompanionTestPreferences.defaults, credentials: credentials) { request in
            let id = request.url!.host! == "first.invalid" ? "first" : "second"
            let path = request.url!.path
            let repo: [String: Any] = ["name": id, "nameWithOwner": "test/\(id)", "url": "", "sshUrl": "",
                "pushedAt": "2026-01-01T00:00:00Z", "isPrivate": true, "owner": ["login": "test", "avatarUrl": ""]]
            switch path {
            case "/health":
                var health = healthJSON(id == "second" ? secondID : id, endpoint: origin(request.url!))
                health["bonjourServiceName"] = "SlopZooka-\(id)-7777"
                if id == "first" { health["computerName"] = "Sam’s MacBook Pro" }
                return try json(health, for: request)
            case "/api/sessions":
                if id == "second" { await withCheckedContinuation { releaseSessions = $0 } }
                return try json(["sessions": []], for: request)
            case "/api/frontends": return try json(["frontends": []], for: request)
            case "/api/threads":
                if id == "second" {
                    await withCheckedContinuation { releaseThreads = $0 }
                    finishedOldThreadLoad = true
                }
                let threads = (0..<30).map { index in
                    var thread: [String: Any] = ["id": "\(id)-\(index)", "title": "\(id) thread \(index)", "cwd": "/\(id)/project", "updatedAt": 2000 - index, "provider": "codex", "canResumeTerminal": true]
                    if index == 0 { thread["repository"] = "other/actual-repo" }
                    return thread
                }
                return try json(["threads": threads, "warnings": [:], "workspaces": [], "canStartCodex": true], for: request)
            case "/api/workspaces":
                let workspaces: [[String: Any]] = pruned ? [] : [["workspaceId": id, "repo": repo, "localCheckoutPath": "/clone/\(id)",
                    "worktreePath": "/\(id)", "branchName": "main", "baseRef": "main", "createdAt": "2026-01-01T00:00:00Z",
                    "updatedAt": "2026-01-01T00:00:00Z", "existsOnDisk": true]]
                if id == "second", releaseWorkspaces == nil {
                    await withCheckedContinuation { releaseWorkspaces = $0 }
                    finishedOldLoad = true
                }
                return try json(["workspaces": workspaces], for: request)
            case "/api/workspaces/prune-missing":
                pruned = true
                return try json(["archivedCount": 1], for: request)
            case "/api/repos/recent": return try json(["viewerLogin": "test", "repos": [repo]], for: request)
            case "/api/owners": return try json(["viewerLogin": "test", "owners": [["login": id, "avatarUrl": "", "kind": "user"]]], for: request)
            default: preconditionFailure("Unexpected request")
            }
        }
        let state = LauncherState(client: client)
        await client.select(first.absoluteString)
        precondition(client.launcherConnectionLabel == "Sam’s MacBook Pro")
        while state.availableOwners.isEmpty || state.recentWorkspaces.isEmpty || state.recentRepos.isEmpty { await Task.yield() }
        precondition(state.recentRepos.first?.id == "test/first" && state.recentWorkspaces.first?.id == "first")
        precondition(state.availableOwners.first?.login == "first")
        state.searchText = "  MAIN /first   slopzooka "
        precondition(state.filteredWorkspaces.map(\.id) == ["first"], "Worktree search combines branch, path and origin")
        state.searchText = "first other"
        precondition(state.filteredWorkspaces.isEmpty, "All words must match the same checkout")
        state.searchText = ""
        precondition(state.filteredWorkspaces.count == state.recentWorkspaces.count)
        await state.loadThreads(hostID: "first")
        precondition(state.threadState.value?.threads.first?.id == "first-0")
        let threads = state.threadState.value!.threads
        let updated = Date(timeIntervalSince1970: threads[0].updatedAt / 1000)
        precondition(threads[0].age(at: updated.addingTimeInterval(415)) ==
            Duration.seconds(360).formatted(.units(allowed: [.minutes], width: .abbreviated)))
        precondition(state.threadRepository(threads[0]) == "other/actual-repo")
        precondition(state.threadRepository(threads[1]) == "test/first", "Older thread replies can match a known worktree")
        let switching = Task { await client.select(second.absoluteString) }
        while releaseSessions == nil { await Task.yield() }
        precondition(client.current?.id == secondID && client.isReady)
        precondition(client.launcherConnectionLabel == "SlopZooka-second-7777", "Older companions retain their advertised name")
        precondition(state.recentRepos.allSatisfy { $0.id == "test/second" }
            && state.recentWorkspaces.allSatisfy { $0.id == "second" }
            && state.threadState.value == nil
            && state.availableOwners.allSatisfy { $0.login == "second" },
            "Accepting another Mac must immediately clear the previous Mac's launch choices, even while refresh is stalled")
        releaseSessions!.resume()
        let staleThreads = Task { await state.loadThreads(hostID: secondID) }
        while releaseWorkspaces == nil || releaseThreads == nil || state.availableOwners.isEmpty || state.recentRepos.isEmpty { await Task.yield() }
        precondition(state.recentWorkspaces.isEmpty && state.availableOwners.first?.login == "second" && state.recentRepos.first?.id == "test/second",
            "A stalled workspace request must not block repositories or repository owners")
        if mutateDuringLoad {
            await state.pruneMissingWorkspaces()
            precondition(state.recentWorkspaces.isEmpty)
            releaseWorkspaces!.resume()
            releaseThreads!.resume()
            await staleThreads.value
            while !finishedOldLoad { await Task.yield() }
            precondition(state.recentWorkspaces.isEmpty,
                "An old initial catalog cannot resurrect workspaces hidden by a later mutation")
            guard case .loaded(let catalog) = state.workspaceState, catalog.workspaces.isEmpty else { preconditionFailure("The newer catalog must retain its loaded state") }
            print("PASS: a mutation's catalog refresh supersedes an older in-flight initial load")
            return
        }
        await client.select(first.absoluteString)
        await state.loadThreads(hostID: "first")
        while state.availableOwners.isEmpty || state.recentWorkspaces.isEmpty || state.recentRepos.isEmpty { await Task.yield() }
        releaseWorkspaces!.resume()
        releaseThreads!.resume()
        await switching.value
        await staleThreads.value
        while !finishedOldThreadLoad { await Task.yield() }
        precondition(state.recentWorkspaces.first?.id == "first" && state.availableOwners.first?.login == "first")
        precondition(state.threadState.value?.threads.first?.id == "first-0", "A late Codex catalog cannot replace the selected Mac's threads")
        guard case .loaded = state.workspaceState else { preconditionFailure("A superseded route cannot replace the loaded workspace state with an error") }
        print("PASS: connection changes clear launch choices, catalogs load independently, and superseded results cannot replace the new state")
    }
    static func health(base: URL, version: Int = 1) -> CompanionHealthResponse {
        fixtureHealth("host-\(base.port!)", endpoint: base, paired: false, version: version)
    }

}
