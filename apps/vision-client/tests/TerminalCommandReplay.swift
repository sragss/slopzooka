import Foundation

@MainActor
private final class ReplaySpeech: SpeechCapturing {
    var state: SpeechCaptureState = .idle { didSet { onUpdate?() } }
    var transcript = "" { didSet { onUpdate?() } }
    var audioLevels: [Double] = []
    var onUpdate: (() -> Void)?
    var onAudioLevels: (() -> Void)?
    var onFinished: (() -> Void)?
    func startListening(finishOnPause: Bool) async { state = .listening }
    func finishListening() { state = .finishing }
    func stopListening() { state = .idle }
    func clearTranscript() { transcript = "" }
    func finish(_ text: String) {
        transcript = text
        state = .idle
        onFinished?()
    }
}

@MainActor
enum TerminalCommandReplay {
    private struct Step: Decodable {
        let step: Int
        let event: String
        let phase: String
        let attempts: Int
        let writes: Int
    }

    static func run(trace: String, origin: String) async throws {
        let steps = try JSONDecoder().decode([Step].self, from: Data(contentsOf: URL(fileURLWithPath: trace)))
        let suite = "TerminalCommandReplay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let endpoint = URL(string: origin)!
        let host = "command-replay-host"
        let session = "replay-terminal"
        let text = "printf x >> replay-writes"
        var attempts: [TerminalVoiceCommand] = []
        var send: CheckedContinuation<Void, Never>?
        var reply: CheckedContinuation<Bool, Never>?
        let client = CompanionClient(defaults: defaults, credentials: testCredentials()) { request in
            await withCheckedContinuation { send = $0 }
            let response = try await URLSession.shared.data(for: request)
            let deliver = await withCheckedContinuation { reply = $0 }
            if !deliver { throw URLError(.networkConnectionLost) }
            return response
        }
        try client.accept(fixtureHealth(host, endpoint: endpoint), endpoint: endpoint, authenticated: true)

        let capture = ReplaySpeech()
        let voice = TerminalVoiceController(capture: capture, waitBeforeSend: {}, isAvailable: { _, _ in true },
            rename: { _, _, _ in }, deliver: { command in
                attempts.append(command)
                try await client.submitInput(hostID: host, sessionID: command.targetID,
                    commandID: command.commandID, text: command.text)
            })
        struct Receipt: Decodable { let writes: Int }
        for step in steps {
            let label = "terminal step \(step.step) (\(step.event))"
            switch step.event {
            case "init": break
            case "send":
                if attempts.isEmpty {
                    voice.beginTerminalHold(session)
                    await WindowGatewayChecks.until { capture.state == .listening }
                    voice.endTerminalHold(session)
                    capture.finish(text)
                } else {
                    voice.send()
                }
                await WindowGatewayChecks.until { send != nil }
            case "apply":
                guard let pending = send else { throw CompanionError(message: "\(label): no pending request") }
                send = nil
                pending.resume()
                await WindowGatewayChecks.until { reply != nil }
            case "lose", "acknowledge":
                guard let held = reply else { throw CompanionError(message: "\(label): no pending response") }
                reply = nil
                held.resume(returning: step.event == "acknowledge")
                await WindowGatewayChecks.until { !voice.isSubmitting }
            default: throw CompanionError(message: "\(label): unknown event")
            }
            let phase = send != nil ? "sending" : reply != nil ? "reply" :
                voice.needsRetry ? "retry" : voice.lastSubmission != nil ? "done" : "idle"
            guard phase == step.phase, attempts.count == step.attempts else {
                throw CompanionError(message: "\(label): expected \(step.phase) at attempt \(step.attempts), got \(phase) at attempt \(attempts.count)")
            }
            guard attempts.allSatisfy({ $0.targetID == session && $0.destination == .terminal && $0.text == text && $0.commandID == attempts.first?.commandID }) else {
                throw CompanionError(message: "\(label): retry changed command identity, contents, or destination")
            }
            let (data, response) = try await URLSession.shared.data(from: endpoint.appendingPathComponent("replay/writes"))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw CompanionError(message: "\(label): could not observe PTY writes")
            }
            let writes = try JSONDecoder().decode(Receipt.self, from: data).writes
            guard writes == step.writes else {
                throw CompanionError(message: "\(label): expected \(step.writes) PTY writes, got \(writes)")
            }
        }
        print("PASS: terminal retry matched TLC across \(steps.count) states")
    }
}
