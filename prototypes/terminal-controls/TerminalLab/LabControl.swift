import CoreGraphics
import Foundation

extension LabRequest {
    @MainActor
    func apply(to lab: LabModel) throws -> VoiceScenario {
        guard repos == nil, width == nil else {
            throw FixtureError(message: "Launcher inputs cannot configure a terminal capture.")
        }
        if let action {
            guard action == "cancel", scenario == nil, size == nil, probe == nil, text == nil, progress == nil,
                  lab.probeID == nil else {
                throw FixtureError(message: "Invalid lab action.")
            }
            guard lab.voice.targetID == LabModel.terminalID, lab.voice.mode == .terminal, !lab.voice.isSubmitting else {
                throw FixtureError(message: "No cancellable terminal draft.")
            }
            lab.cancelRequest = id
            return .idle
        }

        let preset: VoiceScenario
        guard LabModel.codexWindow == (scenario == "codex.voice-submit") else {
            throw FixtureError(message: "Incorrect window style for this capture.")
        }
        var checkpoint: VoiceCheckpoint?
        var session: SessionState = .connected
        switch scenario {
        case "terminal.connecting":
            session = .connecting
            preset = .idle
        case "terminal.disconnected":
            session = .disconnected
            preset = .idle
        case "terminal.recovery":
            session = .recovery
            preset = .idle
        case "terminal.pairing":
            session = .pairing
            preset = .idle
        case "terminal.voice-countdown":
            checkpoint = VoiceCheckpoint(effect: .countdown, progress: progress ?? 0.965)
            preset = .countdown
        case "terminal.voice-submit", "codex.voice-submit":
            checkpoint = VoiceCheckpoint(effect: .submit, progress: progress ?? 1)
            preset = .countdown
        case "terminal.voice-medium": preset = .medium
        case "terminal.voice-idle": preset = .idle
        case "terminal.voice-preparing": preset = .preparing
        case "terminal.voice-listening": preset = .listening
        case "terminal.voice-partial": preset = .partial
        case "terminal.voice-long": preset = .long
        case "terminal.voice-denied": preset = .denied
        default: throw FixtureError(message: "Unknown lab scenario.")
        }
        if let progress, checkpoint == nil || !(0...1).contains(progress) {
            throw FixtureError(message: "Choose progress between 0 and 1 for countdown or submit.")
        }
        if let text {
            guard preset.sampleText != nil, text.utf8.count <= 4096,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FixtureError(message: "Use nonblank sample text up to 4096 UTF-8 bytes for a transcript fixture.")
            }
        }
        let window: WindowSize
        switch size {
        case "compact": window = .compact
        case "production": window = .standard
        case "expanded": window = .expanded
        default: throw FixtureError(message: "Unknown lab size.")
        }

        if let probe, probe != "actions" && (probe != "cancel" || preset == .idle) {
            throw FixtureError(message: "Unavailable terminal tap target.")
        }
        lab.reset()
        if probe != nil { lab.probeID = id }
        lab.arrangement = .split
        lab.dictation = .hold
        lab.size = window
        if session != .connected { lab.selectSession(session) }
        lab.stageVoice(preset, checkpoint: checkpoint, text: text)
        return preset
    }
}

struct LabObservation: Encodable, Equatable {
    let session: String
    let voiceActive, hasText, canCancel: Bool
    let capture: String
    let deliveryAttempts: Int
    let activatedCancel: String?
    let probeID: String?
    let aim: LabTap?
    let tap: LabTap?
    let menuVisible: Bool
    let frames: [String: LabFrame]

    @MainActor
    init(lab: LabModel, frames: [String: LabFrame]) {
        let voice = lab.voice
        session = lab.session.rawValue
        deliveryAttempts = lab.deliveryAttempts
        self.frames = frames
        activatedCancel = lab.activatedCancel
        probeID = lab.probeID
        aim = lab.aim
        tap = lab.tap
        menuVisible = lab.menuVisible
        voiceActive = voice.targetID == LabModel.terminalID && voice.mode == (LabModel.codexWindow ? .thread : .terminal)
        hasText = voice.hasText
        canCancel = frames["cancel"] != nil
        capture = switch voice.captureState {
        case .idle: "idle"
        case .preparing: "preparing"
        case .listening: "listening"
        case .finishing: "finishing"
        case .unavailable: "unavailable"
        case .failed: "failed"
        }
    }

