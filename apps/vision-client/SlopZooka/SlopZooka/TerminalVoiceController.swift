import Combine
import Foundation

enum SpeechCaptureState: Equatable {
    case idle, preparing, listening, finishing
    case unavailable(String), failed(String)
}

/// One microphone owner, independent of window rendering and the recognition backend.
@MainActor
protocol SpeechCapturing: AnyObject {
    var state: SpeechCaptureState { get }
    var transcript: String { get }
    var audioLevels: [Double] { get }
    var onUpdate: (() -> Void)? { get set }
    var onAudioLevels: (() -> Void)? { get set }
    var onFinished: (() -> Void)? { get set }
    func setVocabulary(_ terms: [String])
    func startListening(finishOnPause: Bool) async
    func finishListening()
    func stopListening()
    func clearTranscript()
}

extension SpeechCapturing {
    func setVocabulary(_ terms: [String]) {}
}

struct TerminalVoiceCommand: Equatable {
    enum Destination { case terminal, thread, coordinator }
    let targetID: String
    let commandID: String
    let text: String
    let destination: Destination

    init(targetID: String, commandID: String, text: String, destination: Destination = .terminal) {
        self.targetID = targetID
        self.commandID = commandID
        self.text = text
        self.destination = destination
    }
}

struct TerminalVoiceSubmission: Equatable {
    let targetID: String
    let commandID: String
}

/// Only the listening orb observes microphone energy, not every terminal scene.
@MainActor
final class VoiceAudioMeter: ObservableObject {
    @Published private(set) var levels = Array(repeating: 0.0, count: 5)
    private var previousLevels = Array(repeating: 0.0, count: 5)
    private var updatedAt: TimeInterval = 0
    private let now: () -> TimeInterval

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    func update(_ levels: [Double]) {
        guard self.levels != levels else { return }
        let time = now()
        previousLevels = displayLevels(at: time)
        updatedAt = time
        self.levels = levels
    }

    /// Interpolate at display cadence, independent of audio buffer arrival.
    /// Retarget from the current presentation so new samples never jump; a fast
    /// attack and softer release remain bounded by real microphone measurements.
    func displayLevels(at time: TimeInterval) -> [Double] {
        let elapsed = max(0, time - updatedAt)
        return zip(previousLevels, levels).map { previous, target in
            let response = target > previous ? 0.012 : 0.04
            return target + (previous - target) * exp(-elapsed / response)
        }
    }
}

enum WindowName {
    // Match JavaScript String.trim(), which validates saved preview records.
    private static let layoutWhitespace = CharacterSet(charactersIn:
        "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D}\u{0020}\u{00A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}" +
        "\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")

    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    static func trimmedLabel(_ text: String) -> String {
        text.trimmingCharacters(in: layoutWhitespace)
    }

    static func isValid(_ text: String) -> Bool {
        !text.isEmpty && text.utf16.count <= 120 && !text.unicodeScalars.contains { $0.value < 32 }
    }
}

/// Owns dictation drafts. WindowGateway resolves IDs and delivers input.
/// Hold-to-talk, naming, and composition share capture, draft, and delivery.
@MainActor
final class TerminalVoiceController: ObservableObject {
    private let log = AppLog("voice")
    nonisolated enum Mode: String, Codable {
        case terminal, thread, coordinator, rename, draft
        var isHoldToTalk: Bool { self == .terminal || self == .thread || self == .coordinator }
        var usesWindowMicrophone: Bool { self == .terminal || self == .thread }

        var destination: TerminalVoiceCommand.Destination {
            switch self {
            case .thread: .thread
            case .coordinator: .coordinator
            default: .terminal
            }
        }
    }
    var usesHoldToTalk: Bool { mode?.isHoldToTalk == true }
    enum NameTarget: Hashable {
        case window, workspace, thread(String)

        var subject: String {
            switch self {
            case .window: "window"
            case .workspace: "worktree"
            case .thread: "Codex thread"
            }
        }

