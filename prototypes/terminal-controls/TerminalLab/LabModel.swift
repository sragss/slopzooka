import Foundation
import Observation
import simd

enum Arrangement: String, CaseIterable, Identifiable {
    case split = "Menu left, controls right"
    case current = "Original toolbar"
    case grouped = "Grouped input"
    case overflow = "Quiet toolbar"
    case bottom = "Bottom input dock"
    var id: Self { self }

    var summary: String {
        switch self {
        case .split: "Previews and keyboard are in the left menu. Interrupt and Stop are full-size circles on the right."
        case .current: "Session actions, keyboard, Interrupt, and End across the top."
        case .grouped: "Keyboard and Interrupt share a capsule. End moves into Session actions."
        case .overflow: "Labeled Interrupt stays visible. Keyboard and End move into Session actions."
        case .bottom: "Keyboard and Interrupt move to a bottom ornament. Session actions stay above."
        }
    }
}

enum DictationTreatment: String, CaseIterable, Identifiable {
    case hold = "Hold and release"
    case magic = "Voice magic"
    case review = "Tap to review"
    var id: Self { self }
}

enum SessionState: String, CaseIterable, Identifiable {
    case connected = "Connected"
    case readOnly = "Read only"
    case connecting = "Connecting"
    case disconnected = "Disconnected"
    case failed = "Load failed"
    case ended = "Session ended"
    case recovery = "Reconnect window"
    case pairing = "Pairing required"
    case invalid = "Invalid terminal URL"
    var id: Self { self }

    var showsRecovery: Bool { self == .recovery || self == .pairing }

    // The WebView is still loaded while another client owns keyboard input.
    var acceptsControls: Bool { self == .connected || self == .readOnly }
}

enum FrontendFixture: String, CaseIterable, Identifiable {
    case available = "Two available"
    case empty = "Empty"
    case starting = "Starting and stopped"
    case restricted = "Direct restriction"
    case warning = "Discovery warning"
    var id: Self { self }
}

enum WindowSize: String, CaseIterable, Identifiable {
    case compact = "Compact"
    case standard = "Production"
    case expanded = "Expanded"
    var id: Self { self }

    var width: CGFloat {
        switch self {
        case .compact: 680
        case .standard: 1280
        case .expanded: 1480
        }
    }
    var height: CGFloat {
        switch self {
        case .compact: 510
        case .standard: 832
        case .expanded: 920
        }
    }
}

enum VoiceScenario: String, CaseIterable, Identifiable {
    case idle = "Idle"
    case preparing = "Preparing microphone"
    case listening = "Listening, empty"
    case partial = "Partial transcript"
    case medium = "Seven lines"
    case long = "Long transcript"
    case countdown = "Release countdown"
    case denied = "Microphone denied"
    case retry = "Delivery error and Retry"
    var id: Self { self }

    @MainActor var sampleText: String? {
        switch self {
        case .listening: ""
        case .partial: FixtureSpeechCapture.partial
        case .medium: FixtureSpeechCapture.medium
        case .long: FixtureSpeechCapture.long
        case .countdown, .retry: FixtureSpeechCapture.full
        default: nil
        }
    }
}

// Only scripted captures hold an effect. Manual release keeps the real timing.
struct VoiceCheckpoint: Equatable {
    enum Effect { case countdown, submit }
    let effect: Effect
    let progress: Double
}

struct FixtureError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct LabTap: Equatable, Encodable {
    let x, y: CGFloat
}

@MainActor @Observable
final class LabModel {
    // Constructed at the start of TerminalLabApp.init, before scene creation.
    let initializedAt = ContinuousClock.now
    static let codexWindow = ProcessInfo.processInfo.arguments.contains("--codex-window")
    private(set) var checkpoint: VoiceCheckpoint?
    var controlNonce: String?
    var cancelRequest: String?
    private(set) var activatedCancel: String?
    var probeID: String?
    var aim: LabTap?
    var tap: LabTap?
    var menuVisible = false
    nonisolated static let terminalID = "terminal-fixture"
    nonisolated static let reviewID = "review-fixture"
    var arrangement: Arrangement = .split
    var dictation: DictationTreatment = .hold
    var practice = false
    var session: SessionState = .connected
    var frontends: FrontendFixture = .available
    var previewTitle = ""
    var size: WindowSize = .standard
    var unread = false
    var zoom = TerminalZoom.initialDefaultSteps
    private var terminalTitle = "Codex"
    private var workspaceName = "terminal-controls"

