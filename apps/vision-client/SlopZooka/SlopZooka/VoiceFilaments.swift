import RealityKit
import UIKit

/// A vortex of fine light around the pinch. One dynamic mesh carries all
/// the strands, including the ones that peel away as the hand accelerates.
@MainActor
final class VoiceFilaments {
    let root = Entity()
    private let core: ModelEntity
    private let mesh: LowLevelMesh
    private static let steps = 40
    private static let spirals = 9
    private static let glints = 6
    private static let streaks = 7
    private static let strandCount = spirals + glints + streaks
    private var history = Array(repeating: SIMD3<Float>.zero, count: steps + 1)
    private var curve = Array(repeating: SIMD3<Float>.zero, count: steps + 1)
    private var last: TimeInterval?
    private var phase: Float = 0
    private var energy: Float = 0

    init?(style: VoiceEffect) {
        let colors: (UIColor, UIColor) = switch style {
        case .orb: (.cyan, .systemIndigo)
        case .comet: (.systemPurple, .systemPink)
        case .fireflies: (.systemYellow, .systemOrange)
        case .harp: (.white, .systemIndigo)
        }
        do {
            mesh = try Self.makeMesh()
            let silk = try Self.light(colors, star: false)
            let center = try Self.light(colors, star: true)
            let strands = ModelEntity(mesh: try MeshResource(from: mesh), materials: [silk])
            core = ModelEntity(mesh: .generatePlane(width: 0.086, height: 0.086), materials: [center])
            core.components.set(BillboardComponent())
            root.addChild(strands)
            root.addChild(core)
        } catch {
            AppLog("voice-filaments").error("mesh.creation.failed", error: error)
            return nil
        }
        reset()
    }

    func reset() {
        root.isEnabled = false
        last = nil
        phase = 0
        energy = 0
    }

    func update(_ frame: VoiceEffectFrame) {
        let dt = Float(max(0, frame.time - (last ?? frame.time)))
        if last == nil || dt > 0.2 {
            for i in history.indices { history[i] = frame.position }
            energy = frame.energy
        }
        last = frame.time
        energy += (frame.energy - energy) * (1 - exp(-dt * 9))
        phase += min(dt, 0.1) * (1.6 + 2 * energy + 2 * frame.progress)
        let close = min(1, (1 - frame.progress) * 5)
        let radius = (0.052 + 0.022 * energy) * close

        // Orient the open side of the spiral toward the terminal's viewer.
        let right = frame.right
        let up: SIMD3<Float> = abs(right.y) < 0.98 ? [0, 1, 0] : [0, 0, 1]
        let front = simd_normalize(simd_cross(right, up))
        let basis = float3x3(columns: (right, simd_cross(front, right), front))
        root.position = frame.position
        root.orientation = simd_quatf(basis)
        root.isEnabled = true
        core.scale = .init(repeating: (0.78 + energy * 0.6) * (0.48 + 0.52 * close))

        // A cascade of short lags stretches behind the hand, then recedes
        // on a pause. Each link is limited to 8 mm even during a fast recall.
        let lag = 0.014 / (0.014 + dt)
        history[0] = frame.position
        var distance: Float = 0
        for i in 1...Self.steps {
            let delta = history[i] - history[i - 1]
            let gap = max(simd_length(delta), 0.00001)
            let length = min(0.008, gap * lag)
            history[i] = history[i - 1] + delta * (length / gap)
            distance += length
        }
        let stretch = min(1, distance / 0.105)
        let inverse = basis.transpose
        let turn = inverse * frame.handRotation * basis
        mesh.replaceUnsafeMutableBytes(bufferIndex: 0) { bytes in
            let vertices = bytes.bindMemory(to: SIMD3<Float>.self)
            for strand in 0..<Self.strandCount {
                let group = Float(strand / 3)
                let lane = Float(strand % 3) - 1
                let seed = Float(strand) * 2.4
                let orbit = group * 2.094 + phase + lane * 0.11
                let tilt = 0.6 * sin(phase * 0.55 + group * 2)
                let trailing = strand >= Self.spirals + Self.glints
                for i in curve.indices {
                    let u = Float(i) / Float(Self.steps)
                    if strand < Self.spirals {
                        // Three bundles wind in from different depths. The
                        // lanes spread and braid together as the voice rises.
                        let wave = u * 7 + group - phase * 1.8
                        let angle = orbit + u * (4.7 + tilt) + 0.15 * lane * sin(wave)
                        let r = radius * (0.12 + 0.88 * u) * (1 + lane * 0.08 + 0.09 * sin(wave))
                        let depth = r * (0.6 * sin(angle - group) + 0.23 * cos(wave + lane))
                        curve[i] = [r * cos(angle), r * sin(angle) * (0.76 + 0.15 * tilt), depth]
                    } else if trailing {
                        let angle = seed + phase * 1.7 - 5 * u
                        let offset = SIMD3<Float>(cos(angle), sin(angle), sin(angle + seed))
                        let path = inverse * (history[i] - frame.position)
                        let spread = (0.014 + 0.005 * lane) * stretch * (1 - u)
                        curve[i] = (path + offset * spread) * close
                    } else {
                        // Short, counter-rotating glints skim the outside.
                        let angle = seed - phase * (0.9 + lane * 0.25) + u * (1.4 + tilt)
                        let r = radius * (1.03 + 0.13 * sin(seed + phase))
                        curve[i] = [r * cos(angle), r * sin(angle) * 0.85, r * tilt * sin(angle + seed)]
                    }
                    if !trailing { curve[i] = turn * curve[i] }
                }
                let width: Float = lane == 0 ? 0.011 : 0.006
                writeStrand(strand, halfWidth: width * close * (trailing ? stretch : 1), to: vertices)
            }
        }
    }

