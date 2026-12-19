import RealityKit
import UIKit

/// A silk ribbon pulled by the pinch. Each link can go slack, so a small
/// gesture leaves a short curl and a sweeping gesture paints a longer line.
@MainActor
final class VoiceComet {
    let root = Entity()
    private let head = Entity()
    private let ribbon = ModelEntity()
    private let mesh: LowLevelMesh?
    private static let links = 48
    private static let spacing: Float = 0.012
    private var points = Array(repeating: SIMD3<Float>.zero, count: links + 1)
    private var side = SIMD3<Float>(0, 1, 0)
    private var start: TimeInterval?

    init(drawHead: Bool) {
        let violet = UIColor(red: 0.56, green: 0.25, blue: 1, alpha: 1)
        let pink = UIColor(red: 1, green: 0.23, blue: 0.72, alpha: 1)
        let ice = UIColor(red: 0.74, green: 0.9, blue: 1, alpha: 1)
        do {
            let surface = try Self.makeMesh()
            ribbon.model = ModelComponent(mesh: try MeshResource(from: surface), materials: [
                Self.light(violet, opacity: 0.58), Self.light(pink), Self.light(ice)
            ])
            mesh = surface
        } catch {
            AppLog("voice-comet").error("ribbon.creation.failed", error: error)
            mesh = nil
        }
        root.addChild(ribbon)
        guard drawHead else { reset(); return }
        root.addChild(head)
        addGripSparks(to: head, radius: 0.012)
        for (radius, material) in [(0.009, Self.light(.white)), (0.014, Self.light(pink, opacity: 0.52)),
                                   (0.023, Self.light(violet, opacity: 0.24))] {
            head.addChild(ModelEntity(mesh: .generateSphere(radius: Float(radius)), materials: [material]))
        }
        var sparks = ParticleEmitterComponent()
        sparks.emitterShape = .sphere
        sparks.emitterShapeSize = SIMD3(repeating: 0.014)
        sparks.speed = 0.05
        sparks.particlesInheritTransform = false
        sparks.mainEmitter.birthRate = 80
        sparks.mainEmitter.lifeSpan = 0.42
        sparks.mainEmitter.size = 0.003
        sparks.mainEmitter.blendMode = .additive
        sparks.mainEmitter.opacityCurve = .linearFadeOut
        sparks.mainEmitter.color = .evolving(start: .single(ice), end: .single(pink))
        head.components.set(sparks)
        reset()
    }

    func reset() {
        start = nil
        side = [0, 1, 0]
        head.isEnabled = false
        ribbon.isEnabled = false
    }

    func update(_ frame: VoiceEffectFrame) {
        let tip = frame.position
        if start == nil {
            start = frame.time
            for i in points.indices { points[i] = tip }
        }
        head.position = tip
        head.orientation = simd_quatf(frame.handRotation)
        head.scale = SIMD3(repeating: 0.8 + frame.energy * 0.52)
        head.isEnabled = true
        guard let mesh else { return }

        // Reel in the tail late in the flight. Re-grabbing releases the
        // constraint again without teleporting the existing curve.
        let t = frame.progress
        let spacing = Self.spacing * (1 - t * t * t)
        points[0] = tip
        var length: Float = 0
        for i in 1...Self.links {
            let delta = points[i] - points[i - 1]
            let gap = simd_length(delta)
            if gap > spacing {
                points[i] = points[i - 1] + delta * (spacing / gap)
            }
            length += min(gap, spacing)
        }
        ribbon.isEnabled = length > 0.01
        guard ribbon.isEnabled else { return }
        ribbon.position = tip
        let phase = Float(frame.time - (start ?? frame.time)) * 3.6
        mesh.replaceUnsafeMutableBytes(bufferIndex: 0) { bytes in
            let vertices = bytes.bindMemory(to: SIMD3<Float>.self)
            var axis = side
            var distance: Float = 0
            for i in points.indices {
                if i > 0 { distance += simd_distance(points[i], points[i - 1]) }
                let center = points[i] - tip
                let tangent = points[min(Self.links, i + 1)] - points[max(0, i - 1)]
                guard simd_length_squared(tangent) > 1e-10 else {
                    for j in 0..<6 { vertices[6 * i + j] = center }
                    continue
                }
                // Transport the cross-section along the stroke, even if the
                // hand draws straight up or circles back behind the head.
                let direction = simd_normalize(tangent)
                if abs(simd_dot(direction, axis)) > 0.999 {
                    axis = abs(direction.x) < 0.9 ? [1, 0, 0] : [0, 1, 0]
                }
                let normal = simd_normalize(simd_cross(direction, axis))
                axis = simd_cross(normal, direction)
                if i == 0 { side = axis }
                let angle = 22 * distance - phase
                let across = axis * cos(angle) + normal * sin(angle)
                let taper = sqrt(max(0, 1 - distance / length))
                let span = across * (taper * (0.008 + 0.006 * frame.energy))
                let edge = across * (taper * 0.0015)
                let offset = i * 6
                vertices[offset] = center - span + edge
                vertices[offset + 1] = center + span - edge
                vertices[offset + 2] = center - span - edge
                vertices[offset + 3] = center - span + edge
                vertices[offset + 4] = center + span - edge
                vertices[offset + 5] = center + span + edge
            }
        }
    }

    private static func light(_ color: UIColor, opacity: Float = 1) -> UnlitMaterial {
        var material = UnlitMaterial(color: color, applyPostProcessToneMap: false)
        material.faceCulling = .none
        if opacity < 1 { material.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
        return material
    }

    /// One static index buffer, three strips (body and two rails), six
    /// vertices per cross-section. Only the positions change each frame.
    private static func makeMesh() throws -> LowLevelMesh {
        let perStrip = links * 6
        let mesh = try LowLevelMesh(descriptor: .init(
            vertexCapacity: (links + 1) * 6,
            vertexAttributes: [.init(semantic: .position, format: .float3, offset: 0)],
            vertexLayouts: [.init(bufferIndex: 0, bufferStride: MemoryLayout<SIMD3<Float>>.stride)],
            indexCapacity: perStrip * 3, indexType: .uint16
        ))
        mesh.withUnsafeMutableIndices { bytes in
            let indices = bytes.bindMemory(to: UInt16.self)
            for strip in 0..<3 {
                for link in 0..<links {
                    let base = UInt16(link * 6 + strip * 2)
                    for (slot, vertex) in [0, 1, 6, 6, 1, 7].enumerated() {
                        indices[strip * perStrip + link * 6 + slot] = base + UInt16(vertex)
                    }
                }
            }
        }
        let extent = SIMD3<Float>(repeating: spacing * Float(links) + 0.025)
        for strip in 0..<3 {
            mesh.parts.append(.init(indexOffset: strip * perStrip * MemoryLayout<UInt16>.stride,
                                    indexCount: perStrip, materialIndex: strip,
                                    bounds: BoundingBox(min: -extent, max: extent)))
        }
        return mesh
    }
}