    var payload: TerminalWindowPayload {
        TerminalWindowPayload(id: Self.terminalID, workspaceId: "fixture", title: terminalTitle,
                              urlString: session == .invalid ? "https://[" : "https://terminal.example.invalid/fixture",
                              projectName: "slopzooka", workspaceName: workspaceName)
    }
    var showDetails = false
    var detailsExpanded = false
    var focusedKeyboard = false
    var terminalVisible = true
    var isShell = false
    var output: [String] = []
    private(set) var deliveryAttempts = 0
    var lastAction = "Ready"
    private(set) var reviewReady = false
    private(set) var reviewDeliveryFailed = false
    private var rejectNextDelivery = false
    private var reloadTask: Task<Void, Never>?
    let capture = FixtureSpeechCapture()

    @ObservationIgnored lazy var voice = TerminalVoiceController(
        capture: capture,
        waitBeforeSend: { [weak self] in
            // Park the real countdown until reset or Cancel. Skip the wait for
            // the pulse, which still requires a successful fixture delivery.
            if await self?.checkpoint?.effect == .submit { return }
            repeat {
                try await Task.sleep(for: .seconds(TerminalVoiceController.sendDelay))
            } while await self?.checkpoint?.effect == .countdown
        },
        isAvailable: { [weak self] _, mode in
            guard let self else { return false }
            return self.terminalVisible && (mode == .rename ? self.canRename : self.session.acceptsControls)
        },
        rename: { [weak self] _, name, target in self?.rename(name, target: target) },
        deliver: { [weak self] command in
            try await Task.sleep(for: .milliseconds(180))
            try self?.deliver(command.text, destination: command.destination)
        }
    )

    var canRename: Bool { !session.showsRecovery && session != .invalid }

    func rename(_ name: String, target: TerminalVoiceController.NameTarget) {
        switch target {
        case .workspace: workspaceName = name
        case .window: terminalTitle = name
        }
        lastAction = "Saved \(target.rawValue) name"
    }

    // A request is consumed only by the mounted button, at most once. The
    // driver also verifies that the action actually discarded the draft.
    func activateCancel(_ id: String, trigger: () -> Void) {
        guard cancelRequest == id else { return }
        cancelRequest = nil
        trigger()
        activatedCancel = id
    }

    func selectSession(_ state: SessionState) {
        reloadTask?.cancel()
        updateSession(state)
    }

    private func updateSession(_ state: SessionState) {
        session = state
        if state.acceptsControls { voice.connectionChanged(Self.terminalID, available: true) }
        if !state.acceptsControls {
            focusedKeyboard = false
            if voice.targetID == Self.reviewID {
                reviewReady = true
                voice.targetUnavailable(Self.reviewID)
            }
            if voice.mode != .rename || !canRename {
                voice.connectionChanged(Self.terminalID, available: false)
            }
        }
    }

