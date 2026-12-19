@preconcurrency import AVFoundation
import Foundation
import Darwin
@preconcurrency import Speech

@MainActor
final class SpeechCaptureController: SpeechCapturing {
    private(set) var state: SpeechCaptureState = .idle { didSet { onUpdate?() } }
    private(set) var transcript = "" { didSet { onUpdate?() } }
    private(set) var audioLevels = Array(repeating: 0.0, count: 5) { didSet { onAudioLevels?() } }
    var onAudioLevels: (() -> Void)?
    var onUpdate: (() -> Void)?
    private var finishOnPause = true
    private var hints: [String] = []
    func setVocabulary(_ terms: [String]) { hints = terms }

    private var progressive: ProgressiveSpeech?
    private var analysis: Task<Void, Never>?
    private var useLegacyOnce = false
    private static var downloading = Set<Locale>()
    private var spelling = SpeechSpelling(hints: [])

    private let worker = SpeechCaptureWorker { AudioSpeechSession(attempt: $0, emit: $1) }
    private let log = AppLog("speech-capture")
    private var attempt: SpeechCaptureAttempt?
    private var captureID: UUID?
    private var endpoint = SpeechEndpoint()
    private var segment = SpeechRecognitionSegment()
    private var endpointTask: Task<Void, Never>?
    private var finalResultTask: Task<Void, Never>?
    private var meterSamples = 0
    private var totalHandoffMs = 0.0
    private var maxHandoffMs = 0.0
    var onFinished: (() -> Void)?

    var isListening: Bool {
        if case .listening = state {
            return true
        }
        return false
    }

    func startListening(finishOnPause: Bool) async {
        guard captureID == nil else { return }
        self.finishOnPause = finishOnPause
        let id = UUID()
        captureID = id
        transcript = ""
        state = .preparing
        do {
            try await Self.requestPermissions()
            guard captureID == id else { return }
            endpoint = SpeechEndpoint()
            segment = SpeechRecognitionSegment()
            spelling = SpeechSpelling(hints: hints)
            await prepareTranscriber(id: id)
            guard captureID == id else { return }
            let attempt = SpeechCaptureAttempt(hints: hints, progressiveInput: progressive?.input)
            self.attempt = attempt
            try await log.operation("capture.start") {
                try await worker.start(attempt: attempt) { [weak self] event in
                    Task { @MainActor in
                        guard let self else { return }
                        if case let .timing(fields) = event {
                            self.log.child(["captureId": id.uuidString]).info("capture.audio.timing", fields.mapValues { String($0) })
                            return
                        }
                        guard self.captureID == id else { return }
                        self.receive(event)
                    }
                }
            }
            guard captureID == id else { return }
            state = .listening
            monitorEndpoint(id: id)
        } catch {
            guard captureID == id else { return }
            stopListening()
            state = .failed(error.localizedDescription)
        }
    }

    private func prepareTranscriber(id: UUID) async {
        if useLegacyOnce { useLegacyOnce = false; return }
        let locale = SFSpeechRecognizer()?.locale ?? Locale.current
        let speech = ProgressiveSpeech()
        await speech.prepare(for: locale, download: false)
        guard captureID == id else { return }
        guard speech.ready else {
            // Never hold up the microphone for an asset download.
            if Self.downloading.insert(locale).inserted {
                Task {
                    defer { Self.downloading.remove(locale) }
                    await speech.prepare(for: locale)
                }
            }
            return
        }
        progressive = speech
        analysis = speech.start(hints: hints, update: { [weak self] text in
            guard let self, captureID == id else { return }
            receive(.recognition(text, isFinal: false, hasMetadata: false, error: nil))
        }, done: { [weak self] text, issue in
            guard let self, captureID == id else { return }
            if let issue {
                failTranscription(issue)
            } else {
                receive(.recognition(text, isFinal: true, hasMetadata: false, error: nil))
            }
        })
    }

    /// Cancellation never submits, including delayed permission and recognition callbacks.
    func stopListening() {
        if meterSamples > 0 {
            log.child(["captureId": captureID?.uuidString ?? ""]).info("capture.meter.timing", [
                "samples": String(meterSamples), "meanHandoffMs": String(totalHandoffMs / Double(meterSamples)),
                "maxHandoffMs": String(maxHandoffMs),
            ])
        }
        meterSamples = 0
        totalHandoffMs = 0
        maxHandoffMs = 0
        captureID = nil
        analysis?.cancel()
        analysis = nil
        progressive?.cancel()
        progressive = nil
        endpointTask?.cancel()
        endpointTask = nil
        finalResultTask?.cancel()
        finalResultTask = nil
        if let attempt { worker.stop(attempt: attempt) }
        attempt = nil
        audioLevels = Array(repeating: 0, count: 5)
        state = .idle
    }

