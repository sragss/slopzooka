import Metal
import RealityKit
import UIKit

/// Both eyes see the same stack of translucent gas at different angles.
/// The planes face the viewer while the sampled field stays in object space.
@MainActor
final class VoicePlasma {
    let root = Entity()
    private let width: Int
    private let height: Int
    private static let pipeline = VoiceKernel("slzVoicePlasma")
    private static let sources = VoiceKernel("slzVoiceSources")
    private static let lighting = VoiceKernel("slzVoiceLighting")
    private static let streams = VoiceKernel("slzVoiceStreams")
    private static let filter = VoiceKernel("slzVoiceFilter")
    private let flux: MTLBuffer?
    private let transfer: SolarStream?
    var transferring: Bool { root.isEnabled && transfer?.transferring == true }
    private(set) var renderedPull: Float = 0
    private let gas: ModelEntity
    private let embers: VoiceFlow?
    private let source: MTLTexture
    private let incident: MTLTexture
    private static let standard = try? makeSlices(.standard)
    private static let stellar = try? makeSlices(.stellar)
    private let texture: LowLevelTexture
    private let variant: Float
    private let solarLook: SolarLook
    let eclipsePalette: EclipsePalette
    private let spill: Entity?
    private let footlight: EclipseFootlight?
    private let fingers: EclipseFingertips?
    private let reflection: EclipseGlass?
    weak var landing: VoiceLandingSurface?
    var window = matrix_identity_float4x4
    private let colors: (cool: SIMD4<Float>, hot: SIMD4<Float>)