    func reload() {
        reloadTask?.cancel()
        lastAction = "Reload Content"
        updateSession(.connecting)
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.updateSession(.connected)
        }
    }

    func openShell() {
        guard session.acceptsControls else {
            selectSession(.failed)
            lastAction = "New Shell failed"
            return
        }
        isShell = true
        terminalTitle = "Shell"
        output.removeAll()
        lastAction = "Opened a fixture shell"
    }

    func submitKeyboard(_ text: String) {
        guard session == .connected, !text.isEmpty else { return }
        append("> " + text)
        lastAction = "Sent keyboard input"
    }

    func interrupt() {
        guard session.acceptsControls else { return }
        lastAction = session == .readOnly ? "Escape ignored while read only" : "Sent Escape"
        if session == .connected { append("⎋ Interrupted") }
    }

    func end() {
        selectSession(.ended)
        append("[process exited]")
        lastAction = "Ended fixture session"
    }

    func stopVoice() {
        checkpoint = nil
        voice.stop()
        clearVoiceFixture()
    }

    // A delivery clears its draft before the window pulse finishes. Keep the
    // capture checkpoint until the next explicit stop or scenario reset.
    func clearVoiceFixture() {
        capture.onFixtureReady = nil
        capture.fixture = .idle
        capture.textOverride = nil
        rejectNextDelivery = false
        reviewReady = false
        reviewDeliveryFailed = false
    }

    func selectDictation(_ treatment: DictationTreatment) {
        stopVoice()
        dictation = treatment
        capture.animatesMeter = treatment == .magic
    }

    func startReview() {
        guard session.acceptsControls else { return }
        reviewReady = false
        reviewDeliveryFailed = false
        voice.activateDraft(Self.reviewID) { _ in }
    }

    func sendReview() {
        guard session.acceptsControls, reviewReady, voice.targetID == Self.reviewID, voice.canSend else { return }
        do {
            try deliver(voice.transcript)
            stopVoice()
        } catch {
            reviewDeliveryFailed = true
        }
    }

    func pauseForReview() {
        guard voice.targetID == Self.reviewID else { return }
        voice.pause()
        reviewReady = true
    }

    func resumeReview() {
        guard voice.targetID == Self.reviewID, session.acceptsControls else { return }
        reviewReady = false
        voice.resume()
    }

    func stageVoice(_ scenario: VoiceScenario, checkpoint: VoiceCheckpoint? = nil, text: String? = nil) {
        stopVoice()
        self.checkpoint = checkpoint
        guard scenario != .idle else { return }
        if !session.acceptsControls { selectSession(.connected) }
        capture.fixture = scenario
        capture.textOverride = text
        rejectNextDelivery = scenario == .retry
        if scenario == .countdown || scenario == .retry {
            capture.onFixtureReady = { [weak self] in
                guard let self else { return }
                if self.dictation == .review {
                    self.pauseForReview()
                    if scenario == .retry { self.sendReview() }
                } else {
                    self.voice.endTerminalHold(Self.terminalID)
                }
            }
        }
        if dictation == .review { startReview() }
        else { voice.beginHold(Self.terminalID, mode: Self.codexWindow ? .thread : .terminal) }
    }

    func closeTerminal() {
        stopVoice()
        focusedKeyboard = false
        terminalVisible = false
        lastAction = "Closed window"
    }

    func reset() {
        cancelRequest = nil
        activatedCancel = nil
        probeID = nil
        aim = nil
        tap = nil
        stopVoice()
        selectSession(.connected)
        frontends = .available
        unread = false
        zoom = TerminalZoom.initialDefaultSteps
        terminalTitle = "Codex"
        workspaceName = "terminal-controls"
        showDetails = false
        detailsExpanded = false
        focusedKeyboard = false
        isShell = false
        output.removeAll()
        deliveryAttempts = 0
        lastAction = "Ready"
    }

    private func deliver(_ text: String, destination: TerminalVoiceCommand.Destination = .terminal) throws {
        deliveryAttempts += 1
        guard session.acceptsControls else { throw FixtureError(message: "Terminal is not connected.") }
        if rejectNextDelivery {
            rejectNextDelivery = false
            throw FixtureError(message: "The Mac didn’t acknowledge delivery.")
        }
        switch destination {
        case .terminal: append("> " + text)
        case .thread: append("You: " + text)
        case .coordinator: append("Ask SlopZooka: " + text)
        }
        lastAction = destination == .coordinator ? "Sent coordinator request" : "Delivered dictation"
    }

    private func append(_ text: String) {
        output.append(text)
        if output.count > 40 { output.removeFirst() }
    }
}

