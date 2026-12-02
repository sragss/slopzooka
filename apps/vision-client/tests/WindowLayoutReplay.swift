import Foundation

private struct LayoutTrace: Decodable {
    struct Step: Decodable {
        let step: Int
        let event: String
        let window: String
        let revision: Int
        let windows: [String]
        let pending: [String]
        let effective: [String]
        let phase: String
        let requestRevision: Int
        let requestWindows: [String]
        let status: Int
    }
    let name: String
    let steps: [Step]
}

@MainActor
private final class ReplayTransport {
    typealias Response = (Data, URLResponse)
    let events = AsyncStream<String>.makeStream()
    let endpoint: URL
    let clientID = UUID().uuidString
    var sent: WindowLayout?
    var status = 0
    var releaseRequest: CheckedContinuation<Void, Never>?
    var releaseReply: CheckedContinuation<Bool, Never>?

    init(endpoint: URL) {
        self.endpoint = endpoint.appendingPathComponent("api/window-layout")
    }

    func exchange(_ input: URLRequest) async throws -> Response {
        var request = input
        // Isolate each trace's real store partition from every other trace.
        request.setValue(clientID, forHTTPHeaderField: "X-SlopZooka-Client-ID")
        guard request.httpMethod == "PUT" else { return try await URLSession.shared.data(for: request) }
        sent = try JSONDecoder().decode(WindowLayout.self, from: request.httpBody!)
        await withCheckedContinuation {
            releaseRequest = $0
            events.continuation.yield("request")
        }
        let response = try await URLSession.shared.data(for: request)
        status = (response.1 as? HTTPURLResponse)?.statusCode ?? 0
        let deliver = await withCheckedContinuation {
            releaseReply = $0
            events.continuation.yield("reply")
        }
        if !deliver { throw URLError(.networkConnectionLost) }
        return response
    }

    func macLayout(replacing layout: WindowLayout? = nil) async throws -> WindowLayout {
        var request = URLRequest(url: endpoint)
        request.setValue(clientID, forHTTPHeaderField: "X-SlopZooka-Client-ID")
        if let layout {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(layout)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CompanionError(message: "Unexpected response from the replay layout store")
        }
        return try JSONDecoder().decode(WindowLayout.self, from: data)
    }
}

@MainActor
enum WindowLayoutReplay {
    private static let host = "layout-replay-host"

    static func run(trace: String, origin: String) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: trace))
        let plans = try JSONDecoder().decode([LayoutTrace].self, from: data)
        guard let endpoint = URL(string: origin), !plans.isEmpty else {
            throw CompanionError(message: "Missing window layout traces or loopback endpoint")
        }
        for plan in plans { try await run(plan, endpoint: endpoint) }
    }

    private static func run(_ plan: LayoutTrace, endpoint: URL) async throws {
        let suite = "WindowLayoutReplay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = ReplayTransport(endpoint: endpoint)
        var events = transport.events.stream.makeAsyncIterator()
        let client = CompanionClient(defaults: defaults, credentials: testCredentials(), exchange: transport.exchange)
        try client.accept(fixtureHealth(host, endpoint: endpoint), endpoint: endpoint, authenticated: true)
        let records = [
            "a": WindowRecord(id: "a", kind: .terminal, targetID: "terminal"),
            "b": WindowRecord(id: "b", kind: .preview, targetID: "preview")
        ]
        var persistence = WindowPersistence(defaults: defaults)
        var upload: Task<Void, Error>?
        var phase = "idle"

        for step in plan.steps {
            let label = "\(plan.name) step \(step.step) (\(step.event))"
            switch step.event {
            case "init": break
            case "open", "close":
                guard let window = records[step.window] else { throw mismatch(label, "unknown window") }
                let reference = WindowReference(hostID: host, window: window)
                try persistence.set(reference, isOpen: step.event == "open")
            case "begin":
                let store = persistence
                upload = Task { try await store.synchronize(hostID: host, client: client) }
                phase = await events.next() ?? "ended"
            case "commit":
                guard let release = transport.releaseRequest else { throw mismatch(label, "missing request") }
                transport.releaseRequest = nil
                release.resume()
                phase = await events.next() ?? "ended"
            case "deliver", "lose":
                guard let release = transport.releaseReply, let upload else { throw mismatch(label, "missing reply") }
                transport.releaseReply = nil
                release.resume(returning: step.event == "deliver")
                try verifyOutcome(await upload.result, delivered: step.event == "deliver", status: transport.status, label: label)
                phase = "idle"
            case "restart":
                persistence = WindowPersistence(defaults: defaults)
            case "remoteOpen":
                var remote = try await transport.macLayout()
                guard let window = records[step.window] else { throw mismatch(label, "unknown window") }
                remote.windows.append(window)
                _ = try await transport.macLayout(replacing: remote)
            default: throw mismatch(label, "unknown event")
            }

            let mac = try await transport.macLayout()
            try equal(mac.revision, step.revision, label, "Mac revision")
            try equal(mac.windows.map(\.id).sorted(), step.windows, label, "Mac windows")
            try equal(persistence.windows(hostID: host).map(\.id), step.effective, label, "effective headset windows")
            try equal(try pendingIntent(defaults), step.pending, label, "persisted headset intent")
            try equal(phase, step.phase, label, "save phase")
            if phase != "idle" {
                try equal(transport.sent?.revision, step.requestRevision, label, "request revision")
                try equal(transport.sent?.windows.map(\.id), step.requestWindows, label, "requested windows")
            }
            if phase == "reply" { try equal(transport.status, step.status, label, "Mac response status") }
        }
        print("PASS: \(plan.name) matched TLC across \(plan.steps.count) states")
    }

    private static func verifyOutcome(_ result: Result<Void, Error>, delivered: Bool, status: Int, label: String) throws {
        switch result {
        case .success where delivered && status == 200: return
        case .failure(let error as CompanionError) where delivered && status == 409 && error.statusCode == 409: return
        case .failure(let error as URLError) where !delivered && error.code == .networkConnectionLost: return
        default: throw mismatch(label, "unexpected completion \(result)")
        }
    }

    private static func pendingIntent(_ defaults: UserDefaults) throws -> [String] {
        struct Change: Decodable { let isOpen: Bool }
        let changes = try defaults.data(forKey: "windowIntentOutbox.v1").map {
            try JSONDecoder().decode([String: [String: Change]].self, from: $0)[host]
        } ?? nil
        return ["a", "b"].map { id in
            guard let change = changes?[id] else { return "none" }
            return change.isOpen ? "open" : "close"
        }
    }

    private static func equal<T: Equatable>(_ actual: T, _ expected: T, _ label: String, _ field: String) throws {
        guard actual == expected else { throw mismatch(label, "\(field) expected \(expected), got \(actual)") }
    }

    private static func mismatch(_ label: String, _ message: String) -> CompanionError {
        CompanionError(message: "\(label): \(message)")
    }
}
