#if os(visionOS)
import AVFoundation
import Speech

nonisolated enum SpeechInputError: Error { case format, backlog }

/// One on-device analyzer per hold. Tap audio is always owned, mono, 16 kHz.
@MainActor final class ProgressiveSpeech {
    private var locale: Locale?
    private(set) var input: AsyncThrowingStream<[Float], Error>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private(set) var status = "Checking US English…"

    func prepare(for preferred: Locale = Locale(identifier: "en-US"), download: Bool = true) async {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: preferred) else {
            status = "SpeechTranscriber unavailable on this device."
            return
        }
        do {
            let module = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
            if await AssetInventory.status(forModules: [module]) != .installed {
                guard download, let download = try await AssetInventory.assetInstallationRequest(supporting: [module]) else {
                    status = "Speech model not installed."
                    return
                }
                status = "Downloading speech model…"
                try await download.downloadAndInstall()
            }
            locale = supported
            status = "Ready"
        } catch {
            status = "Speech model download failed. Retry online."
        }
    }

    var ready: Bool { locale != nil }

    func push(_ chunk: ArraySlice<Float>) { input?.yield(Array(chunk)) }
    func finish() { input?.finish() }
    func cancel() {
        input?.finish()
        input = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }

    func start(hints: [String], update: @escaping @Sendable @MainActor (String) -> Void,
               done: @escaping @Sendable @MainActor (String, String?) -> Void) -> Task<Void, Never>? {
        guard let locale else { done("", status); return nil }
        let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [module])
        self.analyzer = analyzer
        let (chunks, sink) = AsyncThrowingStream<[Float], Error>.makeStream(bufferingPolicy: .bufferingOldest(512))
        input = sink
        return Task.detached(priority: .userInitiated) {
            do {
                let context = AnalysisContext()
                context.contextualStrings[.general] = hints
                // SpeechTranscriber may ignore biasing on some OS versions.
                try? await analyzer.setContext(context)
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
                      let source = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
                      let converter = AVAudioConverter(from: source, to: format) else { throw SpeechInputError.format }
                let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(512))
                let reader = Task {
                    do { return try await Self.read(module, update: update) }
                    catch {
                        sink.finish(throwing: error)
                        throw error
                    }
                }
                defer { reader.cancel(); feed.finish() }
                try await analyzer.start(inputSequence: stream)
                for try await chunk in chunks {
                    try Task.checkCancellation()
                    let count = AVAudioFrameCount(chunk.count)
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: count),
                          let data = buffer.floatChannelData?[0] else { throw SpeechInputError.format }
                    buffer.frameLength = count
                    chunk.withUnsafeBufferPointer { if let base = $0.baseAddress { data.update(from: base, count: chunk.count) } }
                    let converted = try Self.convert(buffer, converter)
                    if converted.frameLength > 0, case .dropped = feed.yield(AnalyzerInput(buffer: converted)) {
                        throw SpeechInputError.backlog
                    }
                }
                feed.finish()
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                await done(try await reader.value, nil)
            } catch {
                await analyzer.cancelAndFinishNow()
                if !Task.isCancelled { await done("", "SpeechTranscriber failed (\((error as NSError).code)).") }
            }
        }
    }

    private static func read(_ module: SpeechTranscriber, update: @MainActor (String) -> Void) async throws -> String {
        var draft = ProgressiveTranscript()
        for try await result in module.results {
            try Task.checkCancellation()
            draft.receive(String(result.text.characters), final: result.isFinal)
            update(draft.text)
        }
        return draft.text
    }

    // AVAudioConverter invokes its input provider synchronously, possibly more than once.
    nonisolated private final class Source: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    }

    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter) throws -> AVAudioPCMBuffer {
        let format = converter.outputFormat
        if format == buffer.format { return buffer }
        let capacity = ceil(Double(buffer.frameLength) * format.sampleRate / 16_000) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity))
        else { throw SpeechInputError.format }
        let source = Source(buffer)
        let result = converter.convert(to: output, error: nil) { _, status in
            defer { source.buffer = nil }
            status.pointee = source.buffer == nil ? .noDataNow : .haveData
            return source.buffer
        }
        guard result != .error else { throw SpeechInputError.format }
        return output
    }
}

// The tap is serial. Neither the converter nor its borrowed input leaves the callback.
nonisolated final class MonoSpeechTap: @unchecked Sendable {
    let converter: AVAudioConverter
    let output: @Sendable ([Float]?) -> Void
    private var pending: AVAudioPCMBuffer?

    init(_ format: AVAudioFormat, _ output: @escaping @Sendable ([Float]?) -> Void) throws {
        guard format.sampleRate > 0, format.channelCount > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: format, to: mono) else { throw SpeechInputError.format }
        self.converter = converter
        self.output = output
    }

    func receive(_ input: AVAudioPCMBuffer) {
        pending = input
        defer { pending = nil }
        let size = Double(input.frameLength) * 16_000 / input.format.sampleRate
        guard let buffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
            frameCapacity: AVAudioFrameCount(size.rounded(.up)) + 64) else { output(nil); return }
        let status = converter.convert(to: buffer, error: nil) { [self] _, flag in
            flag.pointee = pending == nil ? .noDataNow : .haveData
            defer { pending = nil }
            return pending
        }
        guard status != .error, let data = buffer.floatChannelData else { output(nil); return }
        if buffer.frameLength > 0 {
            output(Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))))
        }
    }
}

#endif

/// Progressive results replace the volatile suffix. Apple supplies its own spacing
/// and punctuation, including for languages without word separators.
struct ProgressiveTranscript {
    private var committed = ""
    private(set) var text = ""

    mutating func receive(_ words: String, final: Bool) {
        text = committed + words
        if final { committed = text }
    }
}