/// Plays scripted recognition through the same callbacks used by the real voice controller.
@MainActor
final class FixtureSpeechCapture: SpeechCapturing {
    static let partial = "Run the terminal keyboard checks"
    static let full = "Run the terminal keyboard checks and tell me which cases still need a headset."
    static let medium = "Check the launcher.\nOpen the actions menu.\nVerify the first row.\nResize the window.\nTry dictation.\nCheck the first line.\nCancel the draft."
    static let long = [
        full,
        "Open the actions popover and check the zoom reset, the spacing around each target, and whether the whole row highlights when I look at it.",
        "Then shrink the window, start dictating again, and check that I can scroll back through the earlier lines before sending the request.",
    ].joined(separator: "\n\n")

    private(set) var state: SpeechCaptureState = .idle
    private(set) var transcript = ""
    private static let initialLevels = [0.30, 0.64, 0.91, 0.48, 0.24]
    private(set) var audioLevels = FixtureSpeechCapture.initialLevels
    var onUpdate: (() -> Void)?
    var onAudioLevels: (() -> Void)?
    var onFinished: (() -> Void)?
    var fixture: VoiceScenario = .idle
    var textOverride: String?
    private var playTask: Task<Void, Never>?
    var animatesMeter = false
    private var meterTask: Task<Void, Never>?
    var onFixtureReady: (() -> Void)?

    func startListening(finishOnPause: Bool) async {
        let scenario = fixture
        fixture = .idle
        // setText reverses the waveform. Seed each recording independently.
        audioLevels = Self.initialLevels
        setState(.preparing)
        if scenario == .preparing { return }
        if scenario == .denied {
            setState(.unavailable("Microphone permission was denied."))
            return
        }

        if scenario == .idle {
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        setState(.listening)
        onAudioLevels?()
        if animatesMeter { startMeter(scenario) }
        if scenario == .idle {
            playTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled else { return }
                self.setText(finishOnPause ? "review" : Self.partial)
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled else { return }
                self.setText(finishOnPause ? "review notes" : Self.full)
                if finishOnPause { self.finishListening() }
            }
        } else if let text = textOverride ?? scenario.sampleText, !text.isEmpty {
            setText(text)
        }
        let ready = onFixtureReady
        onFixtureReady = nil
        if animatesMeter && scenario == .countdown {
            // Give the immersive scene time to appear and show the simulated
            // pinch before the staged release. Manual holds never auto-release.
            playTask = Task {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                ready?()
            }
        } else {
            ready?()
        }
    }

    func finishListening() {
        playTask?.cancel()
        setState(.finishing)
        playTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            if self.textOverride == nil && self.transcript == Self.partial { self.setText(Self.full) }
            self.setState(.idle)
            self.onFinished?()
        }
    }

    func stopListening() {
        playTask?.cancel()
        playTask = nil
        setState(.idle)
    }

    func clearTranscript() { transcript = "" }

    private func startMeter(_ scenario: VoiceScenario) {
        // Script syllables and short pauses without requesting microphone access.
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            let samples = [0.1, 0.4, 0.85, 0.52, 0.68, 0.2, 0.12, 0.75, 0.96, 0.5, 0.28, 0.1, 0.08]
            var index = 0
            while !Task.isCancelled, self?.state == .listening {
                self?.audioLevels.removeFirst()
                self?.audioLevels.append(scenario == .listening ? 0 : samples[index])
                self?.onAudioLevels?()
                index = (index + 1) % samples.count
                do { try await Task.sleep(for: .milliseconds(115)) } catch { return }
            }
        }
    }

    private func setState(_ next: SpeechCaptureState) {
        if next != .listening { meterTask?.cancel() }
        state = next
        onUpdate?()
    }

    private func setText(_ next: String) {
        transcript = next
        audioLevels.reverse()
        onAudioLevels?()
        onUpdate?()
    }
}

/// Only the offline lab can synthesize a pinch. Coordinates are meters from
/// the moving terminal marker, so the same loop works at different placements.
enum MagicRehearsal {
    static let order: [VoiceEffect] = [.comet, .fireflies, .harp, .orb]