    init?(style: VoiceEffect, settings: VoiceParticleSettings) {
        let renderer = settings.renderer, shape = settings.shape, palette = settings.palette
        guard let index = VoiceRenderer.volumes.firstIndex(of: renderer) else { return nil }
        let solar = settings.isSolarStar
        solarLook = settings.activeSolarLook ?? .classic
        eclipsePalette = solarLook == .eclipse ? settings.eclipsePalette : .gold
        variant = Float(index)
        let atlas: PlasmaAtlas = renderer == .plasma ? .stellar : .standard
        // The same normalized slice mesh can carry a denser atmosphere.
        width = solarLook == .classic ? atlas.width : atlas.columns * 320
        height = solarLook == .classic ? atlas.height : atlas.rows * 320
        let levels = solarLook != .classic && Self.filter != nil ? 3 : 1
        let descriptor = LowLevelTexture.Descriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapLevelCount: levels,
            textureUsage: [.shaderRead, .shaderWrite])
        guard let pipeline = Self.pipeline, Self.sources != nil, Self.lighting != nil,
              let source = Self.grid(device: pipeline.device, size: 64, levels: 4),
              let incident = Self.grid(device: pipeline.device, size: 48, levels: 1),
              let slices = atlas == .stellar ? Self.stellar : Self.standard,
              let texture = try? LowLevelTexture(descriptor: descriptor),
              let resource = try? TextureResource(from: texture) else { return nil }
        self.source = source
        self.incident = incident
        self.texture = texture
        if renderer == .plasma {
            guard Self.streams != nil,
                  let flux = pipeline.device.makeBuffer(
                    length: width * height * MemoryLayout<UInt32>.stride,
                    options: .storageModePrivate) else { return nil }
            self.flux = flux
        } else {
            flux = nil
        }
        let tints: (SIMD3<Float>, SIMD3<Float>) = switch style {
        case .orb: ([0.19, 0.025, 1], [0.01, 0.85, 1])
        case .comet: ([0.39, 0.015, 1], [1, 0.075, 0.46])
        case .fireflies: ([1, 0.085, 0.004], [1, 0.72, 0.045])
        case .harp: ([0.002, 0.29, 0.78], [0.03, 1, 0.53])
        }
        // The fourth components carry the field and transfer function.
        colors = (SIMD4(tints.0, Float(PlasmaShape.allCases.firstIndex(of: shape) ?? 0)),
                  SIMD4(tints.1, Float(PlasmaPalette.allCases.firstIndex(of: palette) ?? 0)))
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: .white, texture: .init(resource))
        material.blending = .transparent(opacity: 1.0)
        material.writesDepth = false
        gas = ModelEntity(mesh: slices, materials: [material])
        root.addChild(gas)
        // Solar flares are deposited directly in the volume. A second
        // mesh of unrelated arcs would obscure their launch and return.
        let meshCorona = renderer != .plasma || (shape == .star && palette != .solar)
        embers = meshCorona ? VoiceFlow(style: style, volume: renderer, palette: palette) : nil
        if let embers { root.addChild(embers.root) }
        if solar {
            guard let transfer = SolarStream(look: solarLook.shaderIndex, palette: eclipsePalette.shaderIndex) else { return nil }
            self.transfer = transfer
            root.addChild(transfer.root)
        } else {
            transfer = nil
        }
        spill = solar ? Self.makeSpill(solarLook, palette: eclipsePalette) : nil
        footlight = solarLook == .eclipse && spill != nil ? EclipseFootlight() : nil
        if let footlight { spill?.addChild(footlight.lamp) }
        fingers = solarLook == .eclipse ? EclipseFingertips(palette: eclipsePalette) : nil
        if let fingers { root.addChild(fingers.model) }
        reflection = solarLook == .eclipse ? EclipseGlass() : nil
        if let spill { root.addChild(spill) }
        reset()
    }

    // Short-range emitter on the moving core. RealityKit handles physical
    // surfaces, without any camera textures or scene mesh readback.
    private static func makeSpill(_ look: SolarLook, palette: EclipsePalette) -> Entity? {
        #if compiler(>=6.4) && os(visionOS)
        if #available(visionOS 27, *), look != .classic {
            let light = Entity()
            let rgb = palette.colors.rim / 255
            let tint: UIColor = switch look {
            case .magnetar: .init(red: 0.38, green: 0.76, blue: 1, alpha: 1)
            case .eclipse: .init(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
            default: .init(red: 1, green: 0.47, blue: 0.16, alpha: 1)
            }
            light.components.set(PointLightComponent(cgColor: tint.cgColor, intensity: 0,
                                                    attenuationRadius: look == .eclipse ? 0.65 : 0.38))
            light.components.set(PointLightComponent.SurroundingsLight())
            return light
        }
        #endif
        return nil
    }

    private var lightingEnabled: Bool {
        let thermal = ProcessInfo.processInfo.thermalState
        return thermal == .nominal || thermal == .fair
    }

    private func illuminate(_ frame: VoiceEffectFrame, buffer: MTLCommandBuffer) {
        guard let spill else { return }
        let p = frame.solarPull
        let eclipse = solarLook == .eclipse
        let fade = eclipse ? simd_smoothstep(0.52, 0.94, p) : simd_smoothstep(0.23, 0.82, p)
        let weight = frame.solarBirth.z * frame.solarBirth.w * (1 - fade)
        spill.isEnabled = lightingEnabled && weight > 0.02
        guard spill.isEnabled, var light = spill.components[PointLightComponent.self] else { return }
        var gain: Float = 1
        if eclipse {
            // Move the light source into the stream as the core empties.
            spill.position = frame.plasmaBasis.transpose * frame.solarOutflow
            let charge = simd_smoothstep(0, 0.075, p) * (1 - simd_smoothstep(0.075, 0.123, p))
            let flash = simd_smoothstep(0.065, 0.10, p) * (1 - simd_smoothstep(0.10, 0.17, p))
            gain = 0.65 - 0.23 * charge + 0.76 * flash
        }
        light.intensity = weight * weight * gain * (7 + 14 * frame.plasmaPower)
        spill.components.set(light)
        footlight?.update(frame, source: source, intensity: light.intensity,
                          palette: eclipsePalette.shaderIndex, buffer: buffer)
    }

    func reset() {
        root.isEnabled = false
        transfer?.root.isEnabled = false
        fingers?.model.isEnabled = false
        reflection?.reset()
        embers?.reset()
    }

    func update(_ frame: VoiceEffectFrame) {
        let contact = fingers != nil && lightingEnabled ? frame.eclipseGrip?.parameters(frame) : nil
        // A skipped volume frame must never leave floating finger shapes
        // behind after lift, a lost joint, or a thermal shutdown.
        if contact == nil { fingers?.model.isEnabled = false }
        // Limit the intra-slab correction to two radii from the eye.
        let perspective = frame.plasmaDistance.map { min(0.5, frame.plasmaRadius / $0) } ?? 0
        let twist = transfer == nil ? frame.progress : frame.solarPull
        let clock = SIMD4<Float>(frame.plasmaTime, frame.plasmaPower, twist, perspective)
        root.position = frame.position

        let objectFromEye = frame.plasmaRotation.transpose * frame.plasmaBasis
        let basis = objectFromEye.columns
        let lag = frame.plasmaRotation.transpose * frame.plasmaDrift
        let waves = frame.plasmaWaves
        // Deform in the same object space as the star, even in a lab orbit.
        let delta = frame.plasmaRotation.transpose * frame.solarTangent
        let axis = simd_length_squared(delta) > 0.000001 ? simd_normalize(delta) : SIMD3<Float>(0, 0, -1)
        let pull = SIMD4(axis, frame.solarPull)
        var heat = SIMD4<Float>.zero
        if let trail = frame.solarTrail, trail.impact > 0, let direction = trail.points.last,
           simd_length_squared(direction) > 0.000001 {
            heat = SIMD4(frame.plasmaRotation.transpose * simd_normalize(direction), trail.impact)
        }
        let stretch = SIMD4(frame.plasmaRotation.transpose * frame.solarAxis, frame.solarStretch.w)
        var parameters = (clock, colors.cool, colors.hot,
                          SIMD4(basis.0, lag.x), SIMD4(basis.1, lag.y), SIMD4(basis.2, lag.z),
                          SIMD4(variant, waves.x, waves.y, waves.z), frame.plasmaFlares, pull, frame.solarBirth, heat, stretch,
                          SIMD4<Float>(solarLook.shaderIndex, eclipsePalette.shaderIndex, 0, 0))
        let size = MemoryLayout.size(ofValue: parameters)
        // A busy GPU can skip a frame. Keep the previous atlas and its plane
        // orientation together, even while the pinch continues to move.
        guard let pipeline = Self.pipeline, let sources = Self.sources, let lighting = Self.lighting,
              pipeline.render({ buffer in
            let filled = sources.dispatch(on: buffer, width: source.width, height: source.height,
                                          depth: source.depth) { encoder in
                encoder.setTexture(source, index: 0)
                encoder.setBytes(&parameters, length: size, index: 0)
            }
            guard filled, let blit = buffer.makeBlitCommandEncoder() else { return false }
            blit.generateMipmaps(for: source)
            blit.endEncoding()
            let lit = lighting.dispatch(on: buffer, width: incident.width, height: incident.height,
                                        depth: incident.depth) { encoder in
                encoder.setTexture(source, index: 0)
                encoder.setTexture(incident, index: 1)
                encoder.setBytes(&parameters, length: size, index: 0)
            }
            guard lit else { return false }
            if let flux {
                guard let streams = Self.streams, let clear = buffer.makeBlitCommandEncoder() else { return false }
                clear.fill(buffer: flux, range: 0..<flux.length, value: 0)
                clear.endEncoding()
                var extent = SIMD2(UInt32(width), UInt32(height))
                // Gathering wisps share the star's depth layers, so the forming
                // photosphere occludes strands that pass behind it.
                let corona = solarLook == .classic ? 0 : 32_768
                let count = (frame.solarBirth.y < 1 ? 131_072 : 65_536) + corona
                let emitted = streams.dispatch(on: buffer, width: count) { encoder in
                    encoder.setBytes(&parameters, length: size, index: 0)
                    encoder.setBuffer(flux, offset: 0, index: 1)
                    encoder.setBytes(&extent, length: MemoryLayout.size(ofValue: extent), index: 2)
                    encoder.setTexture(source, index: 0)
                }
                guard emitted else { return false }
            }
            if let embers, !embers.encode(frame, basis: frame.plasmaBasis, buffer: buffer,
                                         source: source, perspective: perspective) { return false }
            let output = texture.replace(using: buffer)
            let drawn = pipeline.dispatch(on: buffer, width: width, height: height) { encoder in
                if let flux {
                    encoder.setBuffer(flux, offset: 0, index: 1)
                } else {
                    // Aurora and Ink share the kernel but never sample this buffer.
                    var unused: UInt32 = 0
                    encoder.setBytes(&unused, length: MemoryLayout<UInt32>.stride, index: 1)
                }
                encoder.setTexture(output, index: 0)
                encoder.setTexture(incident, index: 1)
                encoder.setBytes(&parameters, length: size, index: 0)
            }
            guard drawn else { return false }
            for mip in 1..<output.mipmapLevelCount {
                var level = UInt32(mip)
                guard let filter = Self.filter,
                      filter.dispatch(on: buffer, width: width >> mip, height: height >> mip, encode: { encoder in
                          encoder.setTexture(output, index: 0)
                          encoder.setBytes(&level, length: MemoryLayout<UInt32>.stride, index: 0)
                      }) else { return false }
            }
            // The core has consumed its particle buffer. The transfer can now
            // reuse that storage without allocating a second light buffer.
            if let transfer, let flux {
                var stream: MTLTexture?
                guard transfer.encode(frame, buffer: buffer, flux: flux, output: &stream) else { return false }
                reflection?.encode(frame, surface: landing, window: window, palette: eclipsePalette.shaderIndex, core: output,
                                   trail: stream, stream: transfer.root.transform, buffer: buffer)
            }
            illuminate(frame, buffer: buffer)
            if let contact { fingers?.encode(contact, lighting: incident, objectFromEye: objectFromEye, buffer: buffer) }
            return true
        }) else { return }
        renderedPull = frame.solarPull
        root.orientation = simd_quatf(frame.plasmaBasis)
        gas.scale = SIMD3(repeating: 2 * frame.plasmaRadius)
        embers?.root.isEnabled = true
        root.isEnabled = true
    }

    // The two grids stay private to one queue. Only the finished atlas and
    // mesh cross over to RealityKit, so the grids can be reused each frame.
    private static func grid(device: MTLDevice, size: Int, levels: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.mipmapLevelCount = levels
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        return device.makeTexture(descriptor: descriptor)
    }

    private struct Vertex {
        let position: SIMD3<Float>
        let uv: SIMD2<Float>
    }

    /// One draw, ordered from the far side of the sphere toward the viewer.
    fileprivate static func makeSlices(_ atlas: PlasmaAtlas) throws -> MeshResource {
        let indices = atlas.indices
        let mesh = try LowLevelMesh(descriptor: .init(
            vertexCapacity: atlas.count * atlas.verticesPerSlice,
            vertexAttributes: [
                .init(semantic: .position, format: .float3, offset: 0),
                .init(semantic: .uv0, format: .float2, offset: MemoryLayout<SIMD3<Float>>.stride)
            ],
            vertexLayouts: [.init(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)],
            indexCapacity: indices.count, indexType: .uint16))
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let vertices = raw.bindMemory(to: Vertex.self)
            let side = atlas.divisions + 1
            for slice in 0..<atlas.count {
                for y in 0..<side {
                    for x in 0..<side {
                        let sample = atlas.vertex(slice: slice, x: x, y: y)
                        let index = slice * atlas.verticesPerSlice + y * side + x
                        vertices[index] = Vertex(position: sample.position, uv: sample.uv)
                    }
                }
            }
        }
        mesh.withUnsafeMutableIndices { raw in
            _ = raw.bindMemory(to: UInt16.self).update(from: indices)
        }
        let extent = SIMD3<Float>(repeating: 0.5)
        mesh.parts.append(.init(indexCount: indices.count, bounds: BoundingBox(min: -extent, max: extent)))
        return try MeshResource(from: mesh)
    }
}

