import AVFAudio
import RealityKit

/// The lower breath travels with the core. The finer hiss follows the stream
/// to the glass. Neither plays while recording or announces a successful send.
@MainActor
final class VoiceSolarAudio {
    private let core = Entity()
    private let tip = Entity()
    private var clips: (core: AudioBufferResource, tip: AudioBufferResource)?
    private var body: AudioPlaybackController?
    private var air: AudioPlaybackController?

    init(root: Entity) {
        for source in [core, tip] {
            source.spatialAudio = SpatialAudioComponent(reverbLevel: -9)
            root.addChild(source)
        }
        let duration = TerminalVoiceController.sendDelay
        Task { [weak self] in
            let samples = await Task.detached(priority: .utility) {
                EclipseSound.render(duration: duration)
            }.value
            guard let self else { return }
            do {
                clips = try (Self.resource(samples.core), Self.resource(samples.tip))
            } catch {
                AppLog("voice-magic").error("eclipse.audio.prepare.failed", error: error)
            }
        }
    }

    private static func resource(_ samples: [Float]) throws -> AudioBufferResource {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: EclipseSound.rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw CocoaError(.fileReadUnknown) }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        return try AudioBufferResource(buffer: buffer)
    }

    func update(_ frame: VoiceEffectFrame) {
        let progress = frame.progress
        guard !frame.held, progress > 0, progress < 1, let clips else { stop(); return }
        let pull = frame.solarPull
        // Match the leading edge of the sheet in slzVoiceTransfer.
        let head = simd_smoothstep(0.035, 0.48, pull)
        core.position = frame.position + frame.solarOutflow
        tip.position = frame.position + (frame.destination - frame.position) * head
            + frame.solarBow * (4 * head * (1 - head))
        if body == nil { body = play(clips.core, on: core, at: progress) }
        // A flick coasts before the stream breaks free. Start its flutter on
        // the actual compression and fit the rest to the same send deadline.
        if air == nil, pull >= 0.07 {
            air = play(clips.tip, on: tip, at: pull, speed: Double((1 - pull) / (1 - progress)))
        }
    }

    private func play(_ clip: AudioBufferResource, on source: Entity, at progress: Float,
                      speed: Double = 1) -> AudioPlaybackController {
        let player = source.prepareAudio(clip)
        player.seek(to: .seconds(Double(progress) * TerminalVoiceController.sendDelay))
        player.speed = speed
        player.gain = -60
        player.play()
        player.fade(to: 0, duration: 0.005)
        return player
    }

    func stop() {
        body?.stop()
        air?.stop()
        body = nil
        air = nil
    }
}

/// Render two dry mono signals once, outside both the scene and audio callbacks.
private nonisolated enum EclipseSound {
    static let rate = 48_000.0

    // State-variable bandpass. Sweep the resonance while keeping phase continuous.
    private struct Band {
        var low = 0.0
        var band = 0.0
        mutating func filter(_ noise: Double, _ hertz: Double, _ damping: Double) -> Double {
            let step = 2 * Double.pi * hertz / rate
            low += step * band
            band += step * (noise - low - damping * band)
            return band
        }
    }

    static func render(duration: Double) -> (core: [Float], tip: [Float]) {
        let count = Int(duration * rate)
        var core = [Float](repeating: 0, count: count)
        var tip = core
        var seed: UInt32 = 0xEC11_95E
        var pressure = Band(), wind = Band(), silk = Band(), glass = Band(), dust = Band()
        var phase = 0.0, overtone = 0.0
        for i in 0..<count {
            let u = Double(i) / Double(count)
            func bell(_ center: Double, _ width: Double) -> Double {
                let x = (u - center) / width
                return exp(-x * x)
            }
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Double(Int32(bitPattern: seed)) / 2_147_483_648
            let squeeze = bell(0.082, 0.068)
            let rush = bell(0.33, 0.215)
            let ripple = bell(0.452, 0.065)
            let drain = bell(0.841, 0.144)
            let fade = simd_smoothstep(0, 0.045, u) * (1 - simd_smoothstep(0.85, 0.97, u))
            let bass = pressure.filter(noise, 96 + 72 * squeeze + 65 * ripple + 42 * drain, 0.30)
            let breath = wind.filter(noise, 235 + 310 * squeeze + 150 * rush + 180 * drain, 0.58)
            phase += 2 * Double.pi * (92 + 19 * squeeze - 13 * rush + 16 * ripple - 24 * drain) / rate
            let hum = sin(phase + 1.2 * bass) + 0.47 * sin(phase * 2.012 + 0.5 * breath)
            let weight = 0.09 + 0.55 * squeeze + 0.28 * rush + 0.52 * ripple + 0.78 * drain
            core[i] = Float(fade * weight * (0.26 * bass + 0.14 * breath + 0.038 * hum))

            let flash = bell(0.105, 0.025)
            let flutter = sin(46 * u + 61 * u * u + 1.4 * sin(31 * u))
            let hiss = silk.filter(noise, 2450 + 550 * rush + 1750 * drain, 0.76)
            let glint = glass.filter(noise, 840 + 370 * rush + 295 * ripple + 450 * drain + 127 * flutter, 0.11)
            let mist = dust.filter(noise, 3950 + 1080 * rush + 880 * flutter, 0.09)
            overtone += 2 * Double.pi * (588 - 161 * u + 2.8 * flutter + 43 * squeeze) / rate
            let choir = sin(overtone + 1.8 * breath) + 0.66 * sin(overtone * 1.506 + 1.3 * bass)
            let edge = 1.04 * flash + 0.39 * rush + 0.54 * ripple + 0.47 * drain
            let dusting = pow(max(0, flutter), 8) * 0.009 * mist
            let veil = (0.045 * hiss + 0.021 * glint + 0.013 * choir + dusting) * (0.88 + 0.20 * flutter)
            tip[i] = Float(fade * simd_smoothstep(0.07, 0.094, u) * edge * veil)
        }
        return (core, tip)
    }
}
