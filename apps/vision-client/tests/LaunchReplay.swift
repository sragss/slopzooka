import Foundation

@MainActor
enum LaunchReplay {
    private struct Step: Decodable {
        let repo, outcome: String
        let requests, worktrees, sessions, opened: Int
    }
    private struct Traces: Decodable {
        let schedules: [[Step]]
        let live: [Step]
    }
    private struct Effects: Decodable {
        let worktrees: Int
        let sessions: [String]
    }

    static func run(trace: String, origin: String) async throws {
        let traces = try JSONDecoder().decode(Traces.self, from: Data(contentsOf: URL(fileURLWithPath: trace)))
        for schedule in traces.schedules { try await check(schedule, mac: nil) }
        print("PASS: Swift launch retries matched all \(traces.schedules.count) TLC schedules with simulated replies")
        try await check(traces.live, mac: URL(string: origin)!)
        print("PASS: interleaved retries matched TLC with real worktrees and terminals")
    }

    private static func check(_ steps: [Step], mac: URL?) async throws {
        let suite = "LaunchReplay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let endpoint = mac ?? URL(string: "http://launch.invalid")!
        var drop = "", active = ""
        var requests: [String: Int] = [:]
        var keys: [String: Set<String>] = [:]
        var worktrees: [String: Set<String>] = [:]
        var sessions: [String: Set<String>] = [:]
        var opened: [String] = []

        let client = CompanionClient(defaults: defaults, credentials: testCredentials()) { request in
            let path = request.url!.path
            let prepare = path == "/api/workspaces/launch"
            guard request.httpMethod == "POST", prepare || path.hasSuffix("/sessions") else {
                throw URLError(.unsupportedURL)
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            guard let id = body[prepare ? "requestId" : "sessionId"] as? String, !id.isEmpty else {
                throw CompanionError(message: "Missing launch identity")
            }
            keys[active, default: []].insert(id)
            if prepare { requests[active, default: 0] += 1 }
            let reply: (Data, URLResponse)
            if mac != nil {
                reply = try await URLSession.shared.data(for: request)
            } else if prepare {
                let repo = body["nameWithOwner"] as! String
                guard repo == "~local/\(active)" else { throw URLError(.badURL) }
                let workspace = "worktree-" + id
                worktrees[active, default: []].insert(workspace)
                reply = try json(["workspaceId": workspace, "branchName": "test",
                    "repo": ["nameWithOwner": repo, "isPrivate": true, "owner": ["avatarUrl": ""]]],
                    for: request, status: 201)
            } else {
                let workspace = "worktree-" + id
                guard path == "/api/workspaces/\(workspace)/sessions", worktrees[active]?.contains(workspace) == true else {
                    throw URLError(.badURL)
                }
                sessions[active, default: []].insert(id)
                let session = HostSession(id: id, workspaceId: workspace, title: "Shell", cwd: "/fixture")
                reply = try json(["session": sessionJSON(session)], for: request, status: 201)
            }
            // Deliver the request before simulating a lost acknowledgement.
            if (reply.1 as? HTTPURLResponse)?.statusCode == 201, drop == (prepare ? "loseWorkspace" : "loseSession") {
                drop = ""
                throw URLError(.networkConnectionLost)
            }
            return reply
        }
        try client.accept(fixtureHealth("fixture", endpoint: endpoint), endpoint: endpoint, authenticated: true)
        let gateway = WindowGateway(persistence: WindowPersistence(defaults: defaults), client: client)
        gateway.attachPresenter(UUID()) { if case .open(let window) = $0 { opened.append(window.id) } }
        gateway.launcher.selectedTool = .terminal
        for (index, step) in steps.enumerated() {
            active = step.repo
            drop = step.outcome == "ok" ? "" : step.outcome
            await gateway.launcher.launch(RecentRepoSummary(nameWithOwner: "~local/\(active)", isPrivate: true,
                defaultBranch: "main", owner: .init(avatarUrl: "")))
            let effects: Effects
            if let mac {
                let (data, _) = try await URLSession.shared.data(from: mac.appendingPathComponent("effects/\(active)"))
                effects = try JSONDecoder().decode(Effects.self, from: data)
            } else {
                effects = Effects(worktrees: worktrees[active, default: []].count, sessions: Array(sessions[active, default: []]))
            }
            let actual = [requests[active, default: 0], effects.worktrees, effects.sessions.count,
                          opened.filter(effects.sessions.contains).count]
            let expected = [step.requests, step.worktrees, step.sessions, step.opened]
            guard drop.isEmpty, keys[active]?.count == 1, actual == expected else {
                let path = steps.prefix(index + 1).map { "\($0.repo) \($0.outcome)" }.joined(separator: " → ")
                throw CompanionError(message: "\(path) [requests, worktrees, sessions, opens] \(actual) expected \(expected)")
            }
        }
        guard Set(keys.values.flatMap { $0 }) == Set(opened), Set(opened).count == keys.count, opened.count == keys.count else {
            throw CompanionError(message: "Each launch must open exactly one distinct terminal")
        }
    }
}
