import Metal
import RealityKit
import UIKit

/// Metal and RealityKit share the output buffer. When the GPU falls behind,
/// move the previous frame with the hand instead of waiting on the main actor.
@MainActor
final class VoiceKernel {
    private static let queue = MTLCreateSystemDefaultDevice()?.makeCommandQueue()
    private let pipeline: MTLComputePipelineState
    private let slots = DispatchSemaphore(value: 2)
    var device: MTLDevice { pipeline.device }

    init?(_ name: String) {
        guard let device = Self.queue?.device,
              let kernel = device.makeDefaultLibrary()?.makeFunction(name: name),
              let state = try? device.makeComputePipelineState(function: kernel) else { return nil }
        pipeline = state
    }

    func render(_ encode: (MTLCommandBuffer) -> Bool) -> Bool {
        guard slots.wait(timeout: .now()) == .success else { return false }
        guard let buffer = Self.queue?.makeCommandBuffer(), encode(buffer) else {
            slots.signal()
            return false
        }
        buffer.addCompletedHandler { [slots] _ in slots.signal() }
        buffer.commit()
        return true
    }

    func dispatch(on buffer: MTLCommandBuffer, width: Int, height: Int = 1, depth: Int = 1,
                  encode: (MTLComputeCommandEncoder) -> Void) -> Bool {
        guard let encoder = buffer.makeComputeCommandEncoder() else { return false }
        encoder.setComputePipelineState(pipeline)
        encode(encoder)
        let group = depth > 1 ? MTLSize(width: 4, height: 4, depth: 4)
            : height > 1 ? MTLSize(width: 8, height: 8, depth: 1)
            : MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1)
        encoder.dispatchThreads(.init(width: width, height: height, depth: depth), threadsPerThreadgroup: group)
        encoder.endEncoding()
        return true
    }
}

/// All sparks, motion streaks and the star at the pinch share one mesh part.
@MainActor
final class VoiceFlow {
    let root = Entity()
    private static let sparks = VoiceKernel("slzVoiceFlow")
    private static let corona = VoiceKernel("slzVoiceCorona")
    private let pipeline: VoiceKernel
    private let count: Int
    private let volume: VoiceRenderer?
    private let mesh: LowLevelMesh
    private var wake = VoiceWake()

    init?(style: VoiceEffect, volume: VoiceRenderer? = nil, palette: PlasmaPalette = .automatic) {
        guard let pipeline = volume == nil ? Self.sparks : Self.corona,
              let atlas = Self.atlas(style, volume: volume, palette: palette) else { return nil }
        self.pipeline = pipeline
        self.volume = volume
        count = switch volume {
        case .plasma: 5 * 3 * 96 + 256
        case .aurora: 288
        case .ink: 180
        default: 2048 + 2
        }
        do {
            let count = self.count
            mesh = try LowLevelMesh(descriptor: .init(
                vertexCapacity: count * 4,
                vertexAttributes: [
                    .init(semantic: .position, format: .float3, offset: 0),
                    .init(semantic: .uv0, format: .float2, offset: 16)
                ],
                vertexLayouts: [.init(bufferIndex: 0, bufferStride: 32)],
                indexCapacity: count * 6, indexType: .uint16))
            mesh.withUnsafeMutableIndices { raw in
                let indices = raw.bindMemory(to: UInt16.self)
                for i in 0..<count {
                    for (j, offset) in [0, 1, 2, 2, 1, 3].enumerated() {
                        indices[i * 6 + j] = UInt16(4 * i + offset)
                    }
                }
            }
            let extent = SIMD3<Float>(repeating: 0.65)
            mesh.parts.append(.init(indexOffset: 0, indexCount: count * 6,
                                    bounds: BoundingBox(min: -extent, max: extent)))
            var material = UnlitMaterial(applyPostProcessToneMap: false)
            material.color = .init(texture: .init(atlas))
            material.blending = .transparent(opacity: 1.0)
            material.faceCulling = .none
            material.writesDepth = false
            root.addChild(ModelEntity(mesh: try MeshResource(from: mesh), materials: [material]))
        } catch {
            AppLog("voice-flow").error("mesh.creation.failed", error: error)
            return nil
        }
        reset()
    }

    func reset() {
        root.isEnabled = false
        wake.reset()
    }

    func update(_ frame: VoiceEffectFrame) {
        let right = frame.right
        let up: SIMD3<Float> = abs(right.y) < 0.98 ? [0, 1, 0] : [0, 0, 1]
        let front = simd_normalize(simd_cross(right, up))
        let basis = float3x3(columns: (right, simd_cross(front, right), front))
        root.position = frame.position
        if pipeline.render({ encode(frame, basis: basis, buffer: $0) }) {
            root.orientation = simd_quatf(basis)
            root.isEnabled = true
        }
    }