    func finishListening() {
        guard isListening, let id = captureID else { return }
        state = .finishing
        endpointTask?.cancel()
        // Give recognition a chance to correct its last partial result before sending.
        finalResultTask = Task { [weak self] in
            guard let self, let attempt = self.attempt else { return }
            await self.worker.finish(attempt: attempt)
            guard !Task.isCancelled, self.captureID == id else { return }
            self.progressive?.finish()
            try? await Task.sleep(for: .seconds(self.progressive == nil ? 1 : 3))
            guard !Task.isCancelled, self.captureID == id else { return }
            if self.progressive != nil {
                self.failTranscription("Transcription timed out. Review your draft and try again.")
            } else {
                self.complete()
            }
        }
    }

    private func failTranscription(_ issue: String) {
        useLegacyOnce = true
        stopListening()
        state = .failed(issue)
    }

    private func complete() {
        stopListening()
        onFinished?()
    }

    func clearTranscript() {
        transcript = ""
        if case .failed = state {
            state = .idle
        }
        if case .unavailable = state {
            state = .idle
        }
    }

    static var hasPermissions: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVAudioApplication.shared.recordPermission == .granted
    }

    static var permissionDenial: String? {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .denied, .restricted: return "Speech recognition is off"
        default: break
        }
        if AVAudioApplication.shared.recordPermission == .denied { return "Microphone access is off" }
        return nil
    }

    static func requestPermissions() async throws {
        try Task.checkCancellation()
        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }

        guard speechStatus == .authorized else {
            throw SpeechCaptureError.permissions("Speech recognition permission was denied.")
        }
        try Task.checkCancellation()

        let micGranted = await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }

        guard micGranted else {
            throw SpeechCaptureError.permissions("Microphone permission was denied.")
        }
        try Task.checkCancellation()
    }

    private func receive(_ event: SpeechCaptureWorker.Event) {
        switch event {
        case let .levels(levels, heardVoice, producedAt):
            guard isListening else { return }
            let handoffMs = max(0, ProcessInfo.processInfo.systemUptime - producedAt) * 1000
            meterSamples += 1
            totalHandoffMs += handoffMs
            maxHandoffMs = max(maxHandoffMs, handoffMs)
            if finishOnPause && heardVoice { endpoint.heardVoice(at: ProcessInfo.processInfo.systemUptime) }
            audioLevels = levels
        case .timing: break // Recorded at intake, even after the attempt has ended.
        case let .availability(available):
            if !available {
                stopListening()
                state = .unavailable("Speech recognition became unavailable.")
            }
        case let .recognition(text, isFinal, hasMetadata, error):
            let finished = segment.receive(spelling.apply(text), isFinal: isFinal, hasUtteranceMetadata: hasMetadata,
                isFinishing: state == .finishing, hasError: error != nil)
            transcript = segment.transcript
            if !text.isEmpty { endpoint.received(transcript, at: ProcessInfo.processInfo.systemUptime) }
            if finished { complete(); return }
            if let error {
                stopListening()
                state = .failed(error)
            }
        }
    }

    private func monitorEndpoint(id: UUID) {
        let startedAt = ProcessInfo.processInfo.systemUptime
        endpointTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self, self.captureID == id, self.isListening else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if (self.finishOnPause && self.endpoint.shouldFinish(at: now))
                    || (!self.finishOnPause && SpeechRecognitionSegment.shouldRotate(elapsed: now - startedAt, progressive: self.progressive != nil)) {
                    self.finishListening()
                    return
                }
            }
        }
    }
}

nonisolated private enum SpeechCaptureError: LocalizedError {
    case permissions(String)
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case let .permissions(message), let .unavailable(message):
            return message
        }
    }
}