/// Soft, depth-tested spill over the two tracked digits. The OS continues
/// compositing the user's hands. Only the light is drawn here.
@MainActor
private final class EclipseFingertips {
    private static let pipeline = VoiceKernel("slzVoiceFingertips")
    // Match the cross-sections in slzVoiceFingertips.
    private static let rings = 22
    private static let sides = 24
    private let mesh: LowLevelMesh
    let model: ModelEntity

    init?(palette: EclipsePalette) {
        let rings = Self.rings, sides = Self.sides
        let indices = 2 * (rings - 1) * sides * 6
        guard Self.pipeline != nil, let ramp = Self.ramp(palette),
              let mesh = try? LowLevelMesh(descriptor: .init(
                vertexCapacity: 2 * rings * sides,
                vertexAttributes: [
                    .init(semantic: .position, format: .float3, offset: 0),
                    .init(semantic: .uv0, format: .float2, offset: 16)
                ],
                vertexLayouts: [.init(bufferIndex: 0, bufferStride: 32)],
                indexCapacity: indices, indexType: .uint16)) else { return nil }
        self.mesh = mesh
        mesh.withUnsafeMutableIndices { raw in
            let values = raw.bindMemory(to: UInt16.self)
            var cursor = 0
            for digit in 0..<2 {
                for ring in 0..<(rings - 1) {
                    let row = (digit * rings + ring) * sides
                    for i in 0..<sides {
                        let a = row + i, b = row + (i + 1) % sides
                        for index in [a, b, a + sides, a + sides, b, b + sides] {
                            values[cursor] = UInt16(index)
                            cursor += 1
                        }
                    }
                }
            }
        }
        let extent = SIMD3<Float>(repeating: 0.31)
        mesh.parts.append(.init(indexCount: indices, bounds: .init(min: -extent, max: extent)))
        guard let resource = try? MeshResource(from: mesh) else { return nil }
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        // Repeating this ramp blends gold into the transparent edge of the fingers.
        let sampler = MTLSamplerDescriptor()
        sampler.sAddressMode = .clampToEdge
        sampler.tAddressMode = .clampToEdge
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        material.color = .init(tint: .white, texture: .init(ramp, sampler: .init(sampler)))
        material.blending = .transparent(opacity: 1.0)
        material.writesDepth = false
        model = ModelEntity(mesh: resource, materials: [material])
        model.isEnabled = false
    }

