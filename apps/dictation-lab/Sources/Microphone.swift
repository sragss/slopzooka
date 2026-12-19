import AVFoundation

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
        let tap = try MonoSpeechTap(format) { samples in
            if let samples { sink.yield(samples) } else { sink.finish() }
        }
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
