import Foundation
import Metal
import simd

// Run from the repository root. These are compute output invariants, independent
// of simulator placement, the compositor, and the appearance of a particular frame.
guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
    print("SKIP: Metal is unavailable on this host")
    exit(0)
}

func library(_ file: String, appending testSource: String = "") throws -> MTLLibrary {
    let path = "apps/vision-client/SlopZooka/SlopZooka/Voice" + file + ".metal"
    let source = try String(contentsOfFile: path, encoding: .utf8)
    return try device.makeLibrary(source: source + "\n" + testSource, options: nil)
}

func pipeline(_ name: String, from library: MTLLibrary) throws -> MTLComputePipelineState {
    guard let kernel = library.makeFunction(name: "slzVoice" + name) else { fatalError("Missing kernel: \(name)") }
    return try device.makeComputePipelineState(function: kernel)
}

func run(_ encode: (MTLCommandBuffer) -> Void) {
    guard let buffer = queue.makeCommandBuffer() else { fatalError("Cannot create a Metal command buffer") }
    encode(buffer)
    buffer.commit()
    buffer.waitUntilCompleted()
    precondition(buffer.status == .completed, "Metal dispatch failed")
}

func dispatch(_ kernel: MTLComputePipelineState, on buffer: MTLCommandBuffer,
              width: Int, height: Int = 1, depth: Int = 1, encode: (MTLComputeCommandEncoder) -> Void) {
    guard let encoder = buffer.makeComputeCommandEncoder() else { fatalError("Cannot create a Metal encoder") }
    let group = depth > 1 ? MTLSize(width: 4, height: 4, depth: 4)
        : height > 1 ? MTLSize(width: 8, height: 8, depth: 1)
        : MTLSize(width: kernel.threadExecutionWidth, height: 1, depth: 1)
    encoder.setComputePipelineState(kernel)
    encode(encoder)
    encoder.dispatchThreads(.init(width: width, height: height, depth: depth), threadsPerThreadgroup: group)
    encoder.endEncoding()
}

typealias Vector = SIMD4<Float>
typealias Pixel = SIMD4<Float16>

func grid(_ size: Int, levels: Int = 1) -> MTLTexture {
    let descriptor = MTLTextureDescriptor()
    descriptor.textureType = .type3D
    descriptor.pixelFormat = .rgba16Float
    descriptor.width = size
    descriptor.height = size
    descriptor.depth = size
    descriptor.mipmapLevelCount = levels
    descriptor.storageMode = .shared
    descriptor.usage = [.shaderRead, .shaderWrite]
    guard let grid = device.makeTexture(descriptor: descriptor) else { fatalError("Unable to allocate volume") }
    return grid
}

func constantGrid(_ value: Pixel, side: Int = 1) -> MTLTexture {
    let texture = grid(side)
    let row = MemoryLayout<Pixel>.stride * side
    Array(repeating: value, count: side * side * side).withUnsafeBytes { voxels in
        texture.replace(region: MTLRegionMake3D(0, 0, 0, side, side, side), mipmapLevel: 0, slice: 0,
                        withBytes: voxels.baseAddress!, bytesPerRow: row, bytesPerImage: row * side)
    }
    return texture
}

let clearGrid = constantGrid(.zero)
let flowLibrary = try library("Flow")
let flow = try pipeline("Flow", from: flowLibrary)
let corona = try pipeline("Corona", from: flowLibrary)
let count = 2050
let strands = 5 * 3, segments = 96
let coronaCount = strands * segments + 256
guard let vertices = device.makeBuffer(length: count * 4 * 32, options: .storageModeShared) else {
    fatalError("Unable to allocate particle outputs")
}

func particles(_ quads: Int, path: [Vector], progress: Float, source: MTLTexture = clearGrid,
               waves: SIMD3<Float> = .zero, lag: SIMD3<Float> = .zero, perspective: Float = 0.128) -> [Vector] {
    let embers = quads != count
    run { buffer in
        dispatch(embers ? corona : flow, on: buffer, width: quads) { encoder in
            var clock = Vector(12 * progress, progress, embers ? 0.064 : 0, embers ? 0.6 : 0)
            var rotation = matrix_identity_float3x3
            encoder.setBuffer(vertices, offset: 0, index: 0)
            path.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.setBytes(&clock, length: 16, index: 2)
            encoder.setBytes(&rotation, length: MemoryLayout<simd_float3x3>.stride, index: 3)
            if embers {
                var variant: UInt32 = quads == 180 ? 2 : quads == 288 ? 1 : 0
                var pulse = Vector(waves, perspective)
                var drift = Vector(lag, 0)
                encoder.setTexture(source, index: 0)
                encoder.setBytes(&variant, length: MemoryLayout<UInt32>.stride, index: 4)
                encoder.setBytes(&pulse, length: 16, index: 5)
                encoder.setBytes(&drift, length: 16, index: 6)
            }
        }
    }
    let data = vertices.contents().assumingMemoryBound(to: Vector.self)
    return Array(UnsafeBufferPointer(start: data, count: quads * 8))
}

for energy: Float in [0, 0.45, 1] {
    var path = Array(repeating: Vector(0, 0, 0, energy), count: 16)
    for i in path.indices { path[i].x = -0.024 * Float(i) * energy }
    let samples: [(Float, Int)] = [(0, count), (0.5, count), (0.93, count), (1, count),
                                    (0.5, coronaCount), (1, coronaCount), (0.5, 288), (1, 288), (0.5, 180), (1, 180)]
    for (progress, quads) in samples {
        let data = particles(quads, path: path, progress: progress)
        for i in 0..<(quads * 4) {
            let position = data[i * 2]
            let uv = data[i * 2 + 1]
            for axis in 0..<3 {
                precondition(abs(position[axis]) <= 0.65)
                if progress == 1 && i < 2048 * 4 { precondition(abs(position[axis]) < 0.00001) }
            }
            precondition((0...1).contains(uv.x) && (0...1).contains(uv.y))
        }
        if quads == coronaCount && progress < 1 {
            // Each quad stores a position/UV pair for the start and end of both edges.
            for strand in 0..<strands {
                let base = strand * segments * 8
                let middle = base + segments / 2 * 8
                precondition(simd_distance(data[middle], data[middle + 4]) > 0.00001, "Invisible plasma strand")
                for i in 1..<segments {
                    let start = base + i * 8
                    precondition(simd_distance(data[start], data[start - 6]) < 0.000001 &&
                                 simd_distance(data[start + 4], data[start - 2]) < 0.000001, "Gap in plasma strand")
                }
            }
        }
    }
}

// Isolate gas absorption, a passing syllable and hand inertia at the same
// instant. Measure the two edges of each ribbon, excluding the loose sparks.
func checkCorona() {
    let path = Array(repeating: Vector(0, 0, 0, 0.6), count: 16)
    let clear = particles(coronaCount, path: path, progress: 0.5)
    let dense = particles(coronaCount, path: path, progress: 0.5, source: constantGrid([0, 0, 0, 48]))
    let pulse = particles(coronaCount, path: path, progress: 0.5, waves: [0.53, 0, 0])
    let drift = particles(coronaCount, path: path, progress: 0.5, lag: [0.18, 0, 0])
    let offsets = stride(from: 0, to: strands * segments * 8, by: 8)
    func ribbonLight(_ data: [Vector]) -> Float {
        offsets.reduce(0) { total, i in
            // Weight strand width by the centerline alpha of its VoiceFlow atlas cell.
            let cell = data[i + 1].x * 5
            let u = 2 * (cell - floor(cell)) - 1
            let alpha = (exp(-17 * u*u) + 0.24 * exp(-4 * u*u)) * (cell < 1 ? 0.9 : 1)
            return total + simd_distance(data[i], data[i + 4]) * min(1, alpha)
        }
    }
    func displacement(_ data: [Vector]) -> Float {
        var total: Float = 0
        for i in offsets {
            let midpoint = (data[i] + data[i + 4]) * 0.5
            total += simd_distance(midpoint, (clear[i] + clear[i + 4]) * 0.5)
        }
        return total / Float(strands * segments)
    }
    let light = ribbonLight(clear)
    precondition(ribbonLight(dense) < 0.5 * light, "Dense gas failed to dim the plasma ribbons")
    precondition(ribbonLight(pulse) > 1.01 * light && displacement(pulse) > 0.0001,
                 "A passing syllable must brighten and deflect the corona")
    precondition(displacement(drift) > 0.0001, "The corona did not follow the lagging gas")

    // Distant strands need a wider sampling footprint without gaining light.
    let near = particles(coronaCount, path: path, progress: 0.5, perspective: 0.32)
    let far = particles(coronaCount, path: path, progress: 0.5, perspective: 0.064)
    func widths(_ data: [Vector]) -> Float {
        offsets.reduce(0) { $0 + simd_distance(data[$1], data[$1 + 4]) }
    }
    precondition(widths(far) > 1.2 * widths(near), "The corona shrank below its minimum angular footprint")
    precondition((0.6...1.4).contains(ribbonLight(far) / ribbonLight(near)), "Ribbon filtering changed brightness")
}
checkCorona()

// Sample the actual SwiftUI color effect across the whole countdown in one dispatch.
let volumeLibrary = try library("Plasma", appending: """
kernel void slzVoiceImpact(device half4 *out [[buffer(0)]], constant float2 *points [[buffer(1)]],
                           constant float2 *styles [[buffer(2)]],
                           uint3 i [[thread_position_in_grid]], uint3 grid [[threads_per_grid]]) {
    float2 size = points[0], origin = float2(size.x/2, size.y-80);
    uint index = (i.z*grid.y+i.y)*grid.x+i.x;
    out[index] = slzSolarImpact(points[i.y+1],half4(1),size,origin,20,float(i.x)/(grid.x-1),
                                styles[i.z].x,styles[i.z].y);
}
""")