    @MainActor
    func isCurrent(in lab: LabModel) -> Bool {
        let recovery = lab.session.showsRecovery
        let notice = lab.session == .connecting || lab.session == .disconnected
        let controls = LabModel.codexWindow ? ["mic"] : ["mic", "actions", "interrupt", "end"]
        guard let window = frames["window"], window.width == lab.size.width, window.height == lab.size.height,
              controls.allSatisfy({ (frames[$0] == nil) == recovery }),
              (frames["recovery"] != nil) == recovery,
              (frames["connectionNotice"] != nil) == notice,
              (frames["transcriptViewport"] != nil) == voiceActive,
              frames.values.allSatisfy({ $0.width > 0 && $0.height > 0 }) else { return false }
        return self == LabObservation(lab: lab, frames: frames)
    }

    @MainActor
    func matches(_ preset: VoiceScenario, in lab: LabModel) -> Bool {
        let submitted = preset == .countdown && lab.checkpoint?.effect == .submit
        let expected = lab.capture.textOverride ?? preset.sampleText
        let active = preset != .idle && !submitted
        guard isCurrent(in: lab), !menuVisible, tap == nil, voiceActive == active,
              canCancel == active, (frames["transcript"] != nil) == active else { return false }
        switch preset {
        case .idle: return capture == "idle" && !hasText && lab.voice.targetID == nil
        case .preparing: return capture == "preparing" && !hasText
        case .listening, .partial, .medium, .long:
            return capture == "listening" && lab.voice.transcript == expected
        case .denied: return capture == "unavailable" && !hasText
        case .countdown:
            if submitted {
                return deliveryAttempts == 1 && lab.voice.targetID == nil && lab.voice.lastSubmission?.targetID == LabModel.terminalID
                    && frames["submitPulse"] != nil && frames["countdown"] == nil
            }
            return deliveryAttempts == 0 && lab.voice.sendDeadline != nil && lab.voice.transcript == expected
                && frames["countdown"] != nil && frames["submitPulse"] == nil
        case .retry: return false
        }
    }
}

typealias LabControl = LabChannel<LabObservation>

extension LabChannel where State == LabObservation {
    func serve(nonce: String, directory: URL, lab: LabModel, windowReady: @escaping @MainActor (CGSize) -> Bool) async {
        await serve(nonce: nonce, directory: directory) { request, firstServe in
            await perform(request, in: lab, firstServe: firstServe, windowReady: windowReady)
        }
    }

    func perform(_ request: LabRequest, in lab: LabModel, firstServe: ContinuousClock.Instant? = nil,
                 timeout: Duration = .seconds(5),
                 windowReady: @escaping @MainActor (CGSize) -> Bool = { _ in true }) async -> LabReply<LabObservation> {
        defer { lab.cancelRequest = nil }
        return await measure(request, initialized: lab.initializedAt, firstServe: firstServe, timeout: timeout,
                      missing: LabObservation(lab: lab, frames: [:])) {
            if request.action == "observe-tap" {
                guard let seed = lab.probeID, request.scenario == nil, request.size == nil, request.probe == nil,
                      request.text == nil, request.progress == nil, request.repos == nil, request.width == nil else {
                    throw FixtureError(message: "Expected a seeded terminal tap probe.")
                }
                // Wait for stable observations even on misses. Only the Mac knows
                // where it aimed and which outcome it expected at that point.
                let size = CGSize(width: lab.size.width, height: lab.size.height)
                return { sample in
                    windowReady(size) && sample.probeID == seed && sample.isCurrent(in: lab)
                }
            }
            let preset = try request.apply(to: lab)
            let size = CGSize(width: lab.size.width, height: lab.size.height)
            return { sample in
                windowReady(size) && sample.matches(preset, in: lab)
                    && (request.action == nil || sample.activatedCancel == request.id)
            }
        }
    }
}
