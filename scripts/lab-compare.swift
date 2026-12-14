import CoreGraphics
import Foundation
import ImageIO

// Draw each pair at the same scale. Preserve the unmodified screenshots for
// inspection. The simulator crop is only for viewing, never for measurements.
enum ComparisonError: Error { case image(String), render, encode, focusTooLarge }

func load(_ path: String) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ComparisonError.image(path) }
    return image
}

func canvas(width: Int, height: Int) throws -> CGContext {
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw ComparisonError.render
    }
    return context
}

func savePNG(_ context: CGContext, to output: String) throws {
    guard let result = context.makeImage(),
          let writer = CGImageDestinationCreateWithURL(URL(fileURLWithPath: output) as CFURL, "public.png" as CFString, 1, nil)
    else { throw ComparisonError.encode }
    CGImageDestinationAddImage(writer, result, nil)
    guard CGImageDestinationFinalize(writer) else { throw ComparisonError.encode }
}

struct Difference: Encodable {
    let pixels: Int
    let maxDelta: Int
    let changed: Bool
    let detail: [Int]?
}

// Compare every pixel before cropping or downsampling. Ignore tiny rendering
// fluctuations, but retain a single contrasting pixel or a subtle local tint.
func difference(_ a: CGImage, _ b: CGImage) throws -> Difference {
    guard a.width == b.width, a.height == b.height else { throw ComparisonError.render }
    let width = a.width, height = a.height
    func rgba(_ image: CGImage) throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ComparisonError.render }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }
    let lhs = try rgba(a), rhs = try rgba(b)
    defer { withExtendedLifetime((lhs, rhs)) {} }
    let before = lhs.data!.assumingMemoryBound(to: SIMD4<UInt8>.self)
    let after = rhs.data!.assumingMemoryBound(to: SIMD4<UInt8>.self)
    var pixels = 0, peak = 0
    var bounds = CGRect.null
    // A shift of one level on average in any channel over an 8x8 tile
    // matters even when no single pixel crosses the noise threshold.
    for y in stride(from: 0, to: height, by: 8) {
        for x in stride(from: 0, to: width, by: 8) {
            var sum = SIMD4<Int32>.zero
            var tilePeak = 0
            for row in y..<min(y + 8, height) {
                let start = row * width
                for i in (start + x)..<(start + min(x + 8, width)) where before[i] != after[i] {
                    let d = SIMD4<Int32>(truncatingIfNeeded: after[i]) &- SIMD4<Int32>(truncatingIfNeeded: before[i])
                    sum &+= d
                    tilePeak = max(tilePeak, Int(d.max()), -Int(d.min()))
                    pixels += 1
                }
            }
            peak = max(peak, tilePeak)
            if tilePeak > 2 || sum.max() >= 64 || sum.min() <= -64 {
                bounds = bounds.union(CGRect(x: x, y: y, width: 8, height: 8))
            }
        }
    }
    // Include context around a small change. A scattered one is easier to
    // see in the normal preview. Speckle outside significant tiles is ignored.
    var detail: [Int]?
    if !bounds.isNull && max(bounds.width, bounds.height) <= 152 {
        let rect = bounds.insetBy(dx: -20, dy: -20).intersection(CGRect(x: 0, y: 0, width: width, height: height))
        detail = [rect.minX, rect.minY, rect.width, rect.height].map(Int.init)
    }
    return Difference(pixels: pixels, maxDelta: peak, changed: !bounds.isNull, detail: detail)
}

func render(_ images: [CGImage], output: String, terminalWidth: Double, preview: Bool, detail: [Int]? = nil) throws {
    let width = images[0].width
    let height = images[0].height
    guard images.allSatisfy({ $0.width == width && $0.height == height }) else { throw ComparisonError.render }
    var panel = CGRect(x: 0, y: 0, width: width, height: height)
    if let detail {
        guard detail.count == 4, images.count == 2 else { throw ComparisonError.render }
        let crop = CGRect(x: detail[0], y: detail[1], width: detail[2], height: detail[3])
        guard !crop.isEmpty, panel.contains(crop) else { throw ComparisonError.render }
        panel = crop
    } else if terminalWidth > 0 {
        // A fresh simulator places the terminal near the center of its room.
        let fraction = min(1, (terminalWidth + 200) / 2500)
        panel = panel.insetBy(dx: panel.width * (1 - fraction) / 2, dy: panel.height * 0.13).integral
    }
    let scale: CGFloat
    if detail != nil {
        scale = min(8, floor(640 / max(panel.width, panel.height)))
    } else {
        scale = preview ? min(1, 820 / panel.height, (images.count == 1 ? 980 : 720) / panel.width)
                        : min(1, 1280 / panel.width)
    }
    let w = Int(panel.width * scale)
    let h = Int(panel.height * scale)
    let gap = 8
    let imageWidth = w * images.count + gap * (images.count - 1)
    let context = try canvas(width: imageWidth, height: h)
    context.interpolationQuality = detail == nil ? .high : .none
    for (index, image) in images.enumerated() {
        guard let crop = image.cropping(to: panel) else { throw ComparisonError.render }
        context.draw(crop, in: CGRect(x: index * (w + gap), y: 0, width: w, height: h))
    }
    try savePNG(context, to: output)
}