        var threadID: String? {
            if case .thread(let id) = self { return id }
            return nil
        }

        func prepare(_ text: String) -> String {
            threadID == nil ? WindowName.normalized(text) : WindowName.trimmedLabel(text)
        }
    }
    @Published private(set) var renameTarget: NameTarget = .window

    @Published private(set) var mode: Mode?
    @Published private(set) var targetID: String?
    @Published private(set) var transcript = ""
    let audioMeter = VoiceAudioMeter()
    var audioLevels: [Double] { audioMeter.levels }
    @Published private(set) var captureState: SpeechCaptureState = .idle
    @Published private(set) var isSubmitting = false
    @Published private(set) var error: String?

    static let sendDelay: TimeInterval = 2
    @Published private(set) var sendDeadline: Date?
    @Published private(set) var lastSubmission: TerminalVoiceSubmission?
    private let waitBeforeSend: () async throws -> Void
    private var countdownTask: Task<Void, Never>?
    private var countdownID: UUID?
    private(set) var heldTargetID: String?
    private let capture: any SpeechCapturing
    private let availability: (String, Mode) -> Bool
    private let retryAvailability: ((TerminalVoiceCommand) -> Bool)?
    private let deliver: (TerminalVoiceCommand) async throws -> Void
    private let rename: (String, String, NameTarget) async throws -> Void
    private let hostID: (String) -> String?
    // One recorder, but an interrupted, unsent draft belongs to its window.
    // A command with an uncertain receipt always stays with the active owner.
    nonisolated private struct DraftKey: Hashable, Codable {
        let hostID: String?
        let id: String
        let mode: Mode
    }
    private let archive: DraftArchive?
    private var activeDraft: DraftKey?
    @Published private var pausedDrafts: [DraftKey: String] = [:]
    private var committedText = ""
    private var pendingCommand: TerminalVoiceCommand?
    private var captureTask: Task<Void, Never>?
    private var generation = UUID()
    private var submitWhenFinished = false
    private var isSuspended = false
    private var finishDraft: ((String) -> Void)?

    init(capture: any SpeechCapturing, draftDirectory: URL? = nil,
        waitBeforeSend: @escaping () async throws -> Void = { try await Task.sleep(for: .seconds(sendDelay)) },
        isAvailable: @escaping (String, Mode) -> Bool,
        canRetry: ((TerminalVoiceCommand) -> Bool)? = nil,
        rename: @escaping (String, String, NameTarget) async throws -> Void,
        hostID: @escaping (String) -> String? = { _ in nil },
        deliver: @escaping (TerminalVoiceCommand) async throws -> Void) {
        self.capture = capture
        archive = draftDirectory.map { DraftArchive(directory: $0) }
        self.waitBeforeSend = waitBeforeSend
        self.availability = isAvailable
        self.retryAvailability = canRetry
        self.deliver = deliver
        self.rename = rename
        if let archive {
            do { pausedDrafts = try archive.load() }
            catch { log.warn("draft.restore.failed") }
        }
        self.hostID = hostID
        capture.onUpdate = { [weak self] in self?.captureUpdated() }
        capture.onAudioLevels = { [weak self] in
            guard let self else { return }
            self.audioMeter.update(self.capture.audioLevels)
        }
        capture.onFinished = { [weak self] in self?.captureFinished() }
    }

    private func isAvailable(_ id: String) -> Bool {
        guard let mode else { return false }
        return mode == .draft ? finishDraft != nil : availability(id, mode)
    }

