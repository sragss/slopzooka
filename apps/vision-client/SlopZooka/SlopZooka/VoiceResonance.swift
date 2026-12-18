import RealityKit
import UIKit
import simd

/// A three-string harp. The terminal is the bridge, the pinch is the pick.
@MainActor
final class VoiceResonance {
    let root = Entity()
    private let bridge = Entity()
    private let pick: Entity
    private var notes: [Entity] = []
    private var pegs: [Entity] = []
    private static let segments = 24
    private let strings: LowLevelInstanceData?
    private var previous: (time: Double, position: SIMD3<Float>)?
    private var bend = SIMD3<Float>.zero
    private var phase: Float = 0
    private var pluck: Float = 0
    private var wasHeld = false

    init(drawPick: Bool) {
        let mint = UIColor(red: 0.48, green: 1, blue: 0.85, alpha: 1)
        let sphere = MeshResource.generateSphere(radius: 1)
        func pearl(_ color: UIColor) -> Entity {
            let light = UnlitMaterial(color: color, applyPostProcessToneMap: false)
            let point = ModelEntity(mesh: sphere, materials: [light])
            var glow = UnlitMaterial(color: .systemMint)
            glow.blending = .transparent(opacity: .init(floatLiteral: 0.22))
            let halo = ModelEntity(mesh: sphere, materials: [glow])
            halo.scale = .init(repeating: 2.2)
            point.addChild(halo)
            return point
        }
        pick = pearl(.white)
        strings = try? LowLevelInstanceData(instanceCount: 3 * Self.segments)
        if drawPick { root.addChild(pick) }
        root.addChild(bridge)
        for _ in 0..<3 {
            let peg = pearl(mint)
            let note = pearl(.white)
            bridge.addChild(peg)
            bridge.addChild(note)
            pegs.append(peg)
            notes.append(note)
        }

        // Two draws share the same segment transforms, one for the bright
        // filaments and one for their soft outer light. Pearls work on their own.
        guard let strings else { return }
        for radius: Float in [1, 3.4] {
            let mesh = MeshResource.generateCylinder(height: 1, radius: radius)
            var material = UnlitMaterial(color: mint, applyPostProcessToneMap: false)
            if radius > 1 { material.blending = .transparent(opacity: .init(floatLiteral: 0.13)) }
            let entity = ModelEntity(mesh: mesh, materials: [material])
            guard let instances = try? MeshInstancesComponent(mesh: mesh, instances: strings) else { continue }
            entity.components.set(instances)
            bridge.addChild(entity)
        }
        reset()
    }

    func reset() {
        pick.isEnabled = false
        bridge.isEnabled = false
        previous = nil
        phase = 0
        bend = .zero
        pluck = 0
        wasHeld = false
    }

    func update(_ frame: VoiceEffectFrame) {
        let dt = Float(max(0, min(0.08, frame.time - (previous?.time ?? frame.time))))
        let delta = frame.position - (previous?.position ?? frame.position)
        previous = (frame.time, frame.position)
        // The middle of each string lags the hand. Bound the displacement
        // across tracking gaps, then let the impulse ring out after release.
        bend = bend * exp(-dt * 13) - delta
        bend *= min(1, 0.033 / max(simd_length(bend), 0.0001))
        pluck = wasHeld && !frame.held ? 1 : pluck * exp(-dt * 3)
        wasHeld = frame.held
        phase += dt * (0.92 + 0.8 * frame.energy + 2.2 * pluck)
        let span = frame.position - frame.destination
        let open = min(1, simd_length(span) / 0.14)
        pick.position = frame.position
        pick.scale = .init(repeating: 0.008 + 0.006 * frame.energy + 0.005 * pluck)
        pick.isEnabled = true
        bridge.position = frame.destination
        bridge.isEnabled = open > 0.09
        guard bridge.isEnabled else { return }
        if let strings {
            strings.replaceMutableTransforms { draw(frame, span, open, transforms: $0) }
        } else {
            draw(frame, span, open, transforms: nil)
        }
    }

    private func draw(_ frame: VoiceEffectFrame, _ span: SIMD3<Float>, _ open: Float,
                      transforms: UnsafeMutableBufferPointer<float4x4>?) {
        let width = open * (0.0011 + 0.0006 * frame.energy + 0.0008 * pluck)
        let amplitude = open * (0.004 + 0.012 * frame.energy + 0.017 * pluck)
        for index in 0..<3 {
            let lane = Float(index - 1)
            let foot = frame.right * (lane * 0.058 * open)
            let cycle = phase * (1 + lane * 0.1) + Float(index) / 3
            let pulse = cycle - floor(cycle)
            func point(_ t: Float) -> SIMD3<Float> {
                let envelope = sin(.pi * t)
                let wave = sin(2 * .pi * (cycle - t * 1.5))
                let height = open * (0.012 + lane * 0.024) + amplitude * wave
                let offset = bend + SIMD3<Float>(0, height, 0)
                return span + (foot - span) * t + offset * envelope
            }
            pegs[index].position = foot
            pegs[index].scale = .init(repeating: 0.004 * open)
            notes[index].position = point(pulse)
            let radius = (0.004 + 0.003 * frame.energy + 0.002 * pluck) * open
            notes[index].scale = .init(repeating: max(0.0001, radius * sin(.pi * pulse)))
            guard let transforms else { continue }
            var a = span
            for segment in 0..<Self.segments {
                let t = Float(segment + 1) / Float(Self.segments)
                let b = point(t)
                let length = simd_distance(a, b)
                let tangent: SIMD3<Float> = length > 0.00001 ? (b - a) / length : [0, 1, 0]
                let rotation = simd_quatf(from: [0, 1, 0], to: tangent)
                let scale = SIMD3<Float>(width, length + width * 0.5, width)
                transforms[index * Self.segments + segment] =
                    Transform(scale: scale, rotation: rotation, translation: (a + b) / 2).matrix
                a = b
            }
        }
    }
}