struct FocusJob: Decodable {
    struct Panel: Decodable {
        let source: String
        let rect: [CGFloat]
        let overlay: [CGFloat]?
    }

    let image: String
    let zoom: Int
    let corners: Bool
    let panels: [Panel]

    private func rectangle(_ values: [CGFloat]) throws -> CGRect {
        guard values.count == 4, values[2] > 0, values[3] > 0 else { throw ComparisonError.render }
        return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    func render() throws {
        guard (1...8).contains(zoom), (1...2).contains(panels.count) else { throw ComparisonError.render }
        let scale = CGFloat(zoom)
        let gutter: CGFloat = 6, divider: CGFloat = 18
        var tiles: [(source: CGImage, crop: CGRect, destination: CGRect, overlay: CGRect?)] = []
        var width: CGFloat = 0, height: CGFloat = 0
        for panel in panels {
            let source = try load(panel.source)
            let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
            let region = try rectangle(panel.rect).integral.intersection(bounds)
            guard !region.isNull, !region.isEmpty else { throw ComparisonError.render }
            let overlay = try panel.overlay.map(rectangle)
            let w = corners ? min(region.width, 112) : region.width
            let h = corners ? min(region.height, 112) : region.height
            if width > 0 { width += divider }
            let sides = corners ? [false, true] : [false]
            for bottom in sides {
                for right in sides {
                    let crop = CGRect(x: right ? region.maxX - w : region.minX,
                                      y: bottom ? region.maxY - h : region.minY, width: w, height: h)
                    let target = CGRect(x: width + (right ? w * scale + gutter : 0),
                                        y: bottom ? h * scale + gutter : 0,
                                        width: w * scale, height: h * scale)
                    tiles.append((source, crop, target, overlay))
                }
            }
            width += corners ? w * scale * 2 + gutter : w * scale
            height = max(height, corners ? h * scale * 2 + gutter : h * scale)
        }
        guard width * height <= 24_000_000 else { throw ComparisonError.focusTooLarge }
        let context = try canvas(width: Int(width), height: Int(height))
        context.interpolationQuality = .none
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // CGImage crops start at the top left. Quartz draws from the bottom left.
        for tile in tiles {
            guard let crop = tile.source.cropping(to: tile.crop) else { throw ComparisonError.render }
            var target = tile.destination
            target.origin.y = height - target.maxY
            context.draw(crop, in: target)
            guard let overlay = tile.overlay else { continue }
            let outline = CGRect(x: target.minX + (overlay.minX - tile.crop.minX) * scale,
                                 y: target.maxY - (overlay.maxY - tile.crop.minY) * scale,
                                 width: overlay.width * scale, height: overlay.height * scale)
            context.saveGState()
            context.clip(to: target)
            context.setLineDash(phase: 0, lengths: [6, 4])
            context.setStrokeColor(gray: 0, alpha: 0.8)
            context.stroke(outline, width: 3)
            context.setStrokeColor(red: 0, green: 1, blue: 1, alpha: 1)
            context.stroke(outline, width: 1.5)
            context.restoreGState()
        }
        try savePNG(context, to: image)
    }
}

let mode = CommandLine.arguments.dropFirst().first
let diff = mode == "--diff", review = mode == "--review"
let preview = mode == "--preview" || review
let arguments = Array(CommandLine.arguments.dropFirst(preview || diff ? 2 : 1))
do {
    if mode == "--focus" {
        guard arguments.count == 2 else { throw ComparisonError.render }
        let jobs = try JSONDecoder().decode([FocusJob].self, from: Data(arguments[1].utf8))
        guard !jobs.isEmpty else { throw ComparisonError.render }
        for job in jobs { try autoreleasepool { try job.render() } }
        exit(0)
    }
    let step = diff ? 2 : preview ? 6 : 4
    guard !arguments.isEmpty, arguments.count.isMultiple(of: step) else { throw ComparisonError.render }
    var changes: [Difference] = []
    for offset in stride(from: 0, to: arguments.count, by: step) {
        let before = arguments[offset], after = arguments[offset + 1]
        let images = try (before.isEmpty ? [after] : [before, after]).map(load)
        if diff || review {
            guard images.count == 2 else { throw ComparisonError.render }
            changes.append(try difference(images[0], images[1]))
        }
        if !diff {
            try render(images, output: arguments[offset + 2],
                       terminalWidth: Double(arguments[offset + 3]) ?? 0, preview: preview)
            if preview, images.count == 2 {
                // Sweeps already measured the pair before ranking previews.
                let detail = review ? changes.last?.detail :
                    try JSONDecoder().decode([Int]?.self, from: Data(arguments[offset + 5].utf8))
                if let detail {
                    try render(images, output: arguments[offset + 4], terminalWidth: 0, preview: true, detail: detail)
                }
            }
        }
    }
    if diff || review { FileHandle.standardOutput.write(try JSONEncoder().encode(changes)) }
} catch ComparisonError.focusTooLarge {
    fputs("Focus image exceeds 24 megapixels. Lower the zoom, focus on a smaller region or use corners.\n", stderr)
    exit(1)
} catch {
    fputs("Could not compare lab screenshots. Check image sizes and paths. \(error)\n", stderr)
    exit(1)
}
