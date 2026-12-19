import AVFoundation
import Observation
import Speech

enum Engine: String, CaseIterable {
    case apple = "Dictation", progressive = "Transcriber", whisper = "Whisper", parakeet = "Parakeet"
}

struct Reading {
    var text = ""
    var status = "Ready"
    var seconds: Double?
    var first: Double?
    var changes = 0
    var lastLive = ""
    var replay = false
}

@MainActor @Observable final class Comparison {
    var vocabulary = "SlopZooka, visionOS, Codex, SwiftUI, WebKit, WindowGateway, pnpm, worktree"
    // A developer can supply the same ranked terms to this isolated app without pairing it.
    // Consume the short-lived transfer once, only between takes.
    var hasSnapshot = false
    func importHints() {
        guard !recording, !busy else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dictation-hints.json")
        guard let data = try? Data(contentsOf: file), data.count <= 12000,
              let terms = try? JSONDecoder().decode([String].self, from: data),
              !terms.isEmpty, terms.count <= 40, terms.allSatisfy({ !$0.isEmpty && $0.count <= 56 }) else { return }
        try? FileManager.default.removeItem(at: file)
        vocabulary = terms.joined(separator: ", ")
        hasSnapshot = true
    }
    var useHints = true
    var readings: [Engine: Reading] = [:]
    var previous: [Engine: Reading] = [:]
    var previousLabel = ""
    var runLabel = ""
    var message = "Record up to 30 seconds in English."
    var recording = false
    var busy = false
    var hasTake = false
    var elapsed = 0.0

    private let progressive = ProgressiveSpeech()
    var progressiveStatus = "Checking US English…"
    func prepareSpeech() async {
        await progressive.prepare()
        progressiveStatus = progressive.status
        log.info("transcriber.prepared", ["available": String(progressiveStatus == "Ready")])
    }

    private let microphone = Microphone()
    private let models: [Engine: OfflineModels] = [.whisper: OfflineModels(), .parakeet: OfflineModels()]
    private var samples: [Float] = []
    private var jobs: [Task<Void, Never>] = []
    private var apple: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var generation = UUID()
    private var whisperPrompt = ""
    private var started = 0.0
    private var stopped = 0.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private let log = AppLog("dictation")
    var warming = true

    func prepare() async {
        guard warming else { return }
        // Initialize backends serially before measuring live latency, including the first kernels.
        for engine in [Engine.parakeet, .whisper] {
            let name = engine == .whisper ? "model" : "parakeet"
            guard let model = Bundle.main.url(forResource: name, withExtension: "bin") else { continue }
            do {
                _ = try await models[engine]?.decode(Array(repeating: 0, count: 16_000), model: model,
                    prompt: engine == .whisper ? "" : nil, partial: true)
            } catch {
                log.warn("prepare.failed", ["engine": engine.rawValue])
            }
        }
        warming = false
    }