    enum Script: Equatable {
        case currents, solarOrbit, eclipseOrbit, solarRelease, solarTrails, solarInertia
        case solarPinch(immediate: Bool)
    }

    static let releasePoints: [SIMD3<Float>] = [[-0.13, 0.195, 0.22], [0.135, 0.20, 0.20]]
    static let releaseHold: TimeInterval = 3
    static let reformHold: TimeInterval = 3.25
    private static let pinchIntro: TimeInterval = 2
    static let pinchHold = pinchIntro + releaseHold

    // Both openings end on a breath. Rejoin the same speech and flight
    // sequence so only the timing of the first words changes between holds.
    static func pinchLevel(at seconds: TimeInterval, immediate: Bool) -> Float {
        if seconds < pinchIntro {
            let onset = immediate ? 0.15 : 1.30
            return solarLevel(at: seconds - onset + Double(solarBeats[0].start))
        }
        return releaseLevel(at: seconds - pinchIntro)
    }

    // Start partway through the solar phrases so both releases land on
    // sustained vowels (6.85 and 11.25). The clock continues across recall.
    static func releaseLevel(at seconds: TimeInterval) -> Float {
        solarLevel(at: seconds + 4.14)
    }

    static let flickHold: TimeInterval = 2.35
    static let flickOffsets: [SIMD3<Float>] = [
        .zero, [0.112, 0.042, 0], [-0.105, -0.032, -0.050]
    ]

    // Pass the same release point at rest or at the peak of each stroke.
    // Leave room on both sides for the star to carry on after the hand opens.
    static func flickPoint(at seconds: TimeInterval, pass: Int) -> SIMD3<Float> {
        let center: SIMD3<Float> = [0, 0.226, 0.22]
        let t = simd_smoothstep(-0.21, 0.21, Float(seconds - flickHold))
        return center + flickOffsets[pass] * (2 * t - 1)
    }

    static let inertiaHold: TimeInterval = 6.70

    // Speak at ignition and release. Keep both catches clear of flares.
    static func inertiaLevel(at seconds: TimeInterval) -> Float {
        if seconds < 1 { return pinchLevel(at: seconds, immediate: true) }
        return seconds < 6 ? 0 : pinchLevel(at: seconds - 6, immediate: true)
    }

    static func inertiaPoint(at seconds: TimeInterval) -> SIMD3<Float> {
        // A late speed peak and a short brake. Mirror the brake at the
        // turn so the hand reverses quickly without jumping in position.
        func stroke(_ start: TimeInterval, _ end: TimeInterval) -> Float {
            let t = max(0, min(1, Float((seconds - start) / (end - start))))
            return simd_smoothstep(0, 1, t * t)
        }
        let right: SIMD3<Float> = [0.12, 0.224, 0.22]
        let turn: SIMD3<Float> = [-0.13, 0.281, 0.286]
        let low: SIMD3<Float> = [0.12, 0.180, 0.210]
        if seconds < 3.75 {
            return [right.x * (2 * stroke(1.70, 2.20) - 1), right.y, right.z]
        }
        if seconds < 4.30 { return right + (turn - right) * stroke(3.75, 4.30) }
        if seconds < 6.50 { return low + (turn - low) * stroke(4.85, 4.30) }
        // Let go at peak speed, halfway through the final sweep.
        let t = simd_smoothstep(0, 1, Float((seconds - 6.50) / 0.40))
        return low + SIMD3<Float>(-0.25, 0.08, 0.056) * t
    }

    static let trailHold: TimeInterval = 10

    // Keep the flick silent to see the trail return without a flare.
    static func trailLevel(at seconds: TimeInterval) -> Float {
        for start: TimeInterval in [0, 3.75, 9.56] where seconds >= start && seconds < start + pinchIntro {
            return pinchLevel(at: seconds - start, immediate: true)
        }
        return 0
    }

