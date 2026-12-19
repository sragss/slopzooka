import RealityKit
import UIKit
import simd

/// A single beam carrying the voice from the pinch to the center of the pane.
/// The line has its own length so the glow around the bars never extends it.
@MainActor
final class VoiceResonance {
    let root = Entity()
    private let pick: ModelEntity?
    private let beam = Entity()
    private let carrier: ModelEntity
    private let instances: LowLevelInstanceData?
    private var wave = VoiceWaveHistory()

    init(drawPick: Bool) {
        let pearl = UIColor(red: 0.95, green: 0.93, blue: 1, alpha: 1)
        let iris = UIColor(red: 0.57, green: 0.47, blue: 1, alpha: 1)
        let light = UnlitMaterial(color: pearl, applyPostProcessToneMap: false)
        let sphere = MeshResource.generateSphere(radius: 1)
        pick = drawPick ? ModelEntity(mesh: sphere, materials: [light]) : nil
        if let pick { root.addChild(pick) }
        carrier = ModelEntity(mesh: .generateCylinder(height: 1, radius: 1), materials: [light])
        beam.addChild(carrier)
        root.addChild(beam)
        instances = try? LowLevelInstanceData(instanceCount: VoiceWaveHistory.count + 2)
        if let instances {
            for halo in [false, true] {
                let mesh = halo ? MeshResource.generateSphere(radius: 1.65) : sphere
                var material = light
                if halo {
                    material = UnlitMaterial(color: iris, applyPostProcessToneMap: false)
                    material.blending = .transparent(opacity: .init(floatLiteral: 0.19))
                    material.writesDepth = false
                }
                guard let component = try? MeshInstancesComponent(mesh: mesh, instances: instances) else { continue }
                let entity = ModelEntity(mesh: mesh, materials: [material])
                entity.components.set(component)
                beam.addChild(entity)
            }
        }
        reset()
    }

    func reset() {
        root.isEnabled = false
        wave = VoiceWaveHistory()
    }

    func update(_ frame: VoiceEffectFrame) {
        root.isEnabled = true
        wave.advance(at: frame.time, energy: frame.held ? frame.energy : 0)
        let span = frame.destination - frame.position
        let length = simd_length(span)
        let fade = simd_smoothstep(0.025, 0.14, length)
        pick?.position = frame.position
        pick?.scale = .init(repeating: (0.009 + 0.005 * wave.level) * (1 - frame.progress))
        beam.isEnabled = fade > 0 && instances != nil
        guard beam.isEnabled, let instances else { return }

        // Bars live parallel to the window, so the endpoints stay in front of
        // the glass even when looking at the beam from a steep side angle.
        let axis = span / length
        let perpendicular = simd_cross(frame.windowNormal, axis)
        let up = simd_length_squared(perpendicular) > 0.0001
            ? simd_normalize(perpendicular) : simd_cross(frame.windowNormal, frame.right)
        let vertical = simd_quatf(from: [0, 1, 0], to: up)
        let along = simd_quatf(from: [0, 1, 0], to: axis)
        let start = min(0.045, length * 0.16)
        let end = length - min(0.009, length * 0.05)
        let step = (end - start) / Float(VoiceWaveHistory.count - 1)
        let width = min(0.00165, step * 0.32) * fade
        let peak = min(0.044, length * 0.105) * fade
        beam.position = frame.position
        let thickness = 0.00062 * fade
        carrier.transform = Transform(scale: [thickness, length, thickness], rotation: along, translation: span / 2)
        instances.replaceMutableTransforms { transforms in
            func place(_ index: Int, _ distance: Float, _ radius: Float, _ height: Float, _ rotation: simd_quatf) {
                transforms[index] = Transform(scale: [radius, height, radius], rotation: rotation,
                                              translation: axis * distance).matrix
            }
            // The leading bead reports the current peak immediately. A syllable
            // reaches the receiving bead after it crosses the whole history.
            let marker = (0.003 + 0.0035 * wave.level) * fade
            place(0, start, marker, marker, vertical)
            let received = (0.0032 + 0.004 * wave.amplitude(VoiceWaveHistory.count - 1)) * fade
            place(1, length, received, received, vertical)
            for i in 0..<VoiceWaveHistory.count {
                let level = wave.amplitude(i)
                let taper = min(1, Float(min(i + 1, VoiceWaveHistory.count - i)) / 5)
                let halfHeight = width + peak * level * (0.4 + 0.6 * level) * taper
                place(i + 2, start + step * Float(i), width, halfHeight, vertical)
            }
        }
    }
}