    var hasText: Bool { !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canSend: Bool { hasText && sendDeadline == nil && !isSubmitting && captureState != .preparing && captureState != .finishing }
    var canResume: Bool { mode != nil && sendDeadline == nil && !isSubmitting && pendingCommand == nil && captureState != .listening
        && captureState != .preparing && captureState != .finishing }
    var needsRetry: Bool { pendingCommand != nil && !isSubmitting }

    func pendingDeliveryTarget(excluding id: String) -> String? {
        guard let target = pendingCommand?.targetID, target != id else { return nil }
        return target
    }

    var statusText: String {
        if isSubmitting { return mode == .rename ? "Saving name…" : "Sending…" }
        if sendDeadline != nil { return "Sending in 2 seconds" }
        if let error { return error }
        switch captureState {
        case .preparing: return "Preparing microphone…"
        case .finishing: return "Finishing transcription…"
        case .listening:
            if mode == .rename { return "Say a \(renameTarget.subject) name · Pause to save" }
            if mode == .draft { return "Listening · Tap Review when ready" }
            return "Listening"
        case let .failed(message), let .unavailable(message): return message
        case .idle:
            if !hasText { return "Microphone paused" }
            return mode == .rename ? "Name kept · Save or cancel" : "Draft kept"
        }
    }

    /// The press owns one terminal until release or cancellation. Repeated gesture
    /// updates cannot toggle capture or redirect an existing draft.
    func beginTerminalHold(_ id: String) { beginHold(id, mode: .terminal) }
    func endTerminalHold(_ id: String) { endHold(id) }
    func cancelTerminalHold(_ id: String) { cancelHold(id) }

    func pausedDraft(_ id: String, mode: Mode) -> String? {
        pausedDrafts[DraftKey(hostID: hostID(id), id: id, mode: mode)]
    }

    func cancelWindowDraft(_ id: String, mode: Mode) {
        if targetID == id, self.mode == mode, !isSubmitting { stop() }
        else {
            let key = DraftKey(hostID: hostID(id), id: id, mode: mode)
            guard pausedDrafts.removeValue(forKey: key) != nil else { return }
            _ = saveDrafts()
        }
    }

    func beginHold(_ id: String, mode requestedMode: Mode, hints: [String] = []) {
        guard requestedMode.isHoldToTalk, heldTargetID == nil, !isSubmitting,
            pendingCommand == nil, availability(id, requestedMode) else { return }
        if mode == requestedMode && targetID == id {
            // Release may still be collecting the final recognition result. Keep that
            // segment and let captureFinished continue listening under the new hold.
            if captureState == .finishing {
                heldTargetID = id
                submitWhenFinished = false
                // This explicit hold can follow an offline release whose final
                // result is still coming in. Resume only on the new gesture.
                isSuspended = false
                error = nil
                return
            }
            cancelCountdown()
            capture.setVocabulary(hints)
            heldTargetID = id
            resume()
        } else {
            guard captureState != .finishing, sendDeadline == nil else { return }
            activate(id, mode: requestedMode, hints: hints)
            if mode == requestedMode && targetID == id { heldTargetID = id }
        }
    }

    func endHold(_ id: String) {
        guard heldTargetID == id, targetID == id, usesHoldToTalk else { return }
        log.info("hold.released", ["sessionId": id])
        heldTargetID = nil
        // Release while offline keeps the final recognition result for review,
        // even if the route returns before recognition finishes.
        if mode?.usesWindowMicrophone == true && !isAvailable(id) {
            isSuspended = true
            error = "Draft paused. Reconnect and hold again to continue."
        }
        switch captureState {
        case .listening:
            // Finish even if no partial text has arrived yet; the final callback
            // may contain the first words or correct the last ones.
            submitWhenFinished = true
            capture.finishListening()
        case .finishing:
            // A recognition-task rotation may already be ending this segment.
            submitWhenFinished = true
        case .idle, .preparing:
            // A quick tap or late permission grant must not leave capture armed.
            if !hasText { stop() }
            else if isSuspended { stopCaptureKeepingDraft() }
            else { scheduleSend() }
        case .failed, .unavailable:
            pause()
        }
    }

    func interruptHold(_ id: String) {
        guard heldTargetID == id, targetID == id else { return }
        log.info("hold.interrupted", ["sessionId": id])
        pause()
    }

    func cancelHold(_ id: String) {
        guard heldTargetID == id, targetID == id, usesHoldToTalk else { return }
        stop()
    }

    func activateRename(_ id: String, target: NameTarget = .window, hints: [String] = []) {
        activate(id, mode: .rename, nameTarget: target, hints: hints)
    }

    /// Local composition uses the same microphone without a terminal destination.
    /// Opening another composer pauses existing input and preserves unsent text.
    @discardableResult
    func activateDraft(_ id: String, text: String = "", hints: [String] = [], onReview: @escaping (String) -> Void) -> Bool {
        guard !isSubmitting else { return false }
        pause()
        guard !hasText && pendingCommand == nil else { return false }
        stop()
        capture.setVocabulary(hints)
        mode = .draft
        targetID = id
        finishDraft = onReview
        committedText = text
        transcript = text
        startCapture()
        return true
    }

    func pause() {
        heldTargetID = nil
        cancelCountdown()
        isSuspended = true
        stopCaptureKeepingDraft()
    }

    private func activate(_ id: String, mode requestedMode: Mode, nameTarget: NameTarget = .window, hints: [String] = []) {
        log.info("capture.requested", ["sessionId": id, "hostId": hostID(id) ?? "", "mode": String(describing: requestedMode)])
        guard !isSubmitting, availability(id, requestedMode) else { return }
        if mode == requestedMode && targetID == id && renameTarget == nameTarget { stop(); return }
        if requestedMode.usesWindowMicrophone, isSuspended, hasText, pendingCommand == nil,
           let activeDraft {
            pausedDrafts[activeDraft] = transcript
            log.info("draft.paused", ["sessionId": activeDraft.id])
        } else if hasText || pendingCommand != nil {
            error = "Send, save, or cancel the current draft before switching voice input."
            return
        }
        stop()
        capture.setVocabulary(hints)
        mode = requestedMode
        renameTarget = nameTarget
        targetID = id
        if requestedMode.usesWindowMicrophone {
            let key = DraftKey(hostID: hostID(id), id: id, mode: requestedMode)
            activeDraft = key
            if let saved = pausedDrafts.removeValue(forKey: key) {
                committedText = saved
                transcript = saved
                log.info("draft.resumed", ["sessionId": id])
            }
        }
        startCapture()
    }

    func send() {
        log.info("send.requested", ["sessionId": targetID ?? "", "hostId": targetID.flatMap(hostID) ?? "", "characters": String(transcript.count)])
        guard canSend else { return }
        if captureState == .listening {
            submitWhenFinished = true
            capture.finishListening()
        } else {
            submit()
        }
    }

    func discard() {
        log.info("draft.discarded", ["sessionId": targetID ?? "", "hostId": targetID.flatMap(hostID) ?? ""])
        guard !isSubmitting else { return }
        if usesHoldToTalk { stop(); return }
        stopCaptureKeepingDraft()
        resetDraft()
        error = nil
        isSuspended = false
        if mode != nil { startCapture() }
    }

    func resume() {
        guard !usesHoldToTalk || heldTargetID == targetID else { return }
        guard canResume, let id = targetID, isAvailable(id) else { return }
        stopCaptureKeepingDraft()
        isSuspended = false
        error = nil
        startCapture()
    }

    /// Permission replies, recognition callbacks, and acknowledgements from an old
    /// interaction must never mutate a newer interaction or change its destination.
    func stop() {
        if activeDraft != nil {
            activeDraft = nil
            _ = saveDrafts()
        }
        heldTargetID = nil
        cancelCountdown()
        generation = UUID()
        captureTask?.cancel()
        captureTask = nil
        capture.stopListening()
        capture.setVocabulary([])
        mode = nil
        finishDraft = nil
        targetID = nil
        resetDraft()
        isSubmitting = false
        error = nil
        isSuspended = false
    }

    /// Closing a composer cancels unsubmitted speech. An uncertain delivery keeps
    /// its immutable command so reopening can safely confirm it with Retry.
    func closeInput(_ id: String) {
        guard targetID == id else { return }
        if pendingCommand != nil || isSubmitting { targetUnavailable(id) }
        else { stop() }
    }

    // A held mic records locally. Losing the route is different from losing
    // the gesture or the window, both of which must still stop recording.
    func connectionChanged(_ id: String, available: Bool) {
        guard targetID == id else { return }
        if heldTargetID == id, mode?.usesWindowMicrophone == true {
            error = available ? nil : "Still listening. Release offline to keep a draft."
        } else if !available {
            targetUnavailable(id)
        }
    }

    func targetUnavailable(_ id: String) {
        guard targetID == id, mode != nil else { return }
        heldTargetID = nil
        cancelCountdown()
        isSuspended = true
        stopCaptureKeepingDraft()
        error = "Voice input paused. Continue when the destination is available, or cancel."
        // An unacknowledged command stays immutable so Retry uses its original ID.
    }

    private func startCapture() {
        guard let id = targetID, let mode, !isSubmitting, !isSuspended,
              isAvailable(id) || (heldTargetID == id && mode.usesWindowMicrophone) else { return }
        captureTask?.cancel()
        let token = generation
        let finishOnPause = mode == .rename
        captureTask = Task { [weak self] in
            guard let self, self.generation == token, !Task.isCancelled else { return }
            await self.capture.startListening(finishOnPause: finishOnPause)
        }
    }

    private func captureUpdated() {
        guard mode != nil else { return }
        if captureState != capture.state {
            captureState = capture.state
            log.info("capture.changed", ["sessionId": targetID ?? "", "hostId": targetID.flatMap(hostID) ?? "", "state": String(describing: capture.state)])
            switch capture.state {
            case .failed, .unavailable:
                heldTargetID = nil
                submitWhenFinished = false
            default: break
            }
        }
        let text = [committedText, capture.transcript].filter { !$0.isEmpty }.joined(separator: " ")
        if transcript != text {
            transcript = text
            // An install can terminate the app without any scene callback. Save
            // recognition changes, never meter ticks or transient reset callbacks.
            if activeDraft != nil, captureState == .listening || captureState == .finishing {
                _ = saveDrafts(background: true)
            }
        }
    }

    private func captureFinished() {
        guard mode != nil else { return }
        committedText = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        capture.clearTranscript()
        if isSuspended {
            submitWhenFinished = false
            if !hasText && pendingCommand == nil && !isSubmitting { stop() }
            return
        }
        if submitWhenFinished || mode == .rename {
            submitWhenFinished = false
            if usesHoldToTalk {
                if hasText { scheduleSend() } else { stop() }
            } else if hasText { submit() }
        } else {
            // Recognition may finalize a segment itself. Preserve it and continue
            // recording; finalization is not permission to press Return.
            startCapture()
        }
    }

    private func scheduleSend() {
        stopCaptureKeepingDraft()
        guard hasText, let id = targetID, isAvailable(id), !isSuspended else { return }
        cancelCountdown()
        let countdown = UUID()
        countdownID = countdown
        sendDeadline = Date().addingTimeInterval(Self.sendDelay)
        let token = generation
        countdownTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.waitBeforeSend() } catch { return }
            guard !Task.isCancelled, self.generation == token, self.countdownID == countdown else { return }
            self.countdownTask = nil
            self.countdownID = nil
            self.sendDeadline = nil
            self.submit()
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownID = nil
        sendDeadline = nil
    }