    func encode(_ params: [SIMD4<Float>], lighting: MTLTexture, objectFromEye: simd_float3x3, buffer: MTLCommandBuffer) {
        var rotation = objectFromEye
        model.isEnabled = Self.pipeline?.dispatch(on: buffer, width: 2 * Self.rings * Self.sides) { encoder in
            encoder.setBuffer(mesh.replace(bufferIndex: 0, using: buffer), offset: 0, index: 0)
            params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.setBytes(&rotation, length: MemoryLayout<simd_float3x3>.stride, index: 2)
            encoder.setTexture(lighting, index: 0)
        } == true
    }

    // A single strip from transparent shadow to translucent light. No mips
    // across the ramp, as a steep gradient must still reach zero opacity.
    private static func ramp(_ palette: EclipsePalette) -> TextureResource? {
        let bytes = palette.fingertipRamp
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: 256, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: 1024, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return try? TextureResource(image: image, options: .init(semantic: .color, mipmapsMode: .none))
    }
}

/// Let light escaping from the underside of the star break up the smooth
/// point light on a nearby desk. Gravity is fixed in the immersive space.
@MainActor
private final class EclipseFootlight {
    let lamp = Entity()
    private static let pipeline = VoiceKernel("slzVoiceFootlight")
    private static let side = 128
    private let texture: LowLevelTexture

