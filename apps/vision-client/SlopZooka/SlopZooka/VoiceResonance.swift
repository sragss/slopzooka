import RealityKit
import UIKit
import simd

/// The three strands share two instanced draws. Their light pulses are
/// measurements from the mic, delayed by distance from the pinch.
@MainActor
final class VoiceResonance {
    let root = Entity()
    private let pick: ModelEntity?
    private let bridge = Entity()
    private let receiver: ModelEntity
    private let strings: LowLevelInstanceData?
    private var motion = VoiceStrings()

    init(drawPick: Bool) {
        let pearl = UIColor(red: 0.95, green: 0.93, blue: 1, alpha: 1)
        let iris = UIColor(red: 0.57, green: 0.47, blue: 1, alpha: 1)
        let light = UnlitMaterial(color: pearl, applyPostProcessToneMap: false)
        let sphere = MeshResource.generateSphere(radius: 1)
        pick = drawPick ? ModelEntity(mesh: sphere, materials: [light]) : nil
        receiver = ModelEntity(mesh: sphere, materials: [light])
        if let pick {
            root.addChild(pick)
            addGripSparks(to: pick, radius: 1)
        }
        root.addChild(bridge)
        bridge.addChild(receiver)
        strings = try? LowLevelInstanceData(instanceCount: 3 * (VoiceWaveHistory.count - 1))
        if let strings {
            for halo in [false, true] {
                let mesh = MeshResource.generateCylinder(height: 1, radius: halo ? 3.2 : 1)
                var material = light
                if halo {
                    material = UnlitMaterial(color: iris, applyPostProcessToneMap: false)
                    material.blending = .transparent(opacity: .init(floatLiteral: 0.15))
                    material.writesDepth = false
                }
                guard let component = try? MeshInstancesComponent(mesh: mesh, instances: strings) else { continue }
                let entity = ModelEntity(mesh: mesh, materials: [material])
                entity.components.set(component)
                bridge.addChild(entity)
            }
        }
        reset()
    }

    func reset() {
        root.isEnabled = false
        motion = VoiceStrings()
    }

    func update(_ frame: VoiceEffectFrame) {
        root.isEnabled = true
        motion.advance(frame)
        let length = simd_distance(frame.destination, frame.position)
        let open = simd_smoothstep(0.025, 0.14, length)
        pick?.position = frame.position
        pick?.orientation = simd_quatf(frame.handRotation)
        pick?.scale = .init(repeating: (0.009 + 0.005 * motion.wave.level) * (1 - frame.progress))
        bridge.isEnabled = open > 0
        guard bridge.isEnabled else { return }
        bridge.position = frame.position
        receiver.position = frame.destination - frame.position
        let segments = VoiceWaveHistory.count - 1
        receiver.scale = .init(repeating: (0.0035 + 0.004 * motion.wave.amplitude(segments)) * open)
        strings?.replaceMutableTransforms { transforms in
            for strand in 0..<3 {
                var a = SIMD3<Float>.zero
                for i in 1...segments {
                    let b = motion.point(frame, lane: Float(strand - 1), index: i, open: open) - frame.position
                    let span = b - a
                    let distance = simd_length(span)
                    let axis = distance > 0.00001 ? span / distance : SIMD3<Float>(0, 1, 0)
                    let energy = motion.wave.amplitude(i - 1)
                    let radius = open * ((strand == 1 ? 0.00092 : 0.00065) + 0.00125 * energy * energy + 0.0005 * motion.pluck)
                    transforms[strand * segments + i - 1] = Transform(
                        scale: [radius, distance + radius * 0.45, radius],
                        rotation: simd_quatf(from: [0, 1, 0], to: axis), translation: (a + b) / 2).matrix
                    a = b
                }
            }
        }
    }
}