// Match VoicePlasma's back-to-front, row-major atlas.
let sources = try pipeline("Sources", from: volumeLibrary)
let lighting = try pipeline("Lighting", from: volumeLibrary)
let streams = try pipeline("Streams", from: volumeLibrary)
let plasma = try pipeline("Plasma", from: volumeLibrary)
let sourceGrid = grid(64, levels: 4)
let lightGrid = grid(48)

// An isolated hot thread beside an opaque neighboring tile. Downsampling
// must conserve its area-weighted light at both distances without bleeding.
func checkSolarFilter() throws {
    let filter = try pipeline("Filter", from: volumeLibrary)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float, width: 8, height: 4, mipmapped: true)
    descriptor.mipmapLevelCount = 3
    descriptor.storageMode = .shared
    descriptor.usage = [.shaderRead, .shaderWrite]
    guard let image = device.makeTexture(descriptor: descriptor) else { fatalError("Cannot allocate filter test") }
    var pixels = (0..<32).map { $0 % 8 < 4 ? Pixel.zero : Pixel(0, 0, 1, 1) }
    pixels[0] = [1, 0.5, 0, 0.5]
    let stride = MemoryLayout<Pixel>.stride
    pixels.withUnsafeBytes {
        image.replace(region: MTLRegionMake2D(0, 0, 8, 4), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8 * stride)
    }
    run { buffer in
        for mip in 1...2 {
            var level = UInt32(mip)
            dispatch(filter, on: buffer, width: 8 >> mip, height: 4 >> mip) { encoder in
                encoder.setTexture(image, index: 0)
                encoder.setBytes(&level, length: MemoryLayout<UInt32>.stride, index: 0)
            }
        }
    }
    for mip in 1...2 {
        let width = 8 >> mip
        pixels.withUnsafeMutableBytes {
            image.getBytes($0.baseAddress!, bytesPerRow: width * stride, from: MTLRegionMake2D(0, 0, width, 1), mipmapLevel: mip)
        }
        precondition(pixels[0] == Pixel(1, 0.5, 0, mip == 1 ? 0.125 : 0.03125))
        precondition(pixels[width/2] == Pixel(0, 0, 1, 1))
    }
}
try checkSolarFilter()

struct Atlas {
    let tile: Int
    let depth: Int
    let texture: MTLTexture
    // Physical positions of uniformly spaced texture knots on the positive half-axis.
    let knots: [Float]

    init(device: MTLDevice, tile: Int, rows: Int, knots: [Float]) {
        self.tile = tile
        depth = 8 * rows
        self.knots = knots
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: tile * 8, height: tile * rows, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderWrite, .shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { fatalError("Unable to allocate atlas") }
        self.texture = texture
    }

    func rowOffset(_ y: Int, _ slice: Int) -> Int {
        (slice / 8 * tile + y) * tile * 8 + slice % 8 * tile
    }

    func position(_ texel: Int) -> Float {
        let u = (Float(texel) + 0.5) * 2 / Float(tile) - 1
        let scaled = abs(u) * Float(knots.count - 1)
        let i = Int(scaled)
        let x = knots[i] + (knots[i + 1] - knots[i]) * (scaled - Float(i))
        return u < 0 ? -x : x
    }

    func texel(_ position: Float) -> Int {
        let x = abs(position)
        guard let i = knots.firstIndex(where: { $0 > x }) else { return -1 }
        let fraction = (x - knots[i - 1]) / (knots[i] - knots[i - 1])
        let u = (Float(i - 1) + fraction) / Float(knots.count - 1)
        return Int((1 + (position < 0 ? -u : u)) * 0.5 * Float(tile))
    }

    // Invert each slice's warp once per axis. Distances are in orb radii.
    func rays(side: Int, perspective: Float, eye: Float = 0, extent: Float = 1) -> [[Int]] {
        (0..<depth).map { slice in
            let z = (Float(slice) + 0.5) * 2 / Float(depth) - 1
            return (0..<side).map { i in
                let screen = ((Float(i) + 0.5) * 2 / Float(side) - 1) * extent
                return texel(screen + (eye - screen) * z * perspective)
            }
        }
    }
}

let plasmaAtlas = Atlas(device: device, tile: 256, rows: 6, knots: [0, 0.16, 0.35, 0.62, 1])
let solarAtlas = Atlas(device: device, tile: 320, rows: 6, knots: plasmaAtlas.knots)
let uniformAtlas = Atlas(device: device, tile: 192, rows: 4, knots: [0, 1])
let fluxBytes = solarAtlas.texture.width * solarAtlas.texture.height * MemoryLayout<UInt32>.stride
guard let flux = device.makeBuffer(length: fluxBytes, options: .storageModePrivate) else {
    fatalError("Unable to allocate stream atlas")
}
typealias Volume = (atlas: Atlas, perspective: Float, pixels: [Pixel])

