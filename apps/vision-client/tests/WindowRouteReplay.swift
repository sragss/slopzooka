import Foundation

@MainActor
enum WindowRouteReplay {
    private struct Step: Decodable {
        let step: Int
        let event: String
        let route: Int
        let document: Int
        let result: String
    }

    static func run(trace: String) async throws {
        let steps = try JSONDecoder().decode([Step].self, from: Data(contentsOf: URL(fileURLWithPath: trace)))
        let suite = "WindowRouteReplay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = "route-replay"
        let endpoints = ["a.invalid", "b.invalid", "a.invalid"].map { URL(string: "http://\($0):7777")! }
        let generations = endpoints.map { _ in UUID() }
        let client = CompanionClient(defaults: defaults, credentials: testCredentials(), exchange: Fixture.exchange)
        let persistence = WindowPersistence(defaults: defaults)
        let gateway = WindowGateway(persistence: persistence, client: client)
        let terminal = WindowRecord(id: "route-terminal", kind: .terminal, targetID: "route-terminal")
        var commands: [WindowCommand] = []
        gateway.attachPresenter(UUID()) { commands.append($0) }
        var route = 0
        var release: CheckedContinuation<Void, Never>?
        var inFlight: Task<Void, Error>?
        var result = "none"

        func selectNext() async throws {
            let endpoint = endpoints[route]
            try client.accept(fixtureHealth(host, endpoint: endpoint), endpoint: endpoint,
                authenticated: true, revision: generations[route])
            route += 1
            let session = HostSession(id: terminal.id, workspaceId: "workspace",
                title: "Terminal", cwd: "/fixture", name: "Generation \(route)")
            Fixture.sessions[endpoint.host!] = [session]
            Fixture.layouts[endpoint.host!] = WindowLayout(windows: [terminal])
            await client.onSessionSnapshot?(HostSessionsResponse(sessions: [session], companionInstanceId: "same-service"),
                client.current!)
        }

        for step in steps {
            let label = "route step \(step.step) (\(step.event))"
            switch step.event {
            case "init":
                try await selectNext()
                gateway.observe(id: terminal.id, isPresented: true, isFocused: false)
            case "replace":
                try await selectNext()
            case "begin":
                Fixture.beforeRenameReply = { await withCheckedContinuation { release = $0 } }
                inFlight = Task { try await gateway.rename(id: terminal.id, name: "Edited on generation \(route)") }
                await WindowGatewayChecks.until { release != nil }
                result = "none"
            case "reload":
                let revision = gateway.reloadToken(for: terminal.id)
                gateway.reload(id: terminal.id)
                guard gateway.reloadToken(for: terminal.id) > revision else {
                    throw CompanionError(message: "\(label): terminal reload did not advance")
                }
            case "reply":
                guard let inFlight, let waiting = release else { throw CompanionError(message: "\(label): missing pending reply") }
                release = nil
                let before = gateway.terminalPayload(for: terminal.id)
                waiting.resume()
                switch await inFlight.result {
                case .success: result = "accepted"
                case .failure(let error as URLError) where error.code == .cancelled: result = "cancelled"
                case .failure(let error): throw error
                }
                if result == "cancelled", gateway.terminalPayload(for: terminal.id) != before {
                    throw CompanionError(message: "\(label): retired reply changed the active document")
                }
            default: throw CompanionError(message: "\(label): unknown replay event")
            }
            guard client.current?.revision == generations[step.route - 1] else {
                throw CompanionError(message: "\(label): wrong active route generation")
            }
            guard gateway.terminalPayload(for: terminal.id)?.url?.host == endpoints[step.document - 1].host,
                  gateway.reference(for: terminal.id)?.hostID == host else {
                throw CompanionError(message: "\(label): wrong document or host")
            }
            guard commands == [.open(terminal)] else {
                throw CompanionError(message: "\(label): expected one scene open, got \(commands)")
            }
            guard result == step.result else {
                throw CompanionError(message: "\(label): reply expected \(step.result), got \(result)")
            }
        }
        print("PASS: window route matched TLC across \(steps.count) states")
    }
}