    private func stopCaptureKeepingDraft() {
        captureTask?.cancel()
        captureTask = nil
        committedText = transcript
        capture.stopListening()
        capture.clearTranscript()
        submitWhenFinished = false
    }

    private func resetDraft() {
        committedText = ""
        pendingCommand = nil
        submitWhenFinished = false
        capture.clearTranscript()
        transcript = ""
    }

    private func submit() {
        guard let id = targetID, hasText, !isSubmitting else { return }
        let available = pendingCommand.flatMap { retryAvailability?($0) } ?? isAvailable(id)
        guard available else { targetUnavailable(id); return }
        if mode == .draft {
            let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            let completion = finishDraft
            stop()
            completion?(text)
            return
        }
        if mode == .rename {
            let name = renameTarget.prepare(transcript)
            stopCaptureKeepingDraft()
            error = nil
            isSubmitting = true
            let token = generation
            Task { [weak self] in
                guard let self, self.generation == token else { return }
                do {
                    try await self.rename(id, name, self.renameTarget)
                    guard self.generation == token else { return }
                    self.stop()
                } catch {
                    guard self.generation == token else { return }
                    self.isSubmitting = false
                    self.error = "\(error.localizedDescription) Tap Save Name to retry."
                }
            }
            return
        }
        let command = pendingCommand ?? TerminalVoiceCommand(targetID: id, commandID: UUID().uuidString,
            text: transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{2028}", with: "\n"),
            destination: mode?.destination ?? .terminal)
        // Once delivery starts, the text can no longer safely become a new
        // draft. Drain earlier writes and retire it before contacting the Mac.
        if let key = activeDraft {
            activeDraft = nil
            guard saveDrafts() else {
                activeDraft = key
                pause()
                error = "Couldn’t clear the saved draft. Hold again to retry or cancel."
                return
            }
        }
        pendingCommand = command
        stopCaptureKeepingDraft()
        error = nil
        isSubmitting = true
        let token = generation
        Task { [weak self] in
            guard let self, self.generation == token else { return }
            do {
                try await self.log.operation("delivery", ["sessionId": id, "commandId": command.commandID,
                    "hostId": self.hostID(id) ?? ""]) {
                    try await self.deliver(command)
                }
                guard self.generation == token else { return }
                self.isSubmitting = false
                self.lastSubmission = TerminalVoiceSubmission(targetID: id, commandID: command.commandID)
                if self.usesHoldToTalk { self.stop() }
                else {
                    self.resetDraft()
                    self.startCapture()
                }
            } catch {
                guard self.generation == token else { return }
                self.isSubmitting = false
                self.error = "\(error.localizedDescription) Retry sends the same message."
            }
        }
    }
}