func render(time: Float, energy: Float, opposite: Bool = false,
            perspective: Float = 0, renderer: Int = 0, shape: Int = 0, palette: Int = 0,
            waveAge: Float = 0, drift: SIMD3<Float> = .zero, lit: Bool = true, uniformFlux: UInt8? = nil,
            flares: simd_float4x4 = .init(diagonal: .zero), pull: Vector = .zero,
            birth: Vector = [0, 1, 1, 1], wisps: Bool = true, impact: Vector = .zero,
            stretch: Vector = .zero, look: Float = 0, eclipse: Float = 0) -> Volume {
    let atlas = look > 0 ? solarAtlas : (renderer == 0 ? plasmaAtlas : uniformAtlas)
    let texture = atlas.texture
    let width = texture.width, height = texture.height
    let sign: Float = opposite ? -1 : 1
    let params: [Vector] = [
        [time, energy, 0, perspective], [0.19, 0.025, 1, Float(shape)], [0.01, 0.85, 1, Float(palette)],
        [sign, 0, 0, drift.x], [0, 1, 0, drift.y], [0, 0, sign, drift.z],
        [Float(renderer), waveAge, 0, 0], flares[0], flares[1], flares[2], flares[3], pull, birth, impact, stretch,
        [look, eclipse, 0, 0]
    ]
    func bind(_ encoder: MTLComputeCommandEncoder) {
        params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
    }
    run { buffer in
        let n = sourceGrid.width, m = lightGrid.width
        dispatch(sources, on: buffer, width: n, height: n, depth: n) { encoder in
            encoder.setTexture(sourceGrid, index: 0)
            bind(encoder)
        }
        guard let blit = buffer.makeBlitCommandEncoder() else { fatalError("Cannot generate source mipmaps") }
        blit.generateMipmaps(for: sourceGrid)
        blit.endEncoding()
        dispatch(lighting, on: buffer, width: m, height: m, depth: m) { encoder in
            encoder.setTexture(sourceGrid, index: 0)
            encoder.setTexture(lightGrid, index: 1)
            bind(encoder)
        }
        if renderer == 0 {
            guard let clear = buffer.makeBlitCommandEncoder() else { fatalError("Cannot clear stream atlas") }
            clear.fill(buffer: flux, range: 0..<flux.length, value: uniformFlux ?? 0)
            clear.endEncoding()
            if uniformFlux == nil {
                let count = (birth.y < 1 && wisps ? 131_072 : 65_536) + (look == 0 ? 0 : 32_768)
                dispatch(streams, on: buffer, width: count) { encoder in
                    var extent = SIMD2(UInt32(width), UInt32(height))
                    bind(encoder)
                    encoder.setBuffer(flux, offset: 0, index: 1)
                    encoder.setBytes(&extent, length: MemoryLayout.size(ofValue: extent), index: 2)
                    encoder.setTexture(sourceGrid, index: 0)
                }
            }
        }
        dispatch(plasma, on: buffer, width: width, height: height) { encoder in
            encoder.setBuffer(flux, offset: 0, index: 1)
            encoder.setTexture(texture, index: 0)
            encoder.setTexture(lit ? lightGrid : clearGrid, index: 1)
            bind(encoder)
        }
    }
    var pixels = Array(repeating: Pixel.zero, count: width * height)
    pixels.withUnsafeMutableBytes {
        texture.getBytes($0.baseAddress!, bytesPerRow: width * MemoryLayout<Pixel>.stride,
                         from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    }
    return (atlas, perspective, pixels)
}

func volume(energy: Float, opposite: Bool = false, perspective: Float = 0) -> Volume {
    let result = render(time: energy * 2, energy: energy, opposite: opposite, perspective: perspective)
    let tile = result.atlas.tile, depth = result.atlas.depth
    var mass = Array(repeating: Float.zero, count: depth)
    let radiusSquared: [Float] = (0..<tile).map {
        let p = result.atlas.position($0)
        precondition(result.atlas.texel(p) == $0)
        return p * p
    }
    for slice in 0..<depth {
        // Only reject slabs lying entirely outside the unit sphere.
        let z = (abs(Float(slice) + 0.5 - Float(depth) / 2) - 0.5) * 2 / Float(depth)
        for y in 0..<tile {
            let start = result.atlas.rowOffset(y, slice)
            let yz = radiusSquared[y] + z * z
            for x in 0..<tile {
                let pixel = result.pixels[start + x]
                // Avoid unoptimized SIMD masks over millions of texels in the Swift script.
                precondition(pixel.x >= 0 && pixel.x <= 1 && pixel.y >= 0 && pixel.y <= 1 &&
                             pixel.z >= 0 && pixel.z <= 1 && pixel.w >= 0 && pixel.w <= 1,
                             "Invalid linear RGBA in slice \(slice)")
                let alpha = Float(pixel.w)
                if radiusSquared[x] + yz >= 1 { precondition(alpha < 0.001, "Plasma escaped the sphere") }
                mass[slice] += alpha
            }
        }
    }
    let peak = mass.max()!
    precondition(peak > 1 && mass.filter { $0 > peak * 0.05 }.count >= depth / 2, "Plasma lost volume")
    return result
}

_ = volume(energy: 0, perspective: 0.5)
_ = volume(energy: 1, perspective: 0.256)
let forward = volume(energy: 0.45)
let forwardLight = illumination()
let reverse = volume(energy: 0.45, opposite: true)
precondition(illumination().change(from: forwardLight) < 0.0001, "Camera motion changed the object-space light")

// A half-turn around Y reverses both screen X and slab order. Weight by
// transmission since an opaque slab exposes different surfaces on each side.
func emission(_ pixel: Pixel) -> SIMD3<Float> {
    SIMD3(Float(pixel.x), Float(pixel.y), Float(pixel.z)) * Float(pixel.w)
}
var aligned: Float = 0, unaligned: Float = 0, signal: Float = 0
let coordinates = plasmaAtlas.rays(side: 64, perspective: 0)[0]
for slice in 0..<plasmaAtlas.depth {
    for y in coordinates {
        let start = plasmaAtlas.rowOffset(y, slice)
        let end = plasmaAtlas.rowOffset(y, plasmaAtlas.depth - slice - 1) + plasmaAtlas.tile - 1
        for x in coordinates {
            let a = forward.pixels[start + x], b = reverse.pixels[end - x]
            let through = 1 - Float(max(a.w, b.w))
            let light = emission(a)
            signal += through * simd_length(light)
            aligned += through * simd_distance(light, emission(b))
            unaligned += through * simd_distance(light, emission(reverse.pixels[start + x]))
        }
    }
}
precondition(unaligned > 0.05 * signal, "Plasma features did not rotate with the basis")
precondition(aligned < 0.1 * signal && aligned < 0.5 * unaligned, "Frozen plasma features moved in object space")

// Cast rays through a 128 mm orb at arm's length. Track the far and near
// contributions separately, including occlusion from all intervening layers.
let stereo = volume(energy: 0.45, perspective: 0.128)
func projectedCentroids(eyeX: Float) -> SIMD2<Float> {
    let diameter: Float = 0.128
    let tile = stereo.atlas.tile, depth = stereo.atlas.depth
    let pitch = diameter / Float(tile)
    let horizontal = stereo.atlas.rays(side: tile, perspective: stereo.perspective, eye: 2 * eyeX / diameter)
    let vertical = stereo.atlas.rays(side: tile, perspective: stereo.perspective)
    var light = SIMD2<Float>.zero, moment = SIMD2<Float>.zero
    for y in stride(from: 1, to: tile, by: 3) {
        for x in 0..<tile {
            let screenX = (Float(x) + 0.5) * pitch - diameter / 2
            var through: Float = 1
            for slice in (0..<depth).reversed() {
                let u = horizontal[slice][x], v = vertical[slice][y]
                guard (0..<tile).contains(u), (0..<tile).contains(v) else { continue }
                let pixel = stereo.pixels[stereo.atlas.rowOffset(v, slice) + u]
                let weight = through * simd_length(emission(pixel))
                let half = slice < depth / 2 ? 0 : 1
                light[half] += weight
                moment[half] += screenX * weight
                through *= 1 - Float(pixel.w)
            }
        }
    }
    precondition(light.min() > 0.05 * light.max(), "One half of the plasma is invisible")
    return moment / light
}

// Relative to the center plane, the two halves must shift in opposite directions.
let disparity = projectedCentroids(eyeX: 0.032) - projectedCentroids(eyeX: -0.032)
precondition(disparity.x > 0.0005 && disparity.y < -0.0005, "Insufficient near/far plasma disparity: \(disparity)")

// Sample a common screen grid so a denser atlas doesn't bias comparisons.
struct Projection {
    let brightness: Float
    let distribution: [Float]
    private(set) var hue = SIMD3<Float>.zero

    init(_ volume: Volume, extent: Float = 1) {
        let side = 48
        let rays = volume.atlas.rays(side: side, perspective: volume.perspective, extent: extent)
        var samples: [Float] = []
        var color = SIMD3<Float>.zero
        for y in 0..<side {
            for x in 0..<side {
                var light = SIMD3<Float>.zero
                for slice in 0..<volume.atlas.depth {
                    let u = rays[slice][x], v = rays[slice][y]
                    guard u >= 0, v >= 0 else { continue }
                    let pixel = volume.pixels[volume.atlas.rowOffset(v, slice) + u]
                    light = emission(pixel) + light * (1 - Float(pixel.w))
                }
                samples.append(simd_length(light))
                color += light
            }
        }
        self.init(samples: samples)
        hue = simd_normalize(color)
    }

    init(samples: [Float]) {
        let total = samples.reduce(0, +)
        precondition(total.isFinite && total > 0, "Missing or invalid emission")
        brightness = total
        distribution = samples.map { $0 / total }
    }

    // Total variation measures spatial redistribution and ignores uniform gain.
    func change(from other: Projection) -> Float {
        zip(distribution, other.distribution).reduce(0) { $0 + abs($1.0 - $1.1) } * 0.5
    }
}

func voxels(_ grid: MTLTexture, level: Int = 0) -> [Pixel] {
    let n = grid.width >> level
    let row = n * MemoryLayout<Pixel>.stride
    var values = Array(repeating: Pixel.zero, count: n * n * n)
    values.withUnsafeMutableBytes {
        grid.getBytes($0.baseAddress!, bytesPerRow: row, bytesPerImage: row * n,
                      from: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: level, slice: 0)
    }
    return values
}

// Radiance is HDR here. Only transmission must be bounded by one.
func illumination() -> Projection {
    let coarse = voxels(sourceGrid, level: sourceGrid.mipmapLevelCount - 1)
    precondition(coarse.contains { $0.w > 0 && $0.x + $0.y + $0.z > 0 }, "Missing diffuse source mip")
    let samples = voxels(lightGrid).map { pixel -> Float in
        precondition(all(pixel .>= 0) && pixel.max().isFinite && pixel.w <= 1, "Invalid volume lighting")
        return Float(pixel.x) + Float(pixel.y) + Float(pixel.z)
    }
    return Projection(samples: samples)
}

var initialViews: [Projection] = []
for (renderer, name) in ["Plasma", "Aurora", "Ink"].enumerated() {
    func frame(at time: Float) -> Projection {
        Projection(render(time: time, energy: 0.45, renderer: renderer))
    }
    let start: Float = 1.137, step: Float = 1 / 90
    let first = frame(at: start)
    let light = illumination()
    let second = frame(at: start + step)
    let third = frame(at: start + 2 * step)
    let drift = frame(at: start + 0.6).change(from: first)
    let lightDrift = illumination().change(from: light)
    precondition(lightDrift > 0.005, "\(name) has stationary volume lighting: \(lightDrift)")
    let replay = frame(at: start)
    precondition(illumination().change(from: light) < 0.0001, "\(name) lighting retained a previous frame")
    let dark = Projection(render(time: start, energy: 0.45, renderer: renderer, lit: false))
    precondition(first.brightness > dark.brightness * 1.01, "\(name) ignored incident light")
    precondition(replay.change(from: first) < 0.0001 && abs(replay.brightness / first.brightness - 1) < 0.0001,
                 "\(name) changed at a frozen timestamp")
    precondition(drift > 0.03, "\(name) showed insufficient spatial drift: \(drift)")
    for delta in [second.change(from: first), third.change(from: second)] {
        precondition(delta > 0.0003 && delta < min(0.18, drift * 0.5),
                     "\(name) stalled or jumped at 90 Hz: \(delta), drift over 0.6 s: \(drift)")
    }
    precondition(initialViews.allSatisfy { first.change(from: $0) > 0.01 }, "\(name) duplicates another renderer")
    // Freeze time again and vary just the memory of speech and hand motion.
    // The live meter and object transform are identical in all three frames.
    let pulse = Projection(render(time: start, energy: 0.45, renderer: renderer, waveAge: 0.53))
    let flick = Projection(render(time: start, energy: 0.45, renderer: renderer, drift: [0.18, 0, 0]))
    precondition(pulse.change(from: first) > 0.01, "Missing traveling wave in \(name)")
    precondition(flick.change(from: first) > 0.01, "Missing hand inertia in \(name)")
    initialViews.append(first)
}

// Sample the packed channels before compositing so movement of the underlying
// gas cannot hide missing, stationary, or uncleared particles.
func checkStreams() {
    let count = plasmaAtlas.texture.width * plasmaAtlas.texture.height
    let bytes = count * MemoryLayout<UInt32>.stride
    guard let staging = device.makeBuffer(length: bytes, options: .storageModeShared) else {
        fatalError("Cannot read back stream atlas")
    }
    // Sample every tile at a prime stride so the same columns do not repeat.
    let step = 29
    func readFlux() -> [UInt32] {
        run { buffer in
            guard let blit = buffer.makeBlitCommandEncoder() else { fatalError("Cannot copy stream atlas") }
            blit.copy(from: flux, sourceOffset: 0, to: staging, destinationOffset: 0, size: bytes)
            blit.endEncoding()
        }
        let cells = staging.contents().assumingMemoryBound(to: UInt32.self)
        return stride(from: 0, to: count, by: step).map { cells[$0] }
    }
    func snapshot() -> Projection {
        var samples: [Float] = []
        var active = 0
        var energy = SIMD2<Float>.zero
        for packed in readFlux() {
            if packed != 0 { active += 1 }
            let pair = SIMD2(Float(packed & 65535), Float(packed >> 16))
            energy += pair
            samples.append(pair.x)
            samples.append(pair.y)
        }
        let coverage = Float(active * 2) / Float(samples.count)
        precondition(coverage > 0.001 && coverage < 0.3, "Streams vanished or flooded the atlas")
        precondition(energy.min() > 0.01 * energy.max(), "Missing a particle light channel")
        return Projection(samples: samples)
    }

    var shapes: [Projection] = []
    for shape in 0...2 {
        func frame(time: Float = 1.137, wave: Float = 0, palette: Int = 0, flux: UInt8? = nil) -> Projection {
            Projection(render(time: time, energy: 0.45, shape: shape, palette: palette, waveAge: wave, uniformFlux: flux))
        }
        let first = frame()
        let particles = snapshot()
        precondition(shapes.allSatisfy { first.change(from: $0) > 0.05 }, "Duplicate Plasma shape")
        shapes.append(first)
        let later = frame(time: 1.637)
        let moved = snapshot()
        precondition(later.change(from: first) > 0.02 && moved.change(from: particles) > 0.05, "Frozen Plasma")
        let pulse = frame(wave: 0.53)
        let wave = snapshot()
        precondition(pulse.change(from: first) > 0.01 && wave.brightness > particles.brightness * 1.05,
                     "A syllable failed to energize the streams")
        let replay = frame()
        let repeated = snapshot()
        precondition(repeated.distribution == particles.distribution && repeated.brightness == particles.brightness &&
                     replay.change(from: first) < 0.0001, "Streams changed when replaying a frozen instant")
        let dark = frame(flux: 0)
        precondition(first.brightness > dark.brightness && first.change(from: dark) > 0.001,
                     "Streams did not reach the rendered volume")
        var hues = [first.hue]
        for palette in 1...4 {
            let tint = frame(palette: palette)
            precondition(hues.allSatisfy { simd_distance(tint.hue, $0) > 0.02 }, "Indistinguishable palettes")
            hues.append(tint.hue)
        }
    }
    checkSolarFlares(readFlux, step: step)
    checkSolarBirth(readFlux, step: step)
}
checkStreams()

// Match the camera, exposure input, time and voice event for each Solar look.
// Projection normalizes away a uniform gain and rejects nonfinite radiance.
let solarLooks = ["Classic", "Photosphere", "Eclipse", "Magnetar"]
let eclipsePalettes: [Float] = [0, 1, 2, 3]

// Compare normalized radiance so changing only exposure cannot pass.
func checkEclipseColors(_ stage: String, sample: (Float) -> SIMD3<Float>) {
    let hues = eclipsePalettes.map(sample)
    for (i, hue) in hues.enumerated() {
        precondition(hues.prefix(i).allSatisfy { simd_distance(hue, $0) > 0.02 },
                     "Eclipse color \(i) repeated another color during \(stage)")
    }
    precondition(hues[0].x > hues[0].z && hues[1].z > hues[1].x, "Gold or Tide shifted during \(stage)")
}

func checkSolarLooks() {
    var views = [Projection]()
    for (look, name) in solarLooks.enumerated() {
        func frame(_ elapsed: Float = 0, flare: Bool = false, eclipse: Float = 0) -> Projection {
            var events = simd_float4x4(diagonal: .zero)
            if flare { events[3] = [0.43, 0.9, 0.65, 0.16] }
            return Projection(render(time: 1.137 + elapsed, energy: 0.45, perspective: 0.25, palette: 1,
                                     flares: events, look: Float(look), eclipse: eclipse))
        }
        let quiet = frame()
        precondition(views.allSatisfy { quiet.change(from: $0) > 0.01 }, "\(name) repeats another Solar look")
        views.append(quiet)
        let step = frame(1 / 90).change(from: quiet)
        let drift = frame(0.5).change(from: quiet)
        precondition(step > 0.0001 && step < min(0.2, drift * 0.6), "\(name) stalled or jumped at 90 Hz")
        if look == 2 {
            checkEclipseColors("hold") { color in
                let held = color == 0 ? quiet : frame(eclipse: color)
                precondition(frame(flare: true, eclipse: color).change(from: held) > 0.001,
                             "Eclipse color \(color) lost the speech flare")
                return held.hue
            }
        } else {
            let other = frame(eclipse: 1)
            precondition(other.change(from: quiet) < 0.0001 && simd_distance(other.hue, quiet.hue) < 0.0001,
                         "Eclipse color leaked into \(name)")
            precondition(frame(flare: true).change(from: quiet) > 0.001, "\(name) lost the speech flare")
        }
    }
}
checkSolarLooks()

// Hold the simulation clock still while reversing the same oblique release.
// Count opaque voxels so corona brightness cannot fake a change in volume.
func checkEclipseRelease() {
    func frame(_ pull: Float, look: Float = 2, eclipse: Float = 0) -> (volume: Float, view: Projection) {
        let view = Projection(render(time: 1.137, energy: 0.45, palette: 1,
                                     pull: [0, -0.8, -0.6, pull], look: look, eclipse: eclipse))
        let count = voxels(sourceGrid).reduce(0) { $0 + ($1.w > 30 ? 1 : 0) }
        return (Float(count), view)
    }
    let rest = frame(0), compressed = frame(0.075), flash = frame(0.10), recoil = frame(0.123)
    precondition(compressed.volume < 0.7 * rest.volume && recoil.volume > 1.05 * rest.volume,
                 "Eclipse failed to compress and recoil")
    precondition(flash.view.brightness > 1.15 * max(rest.view.brightness, compressed.view.brightness),
                 "Missing Eclipse discharge")
    checkEclipseColors("discharge") { color in
        let flare = color == 0 ? flash : frame(0.10, eclipse: color)
        precondition(flare.volume == flash.volume, "Changing color moved the Eclipse core")
        return flare.view.hue
    }
    precondition(frame(0.075).view.change(from: compressed.view) < 0.0001, "Eclipse changed on rewind")
    for look: Float in [0, 1, 3] {
        precondition(frame(0.075, look: look).volume > 0.9 * frame(0, look: look).volume,
                     "Eclipse compression leaked into another Solar look")
    }
}
checkEclipseRelease()

// Subtract a matched render with only the first 65,536 threads. Neither
// the growing photosphere nor its ordinary flares can stand in for wisps.
func checkSolarBirth(_ readFlux: () -> [UInt32], step: Int) {
    func frame(_ birth: Vector, wisps: Bool = true) -> Projection {
        Projection(render(time: 1.137, energy: 0, palette: 1, birth: birth, wisps: wisps))
    }
    let atlas = plasmaAtlas
    // Each knot interval gets the same number of texels. Weight samples
    // by their actual area before measuring distance in mature orb radii.
    let widths = (0..<atlas.tile).map { i -> Float in
        let k = abs(2 * i + 1 - atlas.tile) * (atlas.knots.count - 1) / atlas.tile
        return atlas.knots[k + 1] - atlas.knots[k]
    }
    func measure(_ birth: Vector) -> (view: Projection, radius: Float) {
        let control = frame(birth, wisps: false)
        let baseline = readFlux()
        let view = frame(birth)
        let cells = readFlux()
        var layers = [Float](repeating: 0, count: atlas.depth)
        var moment: Float = 0
        func light(_ cell: UInt32) -> Float { Float((cell & 65535) + (cell >> 16)) }
        for i in cells.indices where cells[i] != baseline[i] {
            let x = i * step % atlas.texture.width, y = i * step / atlas.texture.width
            let slice = y / atlas.tile * 8 + x / atlas.tile
            let u = x % atlas.tile, v = y % atlas.tile
            let z = (Float(slice) + 0.5) * 2 / Float(atlas.depth) - 1
            let gain = (light(cells[i]) - light(baseline[i])) * widths[u] * widths[v]
            layers[slice] += gain
            moment += gain * simd_length(SIMD3(atlas.position(u), atlas.position(v), z))
        }
        let total = layers.reduce(0, +)
        // A single point splats into two adjacent layers. Require real depth.
        precondition(total > 0 && layers.filter { $0 > 0.01 * total }.count >= 4,
                     "Solar wisps vanished or flattened into a plane")
        precondition(view.change(from: control) > 0.001, "Solar wisps did not reach the visible volume")
        return (view, birth.z * moment / total)
    }

    let mature = frame([0, 1, 1, 1])
    let ordinary = readFlux()
    // Rounded SolarGather scales for a quiet pinch followed by speech.
    let quiet: Vector = [0.8, 0, 1.82, 0.16]
    let start = measure(quiet)
    let next = frame(quiet + [1 / 90, 0, 0, 0])
    let forming = measure([1.37, 0.65, 1.23, 0.8])
    precondition(forming.radius < 0.8 * start.radius, "Solar wisps failed to gather around the pinch")
    let motion = next.change(from: start.view)
    precondition(motion > 0.0001 && motion < 0.22, "Solar wisps stalled or jumped at 90 Hz: \(motion)")
    let replay = frame(quiet)
    precondition(replay.change(from: start.view) < 0.0001 && abs(replay.brightness / start.view.brightness - 1) < 0.0001,
                 "Replaying a frozen pinch changed its wisps")
    // Keep the underlying solar clock fixed across the dispatch boundary.
    // Light from the wisps must fade before their threads stop running.
    let last = frame([1.68, 0.999, 1, 1])
    precondition(last.change(from: mature) < 0.001 && abs(last.brightness / mature.brightness - 1) < 0.001,
                 "Solar ignition popped when the wisps switched off")
    let settled = frame([1.68, 1, 1, 1])
    precondition(readFlux() == ordinary && settled.change(from: mature) < 0.0001 &&
                 abs(settled.brightness / mature.brightness - 1) < 0.0001, "Wisps outlived ignition")
}

// Hold the Sun still and subtract its quiet streams. Measure the additional
// particle light independently of the surrounding glow in the lighting grid.
func checkSolarFlares(_ readFlux: () -> [UInt32], step: Int) {
    func sample(_ flare: Vector = .zero, time: Float = 1.137, shape: Int = 0, palette: Int = 1,
                stretch: Vector = .zero) -> Volume {
        var events = simd_float4x4(diagonal: SIMD4<Float>.zero)
        events[3] = flare
        return render(time: time, energy: 0, shape: shape, palette: palette, flares: events, stretch: stretch)
    }
    let quiet = sample()
    let baseline = readFlux()
    let still = Projection(quiet)
    let drift = Projection(sample(time: 1.637)).change(from: still)
    precondition(drift > 0.01 && baseline.contains { $0 != 0 }, "The quiet Sun stopped moving")

    func measure(_ age: Float, stretch: Vector = .zero) -> (radius: Float, outer: Float, contact: Float) {
        let reference = stretch.w > 0 ? Projection(sample(stretch: stretch)) : still
        let background = stretch.w > 0 ? readFlux() : baseline
        let frame = sample([age, 0.9, 0.65, 0.16], stretch: stretch)
        let atlas = frame.atlas
        let cells = readFlux()
        // Bracket the local photosphere on the ray through each particle.
        // Its distance from the center can vary around a stretched star.
        let gas = voxels(sourceGrid), n = sourceGrid.width
        func inside(_ p: SIMD3<Float>) -> Bool {
            let cell = (p + 1) * Float(n / 2)
            guard cell.min() >= 0, cell.max() < Float(n) else { return false }
            return gas[Int(cell.x) + n * (Int(cell.y) + n * Int(cell.z))].w > 30
        }
        var total: Float = 0, moment: Float = 0, outer: Float = 0, contact: Float = 0
        func light(_ cell: UInt32) -> Float { Float((cell & 65535) + (cell >> 16)) }
        for i in cells.indices where cells[i] != background[i] {
            let gain = light(cells[i]) - light(background[i])
            guard gain > 0 else { continue }
            let x = i * step % atlas.texture.width, y = i * step / atlas.texture.width
            let slice = y / atlas.tile * 8 + x / atlas.tile
            let z = (Float(slice) + 0.5) * 2 / Float(atlas.depth) - 1
            let p = SIMD3(atlas.position(x % atlas.tile), atlas.position(y % atlas.tile), z)
            let radius = simd_length(p)
            if inside(p * 0.85) && !inside(p * 1.15) { contact += gain }
            total += gain
            moment += radius * gain
            if radius > 0.6 { outer += gain }
        }
        precondition(total > 0 && Projection(frame).change(from: reference) > 0.001, "Invisible flare")
        return (moment / total, outer, contact / total)
    }
    let launch = measure(0.08), peak = measure(0.43), fall = measure(0.84)
    precondition(peak.radius > max(launch.radius, fall.radius) + 0.1, "Flare failed to rise and return")
    precondition(fall.outer < peak.outer * 0.25, "Outer flare failed to cool")

    // Measure opaque gas along three central chords. Particles, bloom and
    // changes in surface brightness must not count as a change in shape.
    func diameters(_ stretch: Vector) -> SIMD3<Float> {
        _ = Projection(sample(stretch: stretch))
        let gas = voxels(sourceGrid), n = sourceGrid.width
        let center = n / 2 * (1 + n + n * n)
        func chord(_ stride: Int, offset: Int = 0) -> Float {
            var count: Float = 0
            for i in 0..<n {
                let voxel = gas[center + offset + (i - n / 2) * stride]
                precondition(voxel.w.isFinite, "Invalid Solar gas density")
                if voxel.w > 30 { count += 1 }
            }
            return count
        }
        let middle = chord(n)
        if stretch.w > 0 {
            // A cut 0.31 radii ahead should meet the rounded leading edge.
            let axis = stretch.x < 0 ? -1 : n * n
            let front = chord(n, offset: axis * (n * 5 / 32))
            precondition(front > 0.3 * middle && front < 0.9 * middle, "Solar core lost its rounded front")
        }
        return SIMD3(chord(1), middle, chord(n * n))
    }
    let rest = diameters(.zero)
    let sideways: Vector = [-1, 0, 0, 1]
    let x = diameters(sideways) / rest, z = diameters([0, 0, 1, 1]) / rest
    precondition(x.x > 1 && max(x.y, x.z) < 0.96 && z.z > 1 && max(z.x, z.y) < 0.96,
                 "Solar gas failed to stretch along motion and narrow across it")
    // This flare starts near the positive X limb, trailing a leftward move.
    let moving = measure(0.09, stretch: sideways)
    precondition(min(launch.contact, moving.contact) > 0.5, "Flare roots detached from the photosphere")

    // Compare opposite caps of the source field, before adding particles
    // or indirect light. Use the first mip to average fine surface detail.
    func tail(_ stretch: Vector, time: Float = 1.137) -> Projection {
        _ = sample(time: time, stretch: stretch)
        let gas = voxels(sourceGrid, level: 1), n = sourceGrid.width / 2
        var layers = SIMD2<Float>.zero, front: Float = 0, samples = [Float]()
        for (i, voxel) in gas.enumerated() {
            let z = i / (n * n)
            let u = stretch.x != 0 ? i % n : z
            let axial = stretch.x + stretch.z < 0 ? u : n - 1 - u
            let light = Float(voxel.x) + Float(voxel.y) + Float(voxel.z)
            if axial < n / 5 { front += light }
            if axial >= n - n / 5 {
                if z < n / 2 - 1 || z > n / 2 { layers[z < n / 2 ? 0 : 1] += light }
                samples.append(light)
            }
        }
        let profile = Projection(samples: samples)
        precondition(profile.brightness > 1.5 * front, "Solar gas failed to trail motion")
        if stretch.x != 0 {
            precondition(layers.min() > 0.1 * profile.brightness, "Solar tail lost depth")
        }
        return profile
    }
    let start = tail(sideways), later = tail(sideways, time: 1.537)
    precondition(later.change(from: start) > 0.05, "Outer Solar gas froze during steady motion")
    _ = tail([1, 0, 0, 1])
    _ = tail([0, 0, 1, 1])

    func same(_ a: Volume, _ b: Volume) -> Bool {
        a.pixels.withUnsafeBytes { lhs in
            b.pixels.withUnsafeBytes { rhs in
                lhs.count == rhs.count && memcmp(lhs.baseAddress!, rhs.baseAddress!, lhs.count) == 0
            }
        }
    }
    precondition(same(quiet, sample(stretch: [0, 0, 1, 0])), "Solar star failed to settle after movement")
    precondition(same(quiet, sample([0.43, 0, 0.65, 0.16])) && same(quiet, sample([1, 0.9, 0.65, 0.16])),
                 "Inactive flare leaked light")
    for (shape, palette) in [(0, 0), (1, 1), (2, 1)] {
        let idle = sample(shape: shape, palette: palette)
        precondition(same(idle, sample([0.43, 0.9, 0.65, 0.16], shape: shape, palette: palette)),
                     "Solar flare changed another appearance")
    }
}

// Give every slab identical light. Exclude saturated pixels so the opaque
// star must actually absorb particles, even where its surface is dark.
func checkAbsorption() {
    let base = render(time: 1, energy: 0.45, uniformFlux: 0)
    let lit = render(time: 1, energy: 0.45, uniformFlux: 1)
    var sum = SIMD2<Float>.zero, samples = SIMD2<Float>.zero
    for i in stride(from: 0, to: base.pixels.count, by: 29) {
        let pixel = base.pixels[i]
        guard pixel.w > 0, pixel.w < 0.1 || pixel.w > 0.9, emission(pixel).max() < 0.8 else { continue }
        let band = pixel.w > 0.9 ? 1 : 0
        sum[band] += simd_distance(emission(pixel), emission(lit.pixels[i]))
        samples[band] += 1
    }
    let gain = sum / samples
    precondition(samples.min() > 100 && gain.y < 0.5 * gain.x, "Opaque plasma failed to absorb particle light")
}
checkAbsorption()

// Both the hand trail and the flight to the terminal use the same rectangular atlas.
struct StreamAtlas {
    let w = 160, h = 320
    let image: MTLTexture
    var pixels: [Pixel]

    var hue: SIMD3<Float> {
        var color = SIMD3<Float>.zero
        for i in stride(from: 0, to: pixels.count, by: 17) { color += emission(pixels[i]) }
        return simd_normalize(color)
    }

    init(device: MTLDevice) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: w * 8, height: h * 4, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderWrite
        guard let image = device.makeTexture(descriptor: descriptor) else { fatalError("Missing stream atlas") }
        self.image = image
        pixels = Array(repeating: .zero, count: image.width * image.height)
    }
}

