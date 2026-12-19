import AVFoundation
import Speech

/// A new analyzer per take, with the same 16 kHz source used by the other three engines.
@MainActor final class ProgressiveSpeech {
    private var locale: Locale?
    private var input: AsyncStream<[Float]>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private(set) var status = "Checking US English…"

    func prepare() async {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            status = "SpeechTranscriber unavailable on this device."
            return
        }
        do {
            let module = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
            if let download = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                status = "Downloading US English…"
                try await download.downloadAndInstall()
            }
            locale = supported
            status = "Ready"
        } catch {
            status = "US English download failed. Retry online."
        }
    }

    func push(_ chunk: ArraySlice<Float>) { input?.yield(Array(chunk)) }
    func finish() { input?.finish() }
    func cancel() {
        input?.finish()
        input = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }

    func start(hints: [String], update: @escaping @MainActor (String) -> Void,
               done: @escaping @MainActor (String, String) -> Void) -> Task<Void, Never>? {
        guard let locale else { done("", status); return nil }
        let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [module])
        self.analyzer = analyzer
        let (chunks, sink) = AsyncStream<[Float]>.makeStream()
        input = sink
        return Task {
            do {
                let context = AnalysisContext()
                context.contextualStrings[.general] = hints
                // SpeechTranscriber may ignore biasing on some OS versions.
                try? await analyzer.setContext(context)
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
                      let source = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
                      let converter = AVAudioConverter(from: source, to: format) else { throw LabError.audio }
                let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
                let reader = Task {
                    var committed = ""
                    var draft = ""
                    for try await result in module.results {
                        try Task.checkCancellation()
                        let words = String(result.text.characters)
                        draft = committed + words
                        if result.isFinal { committed = draft }
                        update(draft)
                    }
                    return draft
                }
                defer { reader.cancel(); feed.finish() }
                try await analyzer.start(inputSequence: stream)
                for await chunk in chunks {
                    try Task.checkCancellation()
                    let count = AVAudioFrameCount(chunk.count)
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: count),
                          let data = buffer.floatChannelData?[0] else { throw LabError.audio }
                    buffer.frameLength = count
                    chunk.withUnsafeBufferPointer { if let base = $0.baseAddress { data.update(from: base, count: chunk.count) } }
                    let converted = try Self.convert(buffer, converter)
                    if converted.frameLength > 0 { feed.yield(AnalyzerInput(buffer: converted)) }
                }
                feed.finish()
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                done(try await reader.value, "No speech detected.")
            } catch {
                await analyzer.cancelAndFinishNow()
                if !Task.isCancelled { done("", "SpeechTranscriber failed (\((error as NSError).code)).") }
            }
        }
    }

    // AVAudioConverter invokes its input provider synchronously, possibly more than once.
    private final class Source: @unchecked Sendable {
        var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter) throws -> AVAudioPCMBuffer {
        let format = converter.outputFormat
        if format == buffer.format { return buffer }
        let capacity = ceil(Double(buffer.frameLength) * format.sampleRate / 16_000) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(capacity))
        else { throw LabError.audio }
        let source = Source(buffer)
        let result = converter.convert(to: output, error: nil) { _, status in
            defer { source.buffer = nil }
            status.pointee = source.buffer == nil ? .noDataNow : .haveData
            return source.buffer
        }
        guard result != .error else { throw LabError.audio }
        return output
    }
}