    private func writeStrand(_ strand: Int, halfWidth: Float, to vertices: UnsafeMutableBufferPointer<SIMD3<Float>>) {
        var side = SIMD3<Float>(0, 1, 0)
        for i in curve.indices {
            let delta = curve[min(i + 1, Self.steps)] - curve[max(0, i - 1)]
            let across = SIMD3<Float>(-delta.y, delta.x, 0)
            if simd_length_squared(across) > 1e-11 {
                side = simd_normalize(across) * (simd_dot(across, side) < 0 ? -1 : 1)
            }
            let u = Float(i) / Float(Self.steps)
            let edge = side * (halfWidth * sqrt(max(0, 4 * u * (1 - u))))
            let base = 2 * (strand * curve.count + i)
            vertices[base] = curve[i] - edge
            vertices[base + 1] = curve[i] + edge
        }
    }

    /// UVs and triangles never change. Each strand samples one half of the
    /// atlas, with narrow bright centers and transparent, colored edges.
    private static func makeMesh() throws -> LowLevelMesh {
        let count = strandCount * steps * 6
        let mesh = try LowLevelMesh(descriptor: .init(
            vertexCapacity: 2 * (steps + 1) * strandCount,
            vertexAttributes: [.init(semantic: .position, format: .float3, offset: 0),
                               .init(semantic: .uv0, format: .float2, layoutIndex: 1, offset: 0)],
            vertexLayouts: [.init(bufferIndex: 0, bufferStride: MemoryLayout<SIMD3<Float>>.stride),
                            .init(bufferIndex: 1, bufferStride: MemoryLayout<SIMD2<Float>>.stride)],
            indexCapacity: count, indexType: .uint16
        ))
        mesh.withUnsafeMutableBytes(bufferIndex: 1) { bytes in
            let uv = bytes.bindMemory(to: SIMD2<Float>.self)
            for strand in 0..<strandCount {
                let v: Float = strand.isMultiple(of: 2) ? 0.25 : 0.75
                for i in 0...steps {
                    let base = 2 * (strand * (steps + 1) + i)
                    let u = Float(i) / Float(steps)
                    uv[base] = [u, v - 0.24]
                    uv[base + 1] = [u, v + 0.24]
                }
            }
        }
        mesh.withUnsafeMutableIndices { bytes in
            let triangles = bytes.bindMemory(to: UInt16.self)
            for i in 0..<(strandCount * steps) {
                let base = UInt16(2 * (i + i / steps))
                for (j, offset) in [0, 1, 2, 2, 1, 3].enumerated() {
                    triangles[i * 6 + j] = base + UInt16(offset)
                }
            }
        }
        let bounds = SIMD3<Float>(repeating: 0.4)
        mesh.parts.append(.init(indexCount: count, bounds: BoundingBox(min: -bounds, max: bounds)))
        return mesh
    }

    private static func light(_ colors: (UIColor, UIColor), star: Bool) throws -> UnlitMaterial {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 128, height: 128)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            let rgb = CGColorSpaceCreateDeviceRGB()
            if star {
                let center = CGPoint(x: 64, y: 64)
                let stops = [UIColor.white, .white, colors.0, colors.1.withAlphaComponent(0.34), .clear]
                if let glow = CGGradient(colorsSpace: rgb, colors: stops.map(\.cgColor) as CFArray,
                                         locations: [0, 0.1, 0.21, 0.46, 1]) {
                    context.drawRadialGradient(glow, startCenter: center, startRadius: 0,
                                               endCenter: center, endRadius: 64, options: [])
                }
                return
            }
            for (band, hue) in [colors.0, colors.1].enumerated() {
                let dim = hue.withAlphaComponent(0.19)
                let stops = [hue.withAlphaComponent(0), dim, hue, .white, hue, dim, hue.withAlphaComponent(0)]
                let y = CGFloat(band * 64)
                if let glow = CGGradient(colorsSpace: rgb, colors: stops.map(\.cgColor) as CFArray,
                                         locations: [0, 0.3, 0.45, 0.5, 0.55, 0.7, 1]) {
                    context.drawLinearGradient(glow, start: CGPoint(x: 0, y: y),
                                               end: CGPoint(x: 0, y: y + 64), options: [])
                }
            }
            let stops = [UIColor.clear, .white, .white.withAlphaComponent(0.61), .clear]
            if let fade = CGGradient(colorsSpace: rgb, colors: stops.map(\.cgColor) as CFArray,
                                     locations: [0, 0.23, 0.62, 1]) {
                context.setBlendMode(.destinationIn)
                context.drawLinearGradient(fade, start: .zero, end: CGPoint(x: 128, y: 0), options: [])
            }
        }
        guard let cgImage = image.cgImage else { throw CocoaError(.fileReadCorruptFile) }
        let texture = try TextureResource(image: cgImage, options: .init(semantic: .color))
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(texture: .init(texture))
        material.faceCulling = .none
        material.blending = .transparent(opacity: 1.0)
        material.writesDepth = false
        return material
    }
}