func drawStream(_ params: [Vector], particles: MTLComputePipelineState?, packet: Int? = nil,
                volume: MTLComputePipelineState, into atlas: inout StreamAtlas) {
    let image = atlas.image
    let width = image.width, height = image.height
    func bind(_ encoder: MTLComputeCommandEncoder) {
        params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.setBuffer(flux, offset: 0, index: 1)
    }
    run { buffer in
        guard let clear = buffer.makeBlitCommandEncoder() else { fatalError("Cannot clear transfer flux") }
        clear.fill(buffer: flux, range: 0..<flux.length, value: 0)
        if let packet {
            // One packed cell with 0x0808 in each particle light channel.
            clear.fill(buffer: flux, range: (packet * 4)..<((packet + 1) * 4), value: 8)
        }
        clear.endEncoding()
        if let particles {
            dispatch(particles, on: buffer, width: 49_152) { encoder in
                bind(encoder)
                var extent = SIMD2(UInt32(width), UInt32(height))
                encoder.setBytes(&extent, length: MemoryLayout.size(ofValue: extent), index: 2)
            }
        }
        dispatch(volume, on: buffer, width: width, height: height) { encoder in
            bind(encoder)
            encoder.setTexture(image, index: 0)
        }
    }
    atlas.pixels.withUnsafeMutableBytes {
        image.getBytes($0.baseAddress!, bytesPerRow: width * MemoryLayout<Pixel>.stride,
                       from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    }
}

// Y points toward the terminal. The 32 slabs span the full depth of the path.
func checkTransfer() throws {
    let siphon = try pipeline("Siphon", from: volumeLibrary)
    let transfer = try pipeline("Transfer", from: volumeLibrary)
    var atlas = StreamAtlas(device: device)
    let w = atlas.w, h = atlas.h, width = atlas.image.width
    @discardableResult
    func sample(_ pull: Float, path: SIMD2<Float> = [0.34, -0.15],
                viewDistance: Float = 0.6, particles: Bool = true, look: Float = 0, eclipse: Float = 0) -> Float {
        let radius: Float = 0.064
        let distance = simd_length(path)
        let margin = min(1.05 * radius, 0.46 * distance)
        let delta = SIMD3(0, path.x, path.y) / max(margin, 0.000001)
        let params: [Vector] = [[pull, 1.137, radius, 0.55], [path.x, path.y, margin, viewDistance],
                                [1, 0, 0, 0], .zero, Vector(simd_abs(delta) + 2, look), Vector(delta / 2, eclipse)]
        drawStream(params, particles: particles ? siphon : nil, volume: transfer, into: &atlas)
        let pixels = atlas.pixels
        var mass = SIMD2<Float>.zero, first = SIMD2<Float>.zero, second = SIMD2<Float>.zero
        var arrival: Float = 0, total: Float = 0
        let hidden = pull == 0 || pull == 1 || distance < 0.001 || (look == 2 && pull <= 0.09)
        for i in pixels.indices {
            let p = pixels[i]
            precondition(p.x >= 0 && p.x <= 1 && p.y >= 0 && p.y <= 1 &&
                         p.z >= 0 && p.z <= 1 && p.w >= 0 && p.w <= 1, "Invalid transfer RGBA")
            guard p.w > 0 else { continue }
            precondition(!hidden, "Transfer outside its launch and arrival interval")
            total += Float(p.w)
            let row = i / width, layer = i % width / w + 8 * (row / h)
            let y = (Float(row % h) + 0.5) * (path.x + 2 * margin) / Float(h) - margin
            let z = (Float(layer) + 0.5) * (abs(path.y) + 2 * margin) / 32 + min(path.y, 0) - margin
            let u = (path.x * y + path.y * z) / (distance * distance)
            // Compare the open sheet to the narrow throat. The terminal
            // glow spreads out again, so check its arrival independently.
            if (0.95...1.02).contains(u) { arrival += Float(p.w) }
            guard (0.36...0.52).contains(u) || (0.68...0.78).contains(u) else { continue }
            let band = u < 0.6 ? 0 : 1
            let x = (Float(i % w) + 0.5) / Float(w) - 0.5
            let weight = Float(p.w)
            mass[band] += weight
            first[band] += weight * x
            second[band] += weight * x * x
        }
        if hidden { return 0 }
        if pull < 0.2 {
            precondition(total > 0 && arrival == 0, "Stream missed its launch or arrived early")
            return total
        }
        precondition(mass.x > 0, "Missing stream leaving the star")
        if pull < 0.3 {
            precondition(mass.y == 0 && arrival == 0, "Stream reached the terminal before its leading edge")
        } else {
            precondition(mass.y > 0 && arrival > 0, "Stream stopped short of the terminal")
            // Measure transverse spread around each band's own center so
            // a curved path can taper without being mistaken for a wide jet.
            let center = first / mass
            let variance = second / mass - center * center
            precondition(variance.y < 0.75 * variance.x, "Stream did not taper into the marker")
        }
        return mass.x + mass.y
    }
    sample(0.075)
    sample(0.075, look: 2)
    sample(0.16, look: 2)
    checkEclipseColors("flight") { color in
        sample(0.58, look: 2, eclipse: color)
        return atlas.hue
    }
    sample(0.25)
    let bright = sample(0.58)
    let classic = atlas.hue
    sample(0.58, look: 3)
    precondition(simd_distance(classic, atlas.hue) > 0.01, "Magnetar lost its color in flight")
    let dim = sample(0.58, particles: false)
    precondition(bright > dim * 1.01, "Siphon particles contributed no light")
    sample(1)
    sample(0.58, path: [0.0001, -0.35], viewDistance: 0)
    sample(0.82, path: [0.001, -0.003])
    sample(0)
    sample(0.58, path: .zero)

    // In margin units the marker is five units up. Allow three units
    // below the star for the outgoing hand trail in the same atlas.
    for side: Float in [-1, 1] {
        let margin: Float = 0.064 * 1.05
        let bow = SIMD3<Float>(1.5, 0, 0.9) * side
        let lo = simd_min(.zero, bow) - SIMD3<Float>(1, 3, 1)
        let hi = simd_max([0, 5, 0], bow) + 1
        let size = hi - lo, center = (hi + lo) / 2
        let params: [Vector] = [[0.58, 1.137, 0.064, 0.55], [5 * margin, 0, margin, 0],
                                [1, 0, 0, 0], Vector(bow, 0.85), Vector(size, 0), Vector(center, 0)]
        let grid = SIMD3(Float(w), Float(h), 32)
        let cell = (SIMD3<Float>(0, -2.5, 0) - lo) / size * grid
        let packet = (Int(cell.z) / 8 * h + Int(cell.y)) * width + Int(cell.z) % 8 * w + Int(cell.x)
        drawStream(params, particles: nil, packet: packet, volume: transfer, into: &atlas)
        let sheet = atlas.pixels
        drawStream(params, particles: siphon, volume: transfer, into: &atlas)
        precondition(sheet[packet].w > 0.1 && atlas.pixels[packet].w == 0, "Transfer culled or retained the hand trail")

        // Subtract the sheet to isolate particle light. Both layers must
        // turn with the flick in X and Z and then meet at the marker.
        var mass = SIMD2<Float>.zero, error = SIMD2<Float>.zero
        var arrival = SIMD2<Float>.zero, miss = SIMD2<Float>.zero
        for i in sheet.indices where sheet[i].w > 0 || atlas.pixels[i].w > 0 {
            let row = i / width, layer = i % width / w + 8 * (row / h)
            let index = SIMD3(Float(i % w), Float(row % h), Float(layer))
            let p = lo + (index + 0.5) / grid * size
            let u = p.y / 5
            let base = Float(sheet[i].w)
            let weight = SIMD2(base, max(0, Float(atlas.pixels[i].w) - base))
            let cross = SIMD2(p.x, p.z)
            if (0.2...0.8).contains(u) {
                mass += weight
                error += weight * simd_distance(cross, SIMD2(bow.x, bow.z) * (4 * u * (1 - u)))
            } else if (0.97...1.02).contains(u) {
                arrival += weight
                miss += weight * simd_length(cross)
            }
        }
        precondition(mass.min() > 0 && (error / mass).max() < 0.4, "Sheet or particles cut across the flick")
        precondition(arrival.min() > 0 && (miss / arrival).max() < 0.3, "Curved transfer missed the marker")
    }

    func star(_ pull: Vector) -> Projection {
        Projection(render(time: 1.137, energy: 0.55, palette: 1, pull: pull))
    }
    let right = star([1, 0, 0, 0.5])
    let left = star([-1, 0, 0, 0.5])
    let late = star([1, 0, 0, 0.86])
    precondition(right.change(from: left) > 0.05 && late.brightness < 0.5 * right.brightness,
                 "Solar star ignored release direction or did not drain")
}
try checkTransfer()

func checkSolarImpact() throws {
    // Metal exports the stitchable function separately from compute kernels.
    guard let kernel = volumeLibrary.makeFunction(name: "slzVoiceImpact"),
          let ripple = volumeLibrary.makeFunction(name: "slzSolarImpact") else { fatalError("Missing impact shader") }
    let descriptor = MTLComputePipelineDescriptor()
    descriptor.computeFunction = kernel
    let linked = MTLLinkedFunctions()
    linked.functions = [ripple]
    descriptor.linkedFunctions = linked
    let impact = try device.makeComputePipelineState(descriptor: descriptor, options: [], reflection: nil)
    let ticks = 101
    let styles = solarLooks.indices.map { SIMD2(Float($0), 0) } + eclipsePalettes.dropFirst().map { SIMD2(2, $0) }
    for size: SIMD2<Float> in [[680, 510], [1480, 920]] {
        let w = size.x, h = size.y
        // Follow both edges two points inside the rounded window.
        let corner: Float = 20 - 18 / sqrt(2)
        let left: [SIMD2<Float>] = [[w/4, h-2], [corner, h-corner], [2, h/2],
                                    [corner, corner], [w/4, 2], [w/2, 2]]
        let edges = left + left.map { SIMD2(w - $0.x, $0.y) }
        // Probe the expanding rim away from the stationary marker glow.
        let local = (20...40).map { SIMD2(w/2 + Float($0 * 2), h - 80) }
        let points = edges + [SIMD2(w/2, h-80)] + local
        let length = points.count * ticks * styles.count * MemoryLayout<Pixel>.stride
        guard let output = device.makeBuffer(length: length, options: .storageModeShared) else { fatalError("Impact buffer") }
        run { buffer in
            dispatch(impact, on: buffer, width: ticks, height: points.count, depth: styles.count) { encoder in
                encoder.setBuffer(output, offset: 0, index: 0)
                ([size] + points).withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
                styles.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 2) }
            }
        }
        let pixels = output.contents().assumingMemoryBound(to: Pixel.self)
        var hues = [SIMD3<Float>]()
        for (index, style) in styles.enumerated() {
            let name = solarLooks[Int(style.x)]
            var color = SIMD3<Float>.zero
            let signals = points.indices.map { i in
                (0..<ticks).map { tick -> Float in
                    let p = pixels[(index * points.count + i) * ticks + tick]
                    precondition(all(p .>= 0) && p.max() <= p.w && p.w <= 1, "Invalid premultiplied impact color")
                    if tick < 44 || tick == 100 { precondition(p == .zero, "Impact visible outside the flight") }
                    color += SIMD3(Float(p.x), Float(p.y), Float(p.z))
                    return Float(p.w)
                }
            }
            hues.append(simd_normalize(color))
            let near = signals.suffix(local.count).map { $0[48] }.max()!
            let far = signals.prefix(edges.count).map { $0[48] }.max()!
            precondition(near > 0.2 && far < near * 0.1, "\(name) first contact failed to stay near the marker")
            for start in [0, left.count] {
                let peaks = signals[start..<(start + left.count)].map { signal -> Int in
                    let peak = signal.max()!
                    precondition(peak > 0.05, "\(name) skipped part of the window edge")
                    return signal.firstIndex(of: peak)!
                }
                precondition(zip(peaks, peaks.dropFirst()).allSatisfy(<) && (90...98).contains(peaks.last!),
                             "\(name) failed to travel around the window to top center")
            }
        }
        precondition(simd_distance(hues[0], hues[3]) > 0.01, "Magnetar lost its color at impact")
        checkEclipseColors("impact") { hues[styles.firstIndex(of: SIMD2(2, $0))!] }
    }
}
try checkSolarImpact()