    init?() {
        #if compiler(>=6.4) && os(visionOS)
        guard #available(visionOS 27, *), Self.pipeline != nil,
              let map = try? LowLevelTexture(descriptor: .init(
                pixelFormat: .rgba16Float, width: Self.side, height: Self.side,
                textureUsage: [.shaderRead, .shaderWrite])),
              let resource = try? TextureResource(from: map) else { return nil }
        texture = map
        // Install as plain components. The implicit animation overload for
        // ProjectiveTexture in the 27.2 SDK is missing on the 27.0 runtime.
        lamp.components.set([
            SpotLightComponent(color: .white, intensity: 0, innerAngleInDegrees: 38,
                               outerAngleInDegrees: 51, attenuationRadius: 0.8),
            SpotLightComponent.ProjectiveTexture(texture: resource),
            SpotLightComponent.SurroundingsLight()
        ])
        #else
        return nil
        #endif
    }

    func update(_ frame: VoiceEffectFrame, source: MTLTexture, intensity: Float,
                palette: Float, buffer: MTLCommandBuffer) {
        let axes = frame.plasmaRotation.transpose.columns
        var projection = simd_float4x3(columns: (axes.0, axes.1, axes.2, [palette, 0, 0]))
        guard let pipeline = Self.pipeline, var light = lamp.components[SpotLightComponent.self],
              pipeline.dispatch(on: buffer, width: Self.side, height: Self.side, encode: { encoder in
                  encoder.setTexture(source, index: 0)
                  encoder.setTexture(texture.replace(using: buffer), index: 1)
                  encoder.setBytes(&projection, length: MemoryLayout<simd_float4x3>.stride, index: 0)
              }) else { lamp.isEnabled = false; return }
        lamp.orientation = simd_quatf(frame.plasmaBasis).inverse * simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        light.intensity = 0.32 * intensity
        lamp.components.set(light)
        lamp.isEnabled = true
    }
}