    /// Leave the hand still for over a second after each stroke. The last
    /// gesture continues past release so a live trail enters the send.
    static func trailPoint(at seconds: TimeInterval) -> SIMD3<Float> {
        func ease(_ start: TimeInterval, _ end: TimeInterval) -> Float {
            simd_smoothstep(0, 1, Float((seconds - start) / (end - start)))
        }
        let right: SIMD3<Float> = [0.12, 0.224, 0.22]
        let left: SIMD3<Float> = [-0.13, 0.255, 0.255]
        if seconds < 3.90 {
            // Bias the sweep toward the stop to leave a long wake.
            let t = max(0, min(1, Float((seconds - 2) / 0.65)))
            return [right.x * (2 * simd_smoothstep(0, 1, t * t) - 1), right.y, right.z]
        }
        if seconds < 6.10 {
            // Tilt the loop in depth. The lower arc passes closer to the viewer.
            let angle = 2 * Float.pi * ease(3.90, 6.10)
            let x = cos(angle), y = sin(angle)
            return [right.x * x, right.y + 0.066 * y, right.z + 0.028 * (1 - x) - 0.034 * y]
        }
        if seconds < 9.50 {
            let t = ease(7.35, 7.82)
            let arc: SIMD3<Float> = [0, 0.022, 0.016]
            return right + (left - right) * t + arc * (4 * t * (1 - t))
        }
        return left + SIMD3<Float>(0.26, -0.09, -0.06) * ease(9.50, 10.30)
    }

    static let solarDuration: TimeInterval = 14
    // Four phrases. The longest syllables land near the start, far side
    // and end of the orbit. Leave the last two seconds for the flares to fade.
    private static let solarBeats: [(start: Float, duration: Float, strength: Float)] = [
        (2.02, 0.65, 1), (2.94, 0.27, 0.78), (3.48, 0.33, 0.83),
        (4.76, 0.28, 0.24), (5.21, 0.38, 0.68),
        (6.85, 0.63, 1), (7.77, 0.32, 0.80), (8.36, 0.48, 0.86),
        (9.54, 0.31, 0.27), (10.02, 0.33, 0.64), (10.67, 0.24, 0.29), (11.25, 0.64, 1)
    ]

    static func solarLevel(at seconds: TimeInterval) -> Float {
        for beat in solarBeats {
            let t = Float(seconds) - beat.start
            guard t >= 0 && t < beat.duration else { continue }
            let envelope = min(1, t / 0.07, (beat.duration - t) / 0.16)
            return beat.strength * envelope * (0.93 + 0.07 * cos(17 * t))
        }
        return 0
    }

    /// Orbit the observer from 2–12 seconds while the star keeps turning
    /// on its own tilted axis. Apply the inverse view to the star so the
    /// headset and terminal stay put and both eyes retain their parallax.
    static func solarRotation(at seconds: TimeInterval) -> simd_float3x3 {
        let u = min(1, max(0, Float(seconds - 2) / 10))
        let angle = 2 * Float.pi * u * u * (3 - 2 * u)
        let yaw = simd_quatf(angle: angle, axis: [0, 1, 0])
        let pitch = simd_quatf(angle: 0.28 * sin(angle), axis: [1, 0, 0])
        let spin = simd_quatf(angle: 0.07 * Float(seconds), axis: simd_normalize([0.21, 1, 0.14]))
        return simd_float3x3((yaw * pitch).inverse * spin)
    }

    static let eclipseHold: TimeInterval = 10

    // The first syllable lights the gathering wisps. Release on the last long vowel.
    static func eclipseLevel(at seconds: TimeInterval) -> Float {
        solarLevel(at: seconds + 1.86)
    }

    /// Pause at either end of a tilted ellipse. The upper arc comes toward
    /// the viewer and the lower arc passes closer to the terminal glass.
    static func eclipsePoint(at seconds: TimeInterval) -> SIMD3<Float> {
        let t = Float(seconds)
        let outward = simd_smoothstep(1.05, 4.40, t)
        let returning = simd_smoothstep(5.10, 8.95, t)
        let angle = Float.pi * (outward + returning)
        let c = cos(angle), s = sin(angle)
        let point: SIMD3<Float> = [-0.230 * c, 0.188 - 0.047 * c + 0.048 * s, 0.233 + 0.065 * s]
        // Cross the release time at peak speed. The live flight model takes
        // over from that tangent, including the speech recognition delay.
        let stroke = simd_smoothstep(-0.245, 0.245, Float(seconds - eclipseHold))
        // Throw across the normal to the glass so the real and mirrored
        // streams stay separated until the last knot reaches the target.
        return point + SIMD3<Float>(-0.065, 0.185, 0.018) * stroke
    }