nonisolated private final class AudioSpeechSession: NSObject, SpeechCaptureSession, SFSpeechRecognizerDelegate {
    let attempt: SpeechCaptureAttempt
    let emit: @Sendable (SpeechCaptureWorker.Event) -> Void
    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer()
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private var hasTap = false
    private var isActive = false

    init(attempt: SpeechCaptureAttempt, emit: @escaping @Sendable (SpeechCaptureWorker.Event) -> Void) {
        self.attempt = attempt
        self.emit = emit
        super.init()
        if attempt.progressiveInput == nil { recognizer?.delegate = self }
    }

    func speechRecognizer(_ speechRecognizer: SFSpeechRecognizer, availabilityDidChange available: Bool) {
        emit(.availability(available))
    }

    func start() throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        if attempt.progressiveInput == nil {
            guard let recognizer, recognizer.isAvailable else {
                throw SpeechCaptureError.unavailable("Speech recognition is unavailable right now.")
            }
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            if request.requiresOnDeviceRecognition { request.contextualStrings = attempt.hints }
        }
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers])
        let preferredBufferAccepted = (try? audio.setPreferredIOBufferDuration(0.01)) != nil
        try audio.setActive(true)
        isActive = true
        try attempt.checkCancellation()
        emit(.timing(["requestedIOBufferMs": 10, "preferredBufferAccepted": preferredBufferAccepted ? 1 : 0,
            "actualIOBufferMs": audio.ioBufferDuration * 1000, "inputLatencyMs": audio.inputLatency * 1000,
            "sampleRate": audio.sampleRate]))

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let mono = try attempt.progressiveInput.map { sink in
            try MonoSpeechTap(format) { samples in
                guard let samples else { sink.finish(throwing: SpeechInputError.format); return }
                if case .dropped = sink.yield(samples) { sink.finish(throwing: SpeechInputError.backlog) }
            }
        }
        let tap = AudioTap(request: request, mono: mono, emit: emit)
        input.installTap(onBus: 0, bufferSize: 256, format: format) { buffer, time in tap.receive(buffer, time: time) }
        hasTap = true
        engine.prepare()
        try attempt.checkCancellation()
        try engine.start()
        let emit = emit
        guard attempt.progressiveInput == nil, let recognizer else { return }
        task = recognizer.recognitionTask(with: request) { result, error in
            emit(.recognition(result?.bestTranscription.formattedString ?? "", isFinal: result?.isFinal == true,
                hasMetadata: result?.speechRecognitionMetadata != nil, error: error?.localizedDescription))
        }
        try attempt.checkCancellation()
    }

    func finish() {
        stopAudio()
        if attempt.progressiveInput == nil { request.endAudio() }
    }

    func stop() {
        stopAudio()
        task?.cancel()
        task = nil
    }

    private func stopAudio() {
        engine.stop()
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        if isActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            isActive = false
        }
    }
}

/// AVAudioEngine serializes callbacks for this tap. Meter state never crosses
/// threads, and throttling happens before scheduling any UI work.
nonisolated private final class AudioTap: @unchecked Sendable {
    private let mono: MonoSpeechTap?
    private let request: SFSpeechAudioBufferRecognitionRequest
    private let emit: @Sendable (SpeechCaptureWorker.Event) -> Void
    private var meter = SpeechLevelMeter()
    private var lastUpdate: TimeInterval = 0
    private var heardVoice = false
    private var bufferCount = 0
    private var totalBufferMs = 0.0
    private var totalIntervalMs = 0.0
    private var previousCallbackAt: TimeInterval?
    private var maxBufferAgeMs = 0.0
    private var maxBufferEndAgeMs = 0.0

    init(request: SFSpeechAudioBufferRecognitionRequest, mono: MonoSpeechTap?, emit: @escaping @Sendable (SpeechCaptureWorker.Event) -> Void) {
        self.mono = mono
        self.request = request
        self.emit = emit
    }

    func receive(_ buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        let now = ProcessInfo.processInfo.systemUptime
        defer {
            if let mono { mono.receive(buffer) } else { request.append(buffer) }
        }
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let bufferMs = Double(buffer.frameLength) / buffer.format.sampleRate * 1000
        bufferCount += 1
        totalBufferMs += bufferMs
        if let previousCallbackAt { totalIntervalMs += (now - previousCallbackAt) * 1000 }
        previousCallbackAt = now
        if time.isHostTimeValid {
            let ageMs = (AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: time.hostTime)) * 1000
            maxBufferAgeMs = max(maxBufferAgeMs, ageMs)
            maxBufferEndAgeMs = max(maxBufferEndAgeMs, ageMs - bufferMs)
        }
        // Bounded summaries identify actual tap buffering without logging audio,
        // microphone levels, transcripts, or one event per callback.
        if bufferCount == 1 || bufferCount == 10 {
            emit(.timing(["buffers": Double(bufferCount), "meanBufferMs": totalBufferMs / Double(bufferCount),
                "meanCallbackIntervalMs": totalIntervalMs / Double(max(1, bufferCount - 1)),
                "maxBufferAgeMs": maxBufferAgeMs, "maxBufferEndAgeMs": maxBufferEndAgeMs]))
        }
        var energy: Float = 0
        for index in 0..<Int(buffer.frameLength) { energy += samples[index] * samples[index] }
        let rms = sqrt(energy / Float(buffer.frameLength))
        heardVoice = heardVoice || rms > 0.015
        guard now - lastUpdate >= 1 / 60 else { return }
        lastUpdate = now
        let levels = meter.receive(samples: UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)),
            sampleRate: buffer.format.sampleRate)
        emit(.levels(levels, heardVoice: heardVoice, producedAt: now))
        heardVoice = false
    }
}
