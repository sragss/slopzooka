import RealityKit
import UIKit

/// One bright leader stays at the pinch. The others follow at different rates
/// so a sweep of the hand stretches the flock and a pause lets it reassemble.
@MainActor
final class VoiceFireflies {
    let root = Entity()

    private struct Firefly {
        let body: ModelEntity
        let phase: Float
        let rank: Float
        var launch: SIMD3<Float>?
    }

    private var flock = [Firefly]()
    private var start: TimeInterval?
    private var lastTime: TimeInterval?
    private var energy: Float = 0

    init(drawLeader: Bool) {
        let pearl = MeshResource.generateSphere(radius: 0.0035)
        let light = UnlitMaterial(color: UIColor(red: 1, green: 0.96, blue: 0.66, alpha: 1),
                                  applyPostProcessToneMap: false)
        let halo = Self.halo()
        let count = 18
        for index in 0..<count {
            let body = ModelEntity(mesh: pearl, materials: [light])
            if let halo { body.addChild(halo.clone(recursive: false)) }
            if drawLeader || index != 0 { root.addChild(body) }
            flock.append(Firefly(body: body, phase: Float(index) * 2.39996,
                                 rank: Float(index) / Float(count - 1)))
        }
    }

    func reset() {
        start = nil
        lastTime = nil
        energy = 0
        for index in flock.indices { flock[index].launch = nil }
    }

    func update(_ frame: VoiceEffectFrame) {
        if start == nil { start = frame.time }
        let age = Float(frame.time - (start ?? frame.time))
        let dt = Float(frame.time - (lastTime ?? frame.time))
        let snap = lastTime == nil || dt > 0.2
        lastTime = frame.time
        energy += (frame.energy - energy) * (1 - exp(-dt * 8))

        for index in flock.indices {
            let fly = flock[index]
            let phase = fly.phase
            let rank = fly.rank
            let beat = 0.5 + 0.5 * sin(age * (4 + 2 * rank) + phase)
            let pulse = 0.57 + 0.57 * beat * beat + 0.38 * energy
            var size = index == 0 ? 1.8 + 0.6 * energy : pulse
            let position: SIMD3<Float>
            if frame.held || frame.progress == 0 {
                flock[index].launch = nil
                let angle = phase + age * (1.9 - rank) + 0.35 * sin(age * 3 + phase)
                let radius = (0.025 + 0.063 * rank) * (1 - 0.45 * energy)
                let offset = SIMD3<Float>(cos(angle), 0.55 + 0.83 * sin(angle * 1.6),
                                          0.65 * sin(angle)) * radius
                let chase = snap ? 1 : 1 - exp(-dt * (21 - 15 * rank))
                let next = frame.position + frame.handRotation * offset
                position = index == 0 ? frame.position : fly.body.position + (next - fly.body.position) * chase
                if index > 0 { size *= min(1, max(0, (age - 0.36 * rank) * 6)) }
            } else {
                // Launch from the actual chase positions. The last firefly
                // reaches the live window target exactly at the send deadline.
                let origin = fly.launch ?? (snap ? frame.position : fly.body.position)
                flock[index].launch = origin
                let t = max(0, min(1, (frame.progress - rank * 0.22) / 0.78))
                let travel = t * (0.55 + 0.45 * t)
                let delta = frame.destination - origin
                let arch = min(0.12, simd_length(delta) * 0.3) * 4 * travel * (1 - travel)
                let curl = phase + travel * 4
                let fan = SIMD3<Float>(0.52 * cos(curl), 0.85 + 0.3 * sin(curl), 0.24 * sin(curl))
                position = origin + delta * travel + fan * arch
                size *= min(1, (1 - t) * 9)
            }
            fly.body.transform = Transform(scale: .init(repeating: max(0.001, size)),
                                           rotation: simd_quatf(real: 1, imag: .zero), translation: position)
        }
    }

    /// Render the falloff once and share the same mesh, material and texture.
    /// The solid cores remain visible if the optional halo can't be created.
    private static func halo() -> ModelEntity? {
        let rgb = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorSpace: rgb, colorComponents: [
                1, 0.96, 0.55, 1,    1, 0.78, 0.12, 0.9,
                1, 0.56, 0.04, 0.32, 1, 0.36, 0.02, 0
              ], locations: [0, 0.14, 0.36, 1], count: 4) else { return nil }
        let center = CGPoint(x: 32, y: 32)
        context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                   endCenter: center, endRadius: 32, options: [])
        guard let image = context.makeImage(),
              let texture = try? TextureResource(image: image, options: .init(semantic: .color)) else { return nil }
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(texture: .init(texture))
        material.blending = .transparent(opacity: 1.0)
        material.writesDepth = false
        let halo = ModelEntity(mesh: .generatePlane(width: 0.05, height: 0.05), materials: [material])
        halo.components.set(BillboardComponent())
        return halo
    }
}