    /// A full camera revolution independent of both the gesture and the spin.
    /// Return to the front before the flick without moving the headset view.
    static func eclipseCamera(at seconds: TimeInterval) -> simd_float3x3 {
        let angle = 2 * Float.pi * simd_smoothstep(0.85, 9.35, Float(seconds))
        let yaw = simd_quatf(angle: angle, axis: [0, 1, 0])
        let pitch = simd_quatf(angle: 0.32 * sin(angle), axis: [1, 0, 0])
        return simd_float3x3(yaw * pitch)
    }

    static func eclipseSpin(at seconds: TimeInterval) -> simd_float3x3 {
        VoiceEffectFrame.eclipseSpin(Float(seconds))
    }

    /// Identical phrase for the three volumes. Leave both ends quiet so
    /// continuous motion is easy to distinguish from voice response.
    static func volumeLevel(at seconds: TimeInterval) -> Float {
        var level: Float = 0.08
        for beat: Float in [1.2, 1.64, 2.24, 3.75, 4.19, 5.3] {
            let t = Float(seconds) - beat
            guard t >= 0 && t < 0.56 else { continue }
            level += min(1, 20 * t) * exp(-6 * t) * (0.98 + 0.24 * sin(beat * 5))
        }
        return min(level, 1)
    }

    /// Start still, trace a loop and settle before release. All
    /// renderers get the same timing, color palette and microphone fixture.
    static func comparisonPoint(at seconds: TimeInterval) -> SIMD3<Float> {
        let t = min(1, max(0, (seconds - 0.7) / 2.45))
        return point(at: 3.4 * (t * t * (3 - 2 * t)))
    }

    static func point(at seconds: TimeInterval, style: VoiceEffect = .comet) -> SIMD3<Float> {
        let phase = Float(seconds) * 2 * .pi / 3.4
        switch style {
        case .comet:
            return [0.155 * cos(phase), 0.242 + 0.083 * sin(2 * phase), 0.24 + 0.05 * sin(phase)]
        case .fireflies:
            let sweep = min(.pi, phase * 0.72)
            return [-0.16 * cos(sweep), 0.222 + 0.052 * sin(2 * sweep), 0.24]
        case .harp:
            let pull = min(.pi, phase * 0.56)
            return [-0.18 * cos(pull), 0.245 + 0.052 * sin(phase), 0.24 + 0.04 * sin(pull)]
        case .orb:
            return [0.055 * sin(phase), 0.235 + 0.025 * cos(phase), 0.24]
        }
    }
}

/// Pause the simulation while turning the same object in place. This also
/// exercises views that a stationary simulator camera can't reach on its own.
extension VoiceEffectFrame {
    mutating func inspectPlasma(elapsed: TimeInterval) {
        let t = min(1, max(0, Float(elapsed - 4) / 9))
        let angle = 2 * Float.pi * (t - 0.08 * sin(2 * .pi * t))
        let turn = simd_quatf(angle: angle, axis: [0, 1, 0])
        let tilt = simd_quatf(angle: 0.38 * sin(angle * 2), axis: [1, 0, 0])
        plasmaRotation = simd_float3x3(turn * tilt)
        plasmaInspection = elapsed < 13 ? min(4, Float(elapsed)) : nil
        // Approach while the surface is alive. Keep magnification locked
        // through the full turn so a change of scale can't hide a depth jump.
        let zoom = max(0, min(1, Float(min(elapsed, 16.4 - elapsed) / 1.55)))
        let ease = zoom * zoom * (3 - 2 * zoom)
        plasmaScale = 1 + (0.8 + 1.55 * ease) * (1 - progress)
    }
}
