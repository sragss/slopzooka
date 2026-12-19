import AVFoundation

// The tap is serial. Neither the converter nor its borrowed input leaves the callback.
private final class Tap: @unchecked Sendable {
    let converter: AVAudioConverter
    let output: AsyncStream<[Float]>.Continuation
    private var pending: AVAudioPCMBuffer?

    init(_ format: AVAudioFormat, _ output: AsyncStream<[Float]>.Continuation) throws {
        guard format.sampleRate > 0, format.channelCount > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: format, to: mono) else { throw LabError.audio }
        self.converter = converter
        self.output = output
    }

    func receive(_ input: AVAudioPCMBuffer) {
        pending = input
        defer { pending = nil }
        let size = Double(input.frameLength) * 16_000 / input.format.sampleRate
        guard let buffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
            frameCapacity: AVAudioFrameCount(size.rounded(.up)) + 64) else { output.finish(); return }
        let status = converter.convert(to: buffer, error: nil) { [self] _, flag in
            flag.pointee = pending == nil ? .noDataNow : .haveData
            defer { pending = nil }
            return pending
        }
        guard status != .error, let data = buffer.floatChannelData else { output.finish(); return }
        if buffer.frameLength > 0 {
            output.yield(Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))))
        }
    }
}

@MainActor final class Microphone {
    private var engine: AVAudioEngine?
    func start() throws -> AsyncStream<[Float]> {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        let (stream, sink) = AsyncStream<[Float]>.makeStream()
        let tap = try Tap(format, sink)
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            tap.receive(buffer)
        }
        self.engine = engine
        try engine.start()
        return stream
    }

    func stop() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