    #if targetEnvironment(simulator) && DEBUG
    func loadSampleIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-compareSample"), !recording else { return }
        do {
            let file = try AVAudioFile(forReading: URL.documentsDirectory.appendingPathComponent("sample.wav"))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
            else { throw LabError.audio }
            try file.read(into: buffer)
            guard let pcm = buffer.floatChannelData?[0] else { throw LabError.audio }
            let data = Array(UnsafeBufferPointer(start: pcm, count: Int(buffer.frameLength)))
            begin(live: true)
            let id = generation
            jobs.append(Task {
                for i in stride(from: 0, to: data.count, by: 1600) {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard generation == id, recording else { return }
                    receive(Array(data[i..<min(i + 1600, data.count)]))
                }
                finish()
            })
        } catch { message = "Couldn’t open sample.wav." }
    }
    #endif

    func start() async {
        guard !busy, !recording else { return }
        busy = true
        let id = generation
        let granted = await AVAudioApplication.requestRecordPermission()
        guard generation == id else { return }
        guard granted else { busy = false; message = "Allow microphone access in Settings."; return }
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
            }
        }
        guard generation == id else { return }
        clear()
        do {
            let stream = try microphone.start()
            begin(live: true)
            let token = generation
            jobs.append(Task {
                for await chunk in stream {
                    guard generation == token, recording else { return }
                    receive(chunk)
                }
                if generation == token && recording { finish() }
            })
            jobs.append(Task {
                try? await Task.sleep(for: .seconds(31))
                if generation == token && recording { finish() }
            })
        } catch {
            clear()
            message = "Couldn’t record. Check microphone access and try again."
        }
    }

    private func receive(_ chunk: [Float]) {
        let part = chunk.prefix(480_000 - samples.count)
        samples.append(contentsOf: part)
        elapsed = Double(samples.count) / 16_000
        feedApple(part)
        if samples.count >= 480_000 { finish() }
    }

    func finish() {
        guard recording else { return }
        stopped = now
        recording = false
        microphone.stop()
        guard samples.count >= 8000 else { clear(); message = "Speak for at least half a second."; return }
        hasTake = true
        busy = true
        message = "Finishing the full recording…"
        for engine in Engine.allCases {
            if readings[engine]?.seconds == nil { readings[engine]?.status = "Finishing…" }
            let draft = readings[engine]?.text ?? ""
            readings[engine]?.lastLive = draft
        }
        request?.endAudio()
        progressive.finish()
        finalize()
    }

    private func cancel() {
        generation = UUID()
        jobs.forEach { $0.cancel() }
        jobs.removeAll()
        apple?.cancel()
        apple = nil
        progressive.cancel()
        request = nil
    }

    func clear() {
        cancel()
        microphone.stop()
        samples = []
        readings = [:]
        previous = [:]
        elapsed = 0
        hasTake = false
        busy = false
        recording = false
        message = "Record up to 30 seconds in English."
    }

    func compare() {
        guard hasTake, !busy else { return }
        previous = readings
        previousLabel = runLabel
        begin(live: false)
        feedApple(samples[...])
        request?.endAudio()
        progressive.finish()
        finalize()
    }

    private func begin(live: Bool) {
        cancel()
        started = now
        stopped = started
        recording = live
        busy = !live
        let hints = useHints ? vocabulary.split(separator: ",").map {
            String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        }.filter { !$0.isEmpty }.prefix(100).map { $0 } : []
        // Keep the highest-ranked terms within a short prompt for small.en.
        whisperPrompt = hints.prefix(24).joined(separator: ", ")
        runLabel = hints.isEmpty ? "No hints" : hints.joined(separator: ", ")
        readings = Dictionary(uniqueKeysWithValues: Engine.allCases.map {
            ($0, Reading(status: live ? "Listening…" : "Processing…", replay: !live))
        })
        message = live ? "Listening · drafts may change" : "Rerunning the same take…"
        log.child(["actionId": generation.uuidString]).info("take.started", ["live": String(live), "hintCount": String(hints.count)])
        recognizeApple(generation, hints)
        let id = generation
        if let job = progressive.start(hints: hints, update: { [weak self] text in
            guard let self, generation == id, recording, readings[.progressive]?.seconds == nil else { return }
            partial(.progressive, text)
        }, done: { [weak self] text, issue in
            self?.complete(.progressive, id, text, issue ?? "No speech detected.")
        }) { jobs.append(job) }
        if live {
            for engine in models.keys { decode(engine, generation, live: true) }
        }
    }

    private func finalize() {
        let id = generation
        for engine in models.keys { decode(engine, id, live: false) }
        jobs.append(Task {
            try? await Task.sleep(for: .seconds(35))
            guard generation == id, busy else { return }
            apple?.cancel()
            for engine in Engine.allCases where readings[engine]?.seconds == nil {
                complete(engine, id, "", "Timed out")
            }
        })
    }

    // Never queue a backlog of partials. Each decoder takes the newest snapshot when free.
    private func decode(_ engine: Engine, _ id: UUID, live: Bool) {
        guard let decoder = models[engine] else { return }
        let prompt = engine == .whisper ? whisperPrompt : nil
        jobs.append(Task {
            var last = 0
            while generation == id && recording == live {
                if live && samples.count - last < 9600 {
                    try? await Task.sleep(for: .milliseconds(60))
                    continue
                }
                last = samples.count
                do {
                    let name = engine == .whisper ? "model" : "parakeet"
                    guard let model = Bundle.main.url(forResource: name, withExtension: "bin") else { throw LabError.model }
                    let text = try await decoder.decode(samples, model: model, prompt: prompt, partial: live)
                    guard generation == id, recording == live else { return }
                    if live { partial(engine, text) } else { complete(engine, id, text); return }
                } catch {
                    guard generation == id, recording == live else { return }
                    if live { readings[engine]?.status = "Live decode failed" }
                    else { complete(engine, id, "", error.localizedDescription) }
                    return
                }
            }
        })
    }

    private func feedApple(_ chunk: ArraySlice<Float>) {
        progressive.push(chunk)
        guard let request, !chunk.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk.count)),
              let data = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        chunk.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { data.update(from: base, count: source.count) }
        }
        request.append(buffer)
    }

    private func recognizeApple(_ id: UUID, _ hints: [String]) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition else {
            complete(.apple, id, "", "Check Speech Recognition and US English dictation in Settings.")
            return
        }
        let input = SFSpeechAudioBufferRecognitionRequest()
        request = input
        input.requiresOnDeviceRecognition = true
        input.taskHint = .dictation
        input.contextualStrings = hints
        input.shouldReportPartialResults = true
        apple = recognizer.recognitionTask(with: input) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let done = result?.isFinal == true || error != nil
            Task { @MainActor in
                guard let self, self.generation == id, self.readings[.apple]?.seconds == nil else { return }
                if self.recording { self.partial(.apple, text) }
                if done { self.complete(.apple, id, text, "No offline result.") }
            }
        }
    }

    private func partial(_ engine: Engine, _ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var row = readings[engine], !value.isEmpty, row.text != value else { return }
        row.text = value
        row.first = row.first ?? now - started
        row.changes += 1
        readings[engine] = row
    }

    private func complete(_ engine: Engine, _ id: UUID, _ text: String, _ failure: String = "No speech detected.") {
        guard id == generation, var row = readings[engine], row.seconds == nil else { return }
        if engine == .apple { apple = nil; request = nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        row.seconds = now - stopped
        row.status = value.isEmpty ? failure : recording ? "Ended early" : "Final"
        if !value.isEmpty { row.text = value }
        readings[engine] = row
        log.child(["actionId": id.uuidString]).info("engine.finished", [
            "engine": engine.rawValue, "durationMs": String(Int(elapsed * 1000)),
            "firstMs": row.first.map { String(Int($0 * 1000)) } ?? "none", "updates": String(row.changes),
            "finishMs": String(Int((row.seconds ?? 0) * 1000)), "early": String(recording),
            "success": String(!value.isEmpty), "wordCount": String(value.split(whereSeparator: \.isWhitespace).count)
        ])
        if !recording && readings.values.allSatisfy({ $0.seconds != nil }) {
            busy = false
            message = "Change hints and rerun, or record again."
        }
    }
}