// Isolate the reflected texture by subtracting the same frame with empty
// slabs. Diffuse light alone must never satisfy the mirror checks.
func checkSolarGlass() throws {
    let glass = try pipeline("Glass", from: volumeLibrary)
    let width = 192, height = 120
    let surface: Vector = [0.64, 0.40, 0.105, 0.064]
    let star = SIMD3<Float>(0.036, 0.134, 0.188)
    let eye = SIMD3<Float>(star.x, star.y, 0.72)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = .shaderWrite
    guard let output = device.makeTexture(descriptor: descriptor) else { fatalError("Missing glass target") }

    func atlas(_ layers: [(Int, Pixel)], rows: Int = 6) -> MTLTexture {
        let grid = Atlas(device: device, tile: 32, rows: rows, knots: [0, 1])
        let image = grid.texture
        var pixels = [Pixel](repeating: .zero, count: image.width * image.height)
        for (layer, color) in layers {
            for y in 8..<24 {
                let row = grid.rowOffset(y, layer)
                for x in 8..<24 { pixels[row+x] = color }
            }
        }
        pixels.withUnsafeBytes {
            image.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                          withBytes: $0.baseAddress!, bytesPerRow: image.width * MemoryLayout<Pixel>.stride)
        }
        return image
    }
    let empty = atlas([])
    let stream = atlas([(15, [1, 0.6, 0.1, 1]), (16, [1, 0.6, 0.1, 1])], rows: 4)
    func frame(_ core: MTLTexture, _ camera: SIMD3<Float>, trail: Bool = false, pull: Float = 0,
               basis: simd_float3x3 = matrix_identity_float3x3, eclipse: Float = 0) -> [SIMD3<Float>] {
        let params: [Vector] = [
            surface, Vector(star, pull), Vector(camera, 0.5),
            Vector(basis[0], 1), Vector(basis[1], 0), Vector(basis[2], 0),
            [0.10, -0.07, -0.06, 0], trail ? [0.08, 0.18, 0.05, 0] : .zero, [1, 0, 0, 1], Vector(star, eclipse)
        ]
        run { buffer in
            dispatch(glass, on: buffer, width: width, height: height) { encoder in
                params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
                encoder.setTexture(core, index: 0)
                encoder.setTexture(stream, index: 1)
                encoder.setTexture(output, index: 2)
            }
        }
        var pixels = [Pixel](repeating: .zero, count: width * height)
        pixels.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: width * MemoryLayout<Pixel>.stride,
                            from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return pixels.map { p in
            precondition(all(p .>= 0) && p.max().isFinite && p.w <= 1, "Invalid reflection RGBA")
            if pull == 1 { precondition(p == .zero, "Reflection outlived the flight") }
            return emission(p)
        }
    }
    // Isolate the moving pool of light from the star's reflected image.
    checkEclipseColors("glass spill") { color in
        simd_normalize(frame(empty, eye, eclipse: color).reduce(.zero, +))
    }
    // Two contrasting opaque layers at z = ±0.3125. The mirror sees
    // the negative slab first, the opposite order from the direct view.
    let near: (Int, Pixel) = (16, [1, 0, 0, 1]), far: (Int, Pixel) = (31, [0, 0, 1, 1])
    let both = frame(atlas([near, far]), eye)
    func error(_ reference: [SIMD3<Float>]) -> Float {
        zip(both, reference).reduce(0) { $0 + simd_distance($1.0, $1.1) }
    }
    precondition(error(frame(atlas([near]), eye)) < 0.1 * error(frame(atlas([far]), eye)),
                 "Mirror failed to reverse slab occlusion")

    func center(_ core: MTLTexture, _ camera: SIMD3<Float>, trail: Bool = false) -> SIMD2<Float> {
        let blank = frame(empty, camera)
        let image = frame(core, camera, trail: trail)
        var moment = SIMD2<Float>.zero, total: Float = 0
        for i in image.indices {
            let weight = simd_distance(image[i], blank[i])
            moment += weight * SIMD2(Float(i % width), Float(i / width))
            total += weight
        }
        precondition(total > 0, "No reflected volume")
        let uv = (moment / total + 0.5) / SIMD2(Float(width), Float(height))
        return (uv - 0.5) * SIMD2(surface.x, -surface.y) + SIMD2(0, surface.z)
    }
    let core = atlas([(23, [1, 1, 1, 1]), (24, [1, 1, 1, 1])])
    for offset: Float in [-0.16, 0.16] {
        let camera = eye + SIMD3(offset, 0.5 * offset, 0)
        let expected = (star * camera.z + camera * star.z) / (camera.z + star.z)
        precondition(simd_distance(center(core, camera), SIMD2(expected.x, expected.y)) < 0.007,
                     "Reflection missed the eye-to-virtual-star ray")
    }
    let reflected = center(empty, eye, trail: true) - SIMD2(star.x, star.y)
    precondition(reflected.x > 0.04 && reflected.y < -0.03, "Stream reflection lost its offset")
    // Even a ray parallel to the stack sees the central two slabs.
    let side = simd_float3x3(simd_quatf(angle: .pi / 2, axis: [0, 1, 0]))
    let edge = frame(core, eye, basis: side)
    let background = frame(empty, eye, basis: side)
    precondition(zip(edge, background).contains { simd_distance($0, $1) > 0.2 },
                 "The reflection vanished at a grazing angle")
    _ = frame(core, eye, trail: true, pull: 1)
}
try checkSolarGlass()