/// Both flows deposit into one volume. Fit it in meters first, then encode
/// each field in its own natural units. The wake can stay wide as the star
/// shrinks and the forward stream narrows down to the terminal.
private struct SolarStreamVolume {
    let transfer: [SIMD4<Float>]?
    let wake: [SIMD4<Float>]?
    let size: SIMD3<Float>
    let center: SIMD3<Float>
    let rotation: simd_quatf

    init?(_ frame: VoiceEffectFrame, look: Float, palette: Float) {
        let pull = frame.solarPull
        let eye = frame.plasmaBasis.transpose
        let delta = eye * (frame.destination - frame.position)
        let distance = simd_length(delta)
        let radius = frame.plasmaRadius
        guard radius.isFinite, radius > 0, pull < 1 else { return nil }
        let sending = pull > 0.05 && distance.isFinite && distance >= 0.001
        let trail = frame.solarTrail
        let radial = hypot(delta.x, delta.y)
        let y: SIMD3<Float>
        if sending {
            // Aim the long dimension at the projected terminal.
            y = radial > 0.000001 ? [delta.x / radial, delta.y / radial, 0] : [0, 1, 0]
        } else if let trail {
            // During a hold use the principal axis of the projected stroke.
            var moment = SIMD2<Float>.zero
            for point in trail.points {
                let p = eye * point
                moment += SIMD2(p.x*p.x - p.y*p.y, 2*p.x*p.y)
            }
            let angle = 0.5 * atan2(moment.y, moment.x)
            y = [cos(angle), sin(angle), 0]
        } else {
            return nil
        }
        let x = SIMD3(y.y, -y.x, 0)
        let roll = float3x3(columns: (x, y, [0, 0, 1]))
        let basis = roll.transpose * eye
        let margin = min(radius * 1.05, distance * 0.46)
        let chord = SIMD3<Float>(0, radial, delta.z)
        let bow = basis * frame.solarBow
        var lo = SIMD3<Float>.zero
        var hi = lo
        if sending {
            // Each component peaks at an endpoint or where the derivative
            // of u*chord + 4u(1-u)*bow vanishes.
            lo = simd_min(.zero, chord) - margin
            hi = simd_max(.zero, chord) + margin
            for i in 0..<3 where abs(bow[i]) > 0.000001 {
                let u = 0.5 + chord[i] / (8 * bow[i])
                if u > 0 && u < 1 {
                    let peak = u * chord[i] + 4 * u * (1 - u) * bow[i]
                    lo[i] = min(lo[i], peak - margin)
                    hi[i] = max(hi[i], peak + margin)
                }
            }
        }

        var data = [SIMD4<Float>]()
        let unit = frame.solarRadius * frame.solarBirth.w
        if let trail, trail.points.count == 20, unit > 0.001 {
            let core = frame.solarBirth.z * frame.solarBirth.w
            let strength = trail.strength * simd_smoothstep(0.08, 0.31, core)
            var length: Float = 0
            var previous = trail.points[0]
            data.reserveCapacity(27)
            data.append([frame.plasmaTime, frame.plasmaPower, strength, trail.returning])
            data.append(.zero)
            data.append(.zero)
            for i in 0..<3 { data.append(SIMD4(basis[i], 0)) }
            data[3].w = pull
            data[4].w = look
            data[5].w = palette
            for point in trail.points {
                length += simd_distance(point, previous)
                previous = point
                let p = basis * point
                lo = simd_min(lo, p - 0.88 * unit)
                hi = simd_max(hi, p + 0.88 * unit)
                data.append(SIMD4(p / unit, 0))
            }
            data.append(SIMD4(basis * frame.solarAxis, frame.solarStretch.w))
            guard length.isFinite else { return nil }
            if length > 0.001 && strength > 0 {
                data[1] = SIMD4((hi - lo) / unit, (frame.plasmaDistance ?? 0) / unit)
                data[2] = SIMD4((lo + hi) * (0.5 / unit), length / unit)
                wake = data
            } else {
                wake = nil
            }
        } else {
            wake = nil
        }
        let midpoint = (hi + lo) * 0.5
        size = hi - lo
        center = roll * midpoint
        rotation = simd_quatf(roll)
        if sending {
            // Resolve terminal right in the transverse plane to keep the
            // helix fixed in the room as the observer moves.
            let w = simd_cross(x, delta / distance)
            func transverse(_ v: SIMD3<Float>) -> SIMD2<Float> {
                SIMD2(simd_dot(x, v), simd_dot(w, v))
            }
            var right = transverse(eye * frame.right)
            if simd_length_squared(right) < 0.000001 { right = transverse(eye * [0, 1, 0]) }
            let phase: SIMD2<Float> = simd_length_squared(right) > 0.000001 ? simd_normalize(right) : [1, 0]
            transfer = [
                SIMD4(pull, frame.plasmaTime, radius, frame.plasmaPower),
                SIMD4(radial, delta.z, margin, frame.plasmaDistance ?? 0),
                SIMD4(phase.x, phase.y, 0, 0),
                SIMD4(bow / margin, frame.solarThrow),
                SIMD4(size / margin, look), SIMD4(midpoint / margin, palette)
            ]
        } else {
            transfer = nil
            if wake == nil { return nil }
        }
    }
}