extension TerminalVoiceController {
    private func saveDrafts(background: Bool = false) -> Bool {
        guard let archive else { return true }
        var snapshot = pausedDrafts
        if let activeDraft, activeDraft.hostID != nil, hasText { snapshot[activeDraft] = transcript }
        do {
            try archive.save(snapshot, background: background)
            return true
        } catch {
            log.warn("draft.save.failed")
            return false
        }
    }

    /// Only unsubmitted text crosses launches. No audio, send intent, timers,
    /// or recognition state ever enter the archive.
    nonisolated private struct DraftArchive: Sendable {
        private static let queue = DispatchQueue(label: "SlopZooka.voice-drafts")
        let directory: URL
        private var file: URL { directory.appendingPathComponent("drafts-v1.json") }

        func load() throws -> [DraftKey: String] {
            try Self.queue.sync {
                guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
                return try JSONDecoder().decode([DraftKey: String].self, from: Data(contentsOf: file))
            }
        }

        func save(_ drafts: [DraftKey: String], background: Bool) throws {
            if background {
                Self.queue.async {
                    do { try write(drafts) }
                    catch { Task { @MainActor in AppLog("voice").warn("draft.save.failed") } }
                }
            } else {
                try Self.queue.sync { try write(drafts) }
            }
        }

        private func write(_ drafts: [DraftKey: String]) throws {
            let manager = FileManager.default
            if drafts.isEmpty {
                if manager.fileExists(atPath: file.path) { try manager.removeItem(at: file) }
                return
            }
            if !manager.fileExists(atPath: directory.path) {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            #if os(visionOS)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            #endif
            try JSONEncoder().encode(drafts).write(to: file, options: [.atomic, .completeFileProtection])
        }
    }
}