func checkSolarFootlight() throws {
    let lamp = try pipeline("Footlight", from: volumeLibrary)
    let n = 128
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float, width: n, height: n, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = .shaderWrite
    guard let output = device.makeTexture(descriptor: descriptor) else { fatalError("Missing footlight target") }
    func field(_ time: Float, eclipse: Float = 0) -> (projection: Projection, hue: SIMD3<Float>) {
        _ = render(time: time, energy: 0.45, palette: 1, look: 2, eclipse: eclipse)
        run { buffer in
            dispatch(lamp, on: buffer, width: n, height: n) { encoder in
                let axes = matrix_identity_float3x3
                var basis = simd_float4x3(columns: (axes[0], axes[1], axes[2], [eclipse, 0, 0]))
                encoder.setBytes(&basis, length: MemoryLayout.size(ofValue: basis), index: 0)
                encoder.setTexture(sourceGrid, index: 0)
                encoder.setTexture(output, index: 1)
            }
        }
        var pixels = [Pixel](repeating: .zero, count: n * n)
        pixels.withUnsafeMutableBytes {
            output.getBytes($0.baseAddress!, bytesPerRow: n * MemoryLayout<Pixel>.stride,
                            from: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0)
        }
        var inner: Float = 0
        let samples = pixels.enumerated().map { i, p -> Float in
            precondition(all(p .>= 0) && p.max() <= 1 && p.w == 1, "Invalid footlight RGBA")
            let x = i % n, y = i / n
            let value = emission(p).max()
            if min(x, y) == 0 || max(x, y) == n-1 { precondition(value == 0, "Footlight reached its border") }
            if max(abs(x - n/2), abs(y - n/2)) < n/4 { inner += value }
            return value
        }
        precondition(inner > 0.05 * Float(n*n/4), "Footlight failed to illuminate the center")
        let light = pixels.reduce(SIMD3<Float>.zero) { $0 + emission($1) }
        return (Projection(samples: samples), simd_normalize(light))
    }
    let first = field(1.137)
    precondition(field(1.637).projection.change(from: first.projection) > 0.0001, "Footlight ignored the moving gas")
    checkEclipseColors("desk light") { $0 == 0 ? first.hue : field(1.137, eclipse: $0).hue }
}
try checkSolarFootlight()