@MainActor
private final class SolarStream {
    let root = Entity()
    private(set) var transferring = false
    private static let pipeline = VoiceKernel("slzVoiceTransfer")
    private static let siphon = VoiceKernel("slzVoiceSiphon")
    private static let peel = VoiceKernel("slzVoicePeel")
    private static let wake = VoiceKernel("slzVoiceWake")
    private static let slices = try? VoicePlasma.makeSlices(.transfer)
    private static let width = PlasmaAtlas.transfer.width
    private static let height = PlasmaAtlas.transfer.height
    private let texture: LowLevelTexture
    private let look: Float
    private let palette: Float

    init?(look: Float, palette: Float) {
        self.look = look
        self.palette = palette
        let descriptor = LowLevelTexture.Descriptor(
            pixelFormat: .rgba16Float, width: Self.width, height: Self.height,
            textureUsage: [.shaderRead, .shaderWrite])
        guard Self.pipeline != nil, Self.siphon != nil, Self.peel != nil, Self.wake != nil,
              let slices = Self.slices,
              let texture = try? LowLevelTexture(descriptor: descriptor),
              let resource = try? TextureResource(from: texture) else { return nil }
        self.texture = texture
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: .white, texture: .init(resource))
        material.blending = .transparent(opacity: 1.0)
        material.writesDepth = false
        root.addChild(ModelEntity(mesh: slices, materials: [material]))
        root.isEnabled = false
    }

    func encode(_ frame: VoiceEffectFrame, buffer: MTLCommandBuffer, flux: MTLBuffer,
                output: inout MTLTexture?) -> Bool {
        guard let volume = SolarStreamVolume(frame, look: look, palette: palette) else {
            transferring = false
            root.isEnabled = false
            return true
        }
        func bind(_ encoder: MTLComputeCommandEncoder, _ params: [SIMD4<Float>]) {
            params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setBuffer(flux, offset: 0, index: 1)
        }
        let bytes = Self.width * Self.height * MemoryLayout<UInt32>.stride
        guard bytes <= flux.length, let clear = buffer.makeBlitCommandEncoder() else { return false }
        clear.fill(buffer: flux, range: 0..<bytes, value: 0)
        clear.endEncoding()
        var extent = SIMD2(UInt32(Self.width), UInt32(Self.height))
        func emit(_ kernel: VoiceKernel?, _ params: [SIMD4<Float>]) -> Bool {
            guard let kernel else { return false }
            return kernel.dispatch(on: buffer, width: 49_152) { encoder in
                bind(encoder, params)
                encoder.setBytes(&extent, length: MemoryLayout.size(ofValue: extent), index: 2)
            }
        }
        if let wake = volume.wake, !emit(Self.peel, wake) { return false }
        if let transfer = volume.transfer, !emit(Self.siphon, transfer) { return false }
        guard let params = volume.transfer ?? volume.wake,
              let pipeline = volume.transfer == nil ? Self.wake : Self.pipeline,
              pipeline.dispatch(on: buffer, width: Self.width, height: Self.height, encode: { encoder in
                  bind(encoder, params)
                  let map = texture.replace(using: buffer)
                  encoder.setTexture(map, index: 0)
                  output = map
              }) else { return false }
        root.transform = Transform(scale: volume.size, rotation: volume.rotation, translation: volume.center)
        transferring = volume.transfer != nil
        root.isEnabled = true
        return true
    }
}