    // The volume owns the command buffer and basis when we're drawing embers.
    func encode(_ frame: VoiceEffectFrame, basis: simd_float3x3, buffer: MTLCommandBuffer,
                source: MTLTexture? = nil, perspective: Float = 0) -> Bool {
        wake.advance(frame)
        return pipeline.dispatch(on: buffer, width: count) { encoder in
            encoder.setBuffer(mesh.replace(bufferIndex: 0, using: buffer), offset: 0, index: 0)
            withUnsafeTemporaryAllocation(of: SIMD4<Float>.self, capacity: wake.samples.count) { path in
                for (i, sample) in wake.samples.enumerated() {
                    let delta = SIMD3(sample.x, sample.y, sample.z) - frame.position
                    path[i] = SIMD4(basis.transpose * delta, sample.w)
                }
                if let address = path.baseAddress {
                    encoder.setBytes(address, length: path.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
                }
            }
            var clock = volume != nil
                ? SIMD4(frame.plasmaTime, frame.progress, frame.plasmaRadius, frame.plasmaPower)
                : SIMD4(wake.phase, frame.progress, 0, 0)
            if let volume, let source, let index = VoiceRenderer.volumes.firstIndex(of: volume) {
                var variant = UInt32(index)
                var pulse = SIMD4(frame.plasmaWaves, perspective)
                var lag = SIMD4(frame.plasmaRotation.transpose * frame.plasmaDrift, 0)
                encoder.setTexture(source, index: 0)
                encoder.setBytes(&variant, length: MemoryLayout<UInt32>.stride, index: 4)
                encoder.setBytes(&pulse, length: MemoryLayout<SIMD4<Float>>.stride, index: 5)
                encoder.setBytes(&lag, length: MemoryLayout<SIMD4<Float>>.stride, index: 6)
            }
            var rotation = volume == nil
                ? basis.transpose * frame.handRotation * basis
                : basis.transpose * frame.plasmaRotation
            encoder.setBytes(&rotation, length: MemoryLayout<simd_float3x3>.stride, index: 3)
            encoder.setBytes(&clock, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        }
    }

    /// Five padded cells. Saturated translucent edges keep a visible silhouette
    /// against passthrough. Only the narrow highlights approach pure white.
    private static func atlas(_ style: VoiceEffect, volume: VoiceRenderer?,
                              palette: PlasmaPalette) -> TextureResource? {
        var colors: (SIMD3<Float>, SIMD3<Float>) = switch style {
        case .orb: ([0.31, 0.12, 1], [0.01, 0.91, 1])
        case .comet: ([0.5, 0.09, 1], [1, 0.24, 0.76])
        case .fireflies: ([1, 0.22, 0.01], [1, 0.85, 0.16])
        case .harp: ([0.36, 0.24, 0.94], [0.94, 0.91, 1])
        }
        if volume == .plasma {
            switch palette {
            case .automatic: break
            case .solar: colors = ([1, 0.14, 0.05], [1, 0.79, 0.29])
            case .glacier: colors = ([0.17, 0.32, 1], [0.49, 0.97, 1])
            case .orchid: colors = ([0.78, 0.05, 1], [1, 0.43, 0.59])
            case .jade: colors = ([0.03, 0.78, 0.68], [0.79, 1, 0.47])
            }
        }
        if volume == .aurora { colors = ([0.96, 0.42, 1], [0.37, 1, 0.83]) }
        if volume == .ink { colors = ([1, 0.26, 0.05], [1, 0.78, 0.32]) }
        let side = 64
        var bytes = [UInt8]()
        bytes.reserveCapacity(5 * side * side * 4)
        for y in 0..<side {
            let v = (Float(y) + 0.5) / Float(side) * 2 - 1
            for x in 0..<(5 * side) {
                let u = (Float(x % side) + 0.5) / Float(side) * 2 - 1
                let tile = x / side
                let r2 = u*u + v*v
                let edge = min(1, max(0, 4 - 5*r2))
                let star = exp(-36 * min(abs(u), abs(v))) * exp(-2 * sqrt(r2))
                let core = exp(-17 * r2)
                let hot = tile == 3 ? min(1, 1.24 * exp(-32*r2) + 0.28 * star) : (tile == 2 ? core : 0.0)
                let color = tile == 0 ? colors.0 : colors.1
                let rgb = color + (SIMD3<Float>(repeating: 1) - color) * hot
                let alpha: Float = switch tile {
                case 0 where volume == .ink, 1 where volume == .ink:
                    min(1, max(0, 2.5 - 6 * (abs(u + 0.21*v) + abs(v))))
                case 3: min(1, 1.22 * exp(-26*r2) + 0.28 * exp(-5*r2) + 0.44 * star)
                case 4: 0.32 * exp(-4*r2)
                default: min(1, (core + 0.24 * exp(-4*r2)) * (tile == 0 ? 0.9 : 1))
                }
                for c in [rgb.x, rgb.y, rgb.z, alpha * edge] { bytes.append(UInt8(clamping: Int(255*c))) }
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: side * 5, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: side * 20, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return try? TextureResource(image: image, options: .init(semantic: .color))
    }
}