// Freeze a right-hand pinch. Speech may brighten the two fingers but
// must never move their tracked silhouettes.
func checkSolarFingertips() throws {
    let fingers = try pipeline("Fingertips", from: volumeLibrary)
    let sides = 24, perDigit = sides * 22
    struct Vertex {
        let position: SIMD3<Float>
        let uv: SIMD2<Float>
    }
    precondition(MemoryLayout<Vertex>.stride == 32)
    func frame(power: Float = 0, pulse: Float = 0, birth: Float = 1, offset: Float = 0,
               source: MTLTexture = clearGrid) -> [Vertex] {
        let pose: [Vector] = [
            [0, -0.010, 0.002, 0.011], [0.022, -0.019, 0.004, 0], [0.045, -0.025, 0.010, 0],
            [0, 0.010, -0.002, 0.0095], [0.021, 0.023, -0.004, 0], [0.045, 0.021, 0.004, 0]
        ]
        let params = [Vector(0.45, power, pulse, birth)] + pose.map { $0 + Vector(offset, 0, 0, 0) }
        run { buffer in
            dispatch(fingers, on: buffer, width: 2 * perDigit) { encoder in
                var basis = matrix_identity_float3x3
                encoder.setBuffer(vertices, offset: 0, index: 0)
                params.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
                encoder.setBytes(&basis, length: MemoryLayout.size(ofValue: basis), index: 2)
                encoder.setTexture(source, index: 0)
            }
        }
        let data = vertices.contents().assumingMemoryBound(to: Vertex.self)
        let samples = Array(UnsafeBufferPointer(start: data, count: 2 * perDigit))
        for v in samples {
            precondition(simd_length(v.position) < 0.1 + offset && (0...1).contains(v.uv.x) && v.uv.y == 0.5,
                         "Invalid fingertip position or heat")
        }
        return samples
    }
    let quiet = frame(), speech = frame(power: 0.6), onset = frame(power: 0.6, pulse: 1)
    let distant = frame(power: 0.6, offset: 0.09)
    let flare = frame(source: constantGrid([3, 3, 3, 1], side: 2))
    precondition(quiet.map(\.position) == speech.map(\.position) && speech.map(\.position) == onset.map(\.position),
                 "Speech displaced the fingertip mesh")
    precondition(simd_distance(quiet[0].position, quiet[perDigit].position) > 0.015, "Coincident fingertip meshes")
    for start in [0, perDigit] {
        func heat(_ frame: [Vertex]) -> Float {
            frame[start..<(start + perDigit)].reduce(0) { $0 + $1.uv.x }
        }
        let idle = heat(quiet), speaking = heat(speech)
        precondition(idle > 0 && speaking > idle && heat(onset) > speaking, "Missing speech-driven finger spill")
        precondition(heat(flare) > idle, "Fingertips ignored the surrounding plasma between syllables")
        precondition(heat(distant) < speaking, "Fingertip spill ignored distance from the star")
        let pad = quiet[(start + 6*sides)..<(start + 7*sides)].sorted { $0.position.z < $1.position.z }
        precondition(pad.first!.uv.x == 0 && pad.last!.uv.x > 0, "Fingertip spill failed to face the viewer")
        let end = start + perDigit - sides
        precondition(simd_distance(quiet[start].position, quiet[end].position) > 0.025 &&
                     quiet[end..<(end + sides)].allSatisfy { $0.uv.x == 0 }, "Missing fingertip stem fade")
    }
    precondition(frame(power: 1, pulse: 1, birth: 0).allSatisfy { $0.uv.x == 0 }, "Fingers lit before ignition")
}
try checkSolarFingertips()

