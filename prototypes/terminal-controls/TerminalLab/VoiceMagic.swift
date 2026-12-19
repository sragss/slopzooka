import RealityKit
import SwiftUI

/// Presentation only. The production controller owns the gesture, deadline and receipt.
struct VoiceMagic: View {
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.voiceSpace) private var space

    private var active: Bool {
        voice.targetID == LabModel.terminalID && voice.mode == .terminal &&
            (voice.captureState == .preparing || voice.captureState == .listening || voice.captureState == .finishing ||
             voice.sendDeadline != nil || voice.isSubmitting)
    }

    var body: some View {
        GeometryReader { frame in
            if !reduceMotion {
                let inset = WindowVoiceControlLayout.edgeInset + WindowVoiceControlLayout.hitSize / 2
                let destination = CGPoint(x: frame.size.width / 2, y: frame.size.height - inset)
                if active && space?.presented != true {
                    MagicFlight(meter: voice.audioMeter, deadline: voice.sendDeadline,
                                submitting: voice.isSubmitting,
                                distance: frame.size.width / 2 - inset - 130)
                        .position(destination)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if space?.presented != true && !reduceMotion {
                VoiceArrival(id: LabModel.terminalID, style: .orb)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct MagicFlight: View {
    @ObservedObject var meter: VoiceAudioMeter
    let deadline: Date?
    let submitting: Bool
    let distance: CGFloat
    @State private var progress = 0.0

    var body: some View {
        let energy = deadline == nil && !submitting ? (meter.levels.last ?? 0) : 0.5
        ZStack {
            Circle().fill(RadialGradient(
                colors: [.white, .cyan, .blue.opacity(0.6), .indigo.opacity(0.2), .clear],
                center: .center, startRadius: 3, endRadius: 60))
            SwirlingDust()
            RealityView { content in
                let core = ModelEntity(mesh: .generateSphere(radius: 0.009),
                                       materials: [UnlitMaterial(color: .white, applyPostProcessToneMap: false)])
                core.components.set(VoiceParticles.cloud())
                content.add(core)
            }
            .frame(width: 120, height: 120)
        }
        .frame(width: 120, height: 120)
        .scaleEffect(0.58 + 0.4 * energy)
        .animation(.spring(duration: 0.22, bounce: 0.08), value: energy)
        .modifier(FlightArc(progress: progress, distance: distance))
        .onChange(of: deadline, initial: true) { _, end in
            if let end {
                let remaining = max(0, end.timeIntervalSinceNow)
                withAnimation(.timingCurve(0.35, 0, 0.8, 0.55, duration: remaining)) { progress = 1 }
            } else if submitting {
                progress = 1
            } else {
                withAnimation(.spring(duration: 0.36, bounce: 0.12)) { progress = 0 }
            }
        }
    }


}

/// A stable spiral gives the halo texture even before the 3D emitter warms up.
private struct SwirlingDust: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                for i in 0..<100 {
                    let seed = Double(i)
                    let phase = (seed * 0.618 + time * 0.45).truncatingRemainder(dividingBy: 1)
                    let radius = 9 + 49 * (1 - phase)
                    let arm = Double(i % 3) * (2 * Double.pi / 3)
                    let angle = arm + phase * 3.5 - time * 1.6 + 0.28 * sin(seed * 31)
                    let x = size.width / 2 + radius * cos(angle)
                    let y = size.height / 2 + radius * sin(angle)
                    let diameter = 1 + 2.5 * pow(sin(seed * 13), 4)
                    let dot = CGRect(x: x, y: y, width: diameter, height: diameter)
                    context.opacity = sin(.pi * phase)
                    context.fill(Path(ellipseIn: dot), with: .color(i.isMultiple(of: 3) ? .cyan : .white))
                }
            }
        }
    }
}

private struct FlightArc: AnimatableModifier {
    nonisolated var progress: Double
    let distance: CGFloat
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        ZStack {
            ForEach(1...16, id: \.self) { index in
                let lag = Double(index) / 17
                let point = max(0, progress - lag * 0.28)
                Circle().fill(.cyan)
                    .frame(width: 7 - lag * 6, height: 7 - lag * 6)
                    .opacity(point > 0 ? (1 - lag) * 0.85 : 0)
                    .offset(x: distance * (1 - point), y: -44 * sin(.pi * point))
            }
            content
                .offset(z: 36 + 36 * sin(.pi * progress))
                .offset(x: distance * (1 - progress), y: -44 * sin(.pi * progress))
        }
    }
}