/// A window-local plane, separate from the immersive draw. The mirror and
/// the two volumes share one command buffer, including during a rewind.
@MainActor
private final class EclipseGlass {
    private static let pipeline = VoiceKernel("slzVoiceGlass")
    private static let width = 1024
    private static let height = 704
    private let texture: LowLevelTexture
    private let sheet: ModelEntity

    init?() {
        let descriptor = LowLevelTexture.Descriptor(
            pixelFormat: .rgba16Float, width: Self.width, height: Self.height,
            textureUsage: [.shaderRead, .shaderWrite])
        guard Self.pipeline != nil, let texture = try? LowLevelTexture(descriptor: descriptor),
              let resource = try? TextureResource(from: texture) else { return nil }
        self.texture = texture
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: .white, texture: .init(resource))
        material.blending = .transparent(opacity: 1.0)
        material.writesDepth = false
        sheet = ModelEntity(mesh: .generatePlane(width: 1, height: 1), materials: [material])
    }

    func reset() {
        sheet.removeFromParent()
    }

    func encode(_ frame: VoiceEffectFrame, surface: VoiceLandingSurface?, window: simd_float4x4, palette: Float,
                core: MTLTexture, trail: MTLTexture?, stream: Transform, buffer: MTLCommandBuffer) {
        guard let surface, let pipeline = Self.pipeline, surface.size.x > 0, surface.size.y > 0,
              frame.solarPull < 1 else { reset(); return }
        // Preserve the scale of a resized window when converting local units to meters.
        func axis(_ c: SIMD4<Float>) -> SIMD3<Float> { [c.x, c.y, c.z] }
        let x = axis(window.columns.0), y = axis(window.columns.1), z = axis(window.columns.2)
        let scale = SIMD2(simd_length(x), simd_length(y))
        guard scale.x > 0, scale.y > 0, simd_length_squared(z) > 0 else { reset(); return }
        let axes = simd_float3x3(columns: (x / scale.x, y / scale.y, simd_normalize(z)))
        let size = surface.size * scale
        let center = surface.centerY * scale.y
        let star = axes.transpose * (frame.position - frame.destination)
        let eyeFromWindow = (frame.plasmaBasis.transpose * axes).columns
        let eye = frame.plasmaDistance.map { star + (axes.transpose * frame.plasmaBasis.columns.2) * $0 }
            ?? SIMD3<Float>(0, center, 1.05)
        let roll = simd_float3x3(stream.rotation).columns
        let params: [SIMD4<Float>] = [
            [size.x, size.y, center, frame.plasmaRadius], SIMD4(star, frame.solarPull),
            SIMD4(eye, frame.plasmaPower), SIMD4(eyeFromWindow.0, frame.solarBirth.z * frame.solarBirth.w),
            SIMD4(eyeFromWindow.1, 0), SIMD4(eyeFromWindow.2, 0), SIMD4(stream.translation, 0),
            SIMD4(trail == nil ? .zero : stream.scale, 0), [roll.0.x, roll.0.y, roll.1.x, roll.1.y],
            SIMD4(star + axes.transpose * frame.solarOutflow, palette)
        ]
        guard pipeline.dispatch(on: buffer, width: Self.width, height: Self.height, encode: { encoder in
            params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setTexture(core, index: 0)
            encoder.setTexture(trail ?? core, index: 1)
            encoder.setTexture(texture.replace(using: buffer), index: 2)
        }) else { reset(); return }
        if sheet.parent !== surface.marker { surface.marker.addChild(sheet) }
        sheet.position = [0, surface.centerY, 0]
        sheet.scale = [surface.size.x, surface.size.y, 1]
    }
}