func checkSolarWake() throws {
    let peel = try pipeline("Peel", from: volumeLibrary)
    let wake = try pipeline("Wake", from: volumeLibrary)
    var atlas = StreamAtlas(device: device)
    let w = atlas.w, h = atlas.h, width = atlas.image.width
    var taper = SIMD2<Float>.zero

    // Equal angular steps on an arc give equal path lengths. Both ends
    // lie on Y, while the middle bows out in X and toward the viewer.
    func trail(length: Float = 4.5, side: Float = 1, time: Float = 1.137, strength: Float = 1,
               returning: Float = 0, eye: Float = 0, stretch: Float = 0,
               particles: Bool = true, look: Float = 0, eclipse: Float = 0) -> (rows: [Float], radius: Float) {
        let angle: Float = 0.85
        let arm = length / (2 * angle)
        let bend = SIMD2<Float>(0.8, 0.6) * side
        let span = 2 * arm * sin(angle)
        let points: [SIMD3<Float>] = (0..<20).map { i in
            let t = angle * (2 * Float(i) / 19 - 1)
            let offset = bend * (arm * (cos(t) - cos(angle)))
            return SIMD3(offset.x, arm * (sin(t) + sin(angle)), offset.y)
        }
        let lo = points.reduce(.zero, simd_min), hi = points.reduce(.zero, simd_max)
        let size = hi - lo + 1.76, center = (hi + lo) * 0.5
        let params: [Vector] = [[time, 0.45, strength, returning], Vector(size, eye), Vector(center, length),
                                [1, 0, 0, 0], [0, 1, 0, look], [0, 0, 1, eclipse]]
        let strain = stretch > 0 ? Vector(-simd_normalize(points[1]), stretch) : .zero
        let uniforms = params + points.map { Vector($0, 0) } + [strain]
        drawStream(uniforms, particles: particles ? peel : nil, volume: wake, into: &atlas)
        var rows = [Float](repeating: 0, count: h)
        if strength == 0 {
            precondition(atlas.pixels.allSatisfy { $0 == .zero }, "A stationary hand left a visible trail")
            return (rows, 0)
        }

        var layers = [Float](repeating: 0, count: 32)
        var middle = SIMD2<Float>.zero, mass = SIMD2<Float>.zero, spread = SIMD2<Float>.zero
        var moment: Float = 0
        // Sample across every layer without synchronizing with the tile width.
        for i in stride(from: 0, to: atlas.pixels.count, by: 5) {
            let pixel = atlas.pixels[i]
            let weight = (Float(pixel.x) + Float(pixel.y) + Float(pixel.z)) * Float(pixel.w)
            precondition(weight.isFinite && weight >= 0 && pixel.w >= 0 && pixel.w <= 1, "Invalid trail RGBA")
            guard weight > 0 else { continue }
            let column = i % width, row = i / width, layer = column / w + 8 * (row / h)
            let cell = SIMD3(Float(column % w), Float(row % h), Float(layer))
            let p = center + size * ((cell + 0.5) / SIMD3(Float(w), Float(h), 32) - 0.5)
            rows[row % h] += weight
            moment += weight * simd_length(p)
            let u = p.y / span
            let cross = SIMD2(p.x, p.z)
            if (0.42...0.58).contains(u) {
                layers[layer] += weight
                middle += weight * cross
            }
            // Remove the bend before comparing widths on either side of the arc.
            guard (0.19...0.32).contains(u) || (0.68...0.81).contains(u) else { continue }
            let band = u < 0.5 ? 0 : 1
            let t = p.y / arm - sin(angle)
            let offset = bend * (arm * (sqrt(1 - t*t) - cos(angle)))
            spread[band] += weight * simd_length_squared(cross - offset)
            mass[band] += weight
        }
        let total = rows.reduce(0, +)
        if returning == 0 && particles {
            let mid = layers.reduce(0, +)
            precondition(mid > 0 && layers.filter { $0 > 0.01 * mid }.count >= 3, "Hand trail lost depth")
            precondition((side * middle / mid).min() > 0.32, "Hand trail cut across the bend")
            precondition(mass.min() > 0, "Hand trail stopped short of its tail")
            taper += spread / mass
        }
        return (rows, total > 0 ? moment / total : 0)
    }

    let moving = trail()
    let first = Projection(samples: moving.rows)
    let later = Projection(samples: trail(time: 1.437).rows)
    precondition(later.change(from: first) > 0.01, "Hand trail stopped flowing")
    _ = trail(side: -1, eye: 7.5, stretch: 1)
    // Average over phases and bends so a winding strand can flare locally.
    precondition(taper.y < 0.8 * taper.x, "Hand trail failed to taper")
    let dim = trail(particles: false)
    precondition(first.brightness > 1.01 * dim.rows.reduce(0, +), "Peeling particles contributed no light")
    let returning = trail(length: 1.9, returning: 0.7)
    precondition(returning.radius > 0 && returning.radius < 0.75 * moving.radius, "Trail failed to return to the star")
    _ = trail(strength: 0)
    precondition(trail().rows == moving.rows, "Hand trail retained particles from a previous stroke")
    let classic = atlas.hue
    _ = trail(look: 3)
    precondition(simd_distance(classic, atlas.hue) > 0.01, "Magnetar lost its color in the hand trail")
    checkEclipseColors("hand trail") { color in
        _ = trail(look: 2, eclipse: color)
        return atlas.hue
    }

    // Compare light on each side of the disk at a frozen solar timestamp.
    func impact(_ side: Float) -> SIMD2<Float> {
        let view = Projection(render(time: 1.137, energy: 0.45, palette: 1, impact: [side, 0, 0, abs(side)]))
        let width = Int(sqrt(Double(view.distribution.count)))
        var light = SIMD2<Float>.zero
        for (i, sample) in view.distribution.enumerated() {
            light[i % width < width / 2 ? 0 : 1] += sample
        }
        return light * view.brightness
    }
    let still = impact(0), left = impact(-1), right = impact(1)
    precondition(left.x > 1.001 * max(still.x, right.x) && right.y > 1.001 * max(still.y, left.y),
                 "Returning plasma did not heat the corresponding side of the star")
}
try checkSolarWake()

// Watch only the central third from 20 cm. Smooth motion accumulates over
// consecutive frames, while flicker reverses or decorrelates at each step.
let closeViews = (0...8).map { tick in
    Projection(render(time: 2 + Float(tick) / 90, energy: 0.6, perspective: 0.32), extent: 0.35)
}
let changes = zip(closeViews, closeViews.dropFirst()).map { $0.change(from: $1) }
let twoSteps = zip(closeViews, closeViews.dropFirst(2)).map { $0.change(from: $1) }
let motion = changes.reduce(0, +) / Float(changes.count)
let persistence = twoSteps.reduce(0, +) / Float(twoSteps.count) / motion
precondition(motion > 0.0003 && changes.max()! < 3 * motion, "Plasma core stalled or jumped")
precondition(persistence > 1.2, "Close-up motion flickered instead of traveling: \(persistence)")
print("PASS: Metal wake bounds, UVs, arrival, corona occlusion, volume bounds, opposing views, stereo disparity, moving light, continuous motion, syllable waves and inertia")
print("PASS: three Plasma shapes, five colors, stream sparsity, replay, motion, excitation, absorption, Solar ignition, stretch and flares")
print("PASS: Solar release direction, depletion, stream taper, axial and short paths, arrival and impact ripple")
print("PASS: Solar hand trail depth, path, taper, motion, return and clearing")
print("PASS: Solar look separation, speech response, continuous motion and color through impact")
print("PASS: Eclipse palette separation during speech, hand motion, glass spill, flight and impact")
print("PASS: Eclipse compression, discharge, recoil, rewind and launch timing")
print("PASS: Eclipse glass occlusion, parallax, stream placement and clearing")
print("PASS: Eclipse footlight falloff and flow")
print("PASS: Eclipse fingertip geometry, voice response, range and fade")
print("Close-up 90 Hz mean change \(motion), two-frame / one-frame change \(persistence)")
