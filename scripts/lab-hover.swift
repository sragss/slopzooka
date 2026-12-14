import AppKit

/// Calibrate each simulator capture independently. All pixel coordinates below
/// have their origin at the top left, as do the lab's SwiftUI measurements.
struct ProbeFrame {
    struct MissingMarker: LocalizedError, CustomStringConvertible {
        let color: String
        var description: String { "Missing \(color) calibration square. Check that the entire terminal is visible." }
        var errorDescription: String? { description }
    }

    private let pixels: CGContext
    private let corners: [CGPoint]
    private let window: CGSize
    var size: CGSize { CGSize(width: pixels.width, height: pixels.height) }

    private struct Failure: LocalizedError, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
        var errorDescription: String? { description }
    }

    init(url: URL, window: CGSize) throws {
        guard window.width > 20, window.height > 20,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure("Cannot decode simulator screenshot") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        pixels = context
        self.window = window
        corners = try Self.markers(in: context, window: window)
    }

    // Match square patches rather than averaging all similarly colored pixels
    // in the room. Solid runs on adjacent scanlines form one candidate.
    private static func markers(in image: CGContext, window: CGSize) throws -> [CGPoint] {
        let bytes = image.data!.assumingMemoryBound(to: UInt8.self)
        var patches = [[CGRect]](repeating: [], count: 4)
        func color(_ offset: Int) -> Int {
            let r = bytes[offset], g = bytes[offset + 1], b = bytes[offset + 2]
            if r > 205 && g < 145 && b > 205 { return 0 } // magenta
            if r < 145 && g > 205 && b > 205 { return 1 } // cyan
            if r > 205 && g > 205 && b < 145 { return 2 } // yellow
            if r < 145 && g > 205 && b < 145 { return 3 } // green
            return -1
        }
        for y in 0..<image.height {
            var x = 0
            let row = y * image.bytesPerRow
            while x < image.width {
                let index = color(row + x * 4)
                let start = x
                x += 1
                if index < 0 { continue }
                while x < image.width && color(row + x * 4) == index { x += 1 }
                guard (5...64).contains(x - start) else { continue }
                let line = CGRect(x: start, y: y, width: x - start, height: 1)
                if let i = patches[index].lastIndex(where: {
                    $0.maxY == line.minY && abs($0.midX - line.midX) < 3 && abs($0.width - line.width) < 5
                }) {
                    patches[index][i] = patches[index][i].union(line)
                } else {
                    patches[index].append(line)
                }
            }
        }
        let labels = ["magenta", "cyan", "yellow", "green"]
        let squares = try patches.enumerated().map { i, group -> CGRect in
            let matches = group.filter { $0.height >= 5 && abs($0.width - $0.height) <= 5 }
            guard !matches.isEmpty else { throw MissingMarker(color: labels[i]) }
            guard matches.count == 1 else { throw Failure("Expected one \(labels[i]) calibration square, found \(matches.count)") }
            return matches[0]
        }
        let points = squares.map { CGPoint(x: $0.midX, y: $0.midY) }
        let a = points[0], b = points[1], c = points[2], d = points[3]
        let sx = (b.x - a.x) / (window.width - 20), sy = (c.y - a.y) / (window.height - 20)
        guard sx > 0, sy > 0, abs(sx / sy - 1) < 0.04,
              max(abs(a.y - b.y), abs(c.y - d.y), abs(a.x - c.x), abs(b.x - d.x)) <= 5,
              squares.allSatisfy({ abs($0.width - 12 * sx) < 4 && abs($0.height - 12 * sy) < 4 })
        else { throw Failure("Unexpected window scale or skew in simulator. Reset its viewpoint and retry.") }
        return points
    }

    func project(_ point: CGPoint) -> CGPoint {
        let u = (point.x - 10) / (window.width - 20), v = (point.y - 10) / (window.height - 20)
        func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        return mix(mix(corners[0], corners[1], u), mix(corners[2], corners[3], u), v)
    }

    // The simulator's horizontal field of view is 90°. Both axes use
    // half the image width as focal length. Gaze points up and along -Z.
    func gaze(at point: CGPoint) throws -> CGVector {
        let pixel = project(point)
        guard abs(size.width / size.height - 16.0 / 9.0) < 0.01,
              CGRect(origin: .zero, size: size).contains(pixel)
        else { throw Failure("Unsupported simulator camera or offscreen gaze target") }
        let focal = size.width / 2
        return CGVector(dx: (pixel.x - focal) / focal, dy: (size.height / 2 - pixel.y) / focal)
    }

    func compare(hover: ProbeFrame, target: CGRect, output: URL) throws -> [String: Any] {
        guard size == hover.size, window == hover.window,
              zip(corners, hover.corners).allSatisfy({ hypot($0.x - $1.x, $0.y - $1.y) <= 1.5 })
        else { throw Failure("Simulator window moved between hover captures") }
        let center = project(CGPoint(x: target.midX, y: target.midY))
        let scale = (project(CGPoint(x: target.maxX, y: target.midY)).x - center.x) / (target.width / 2)
        let radius = scale * target.width / 2
        let bounds = CGRect(origin: center, size: .zero).insetBy(dx: -radius - scale * 20, dy: -radius - scale * 20).integral
        guard radius >= 8, abs(target.width - target.height) < 1, CGRect(origin: .zero, size: size).contains(bounds)
        else { throw Failure("Missing or clipped circular hover target") }
        let before = pixels.data!.assumingMemoryBound(to: UInt8.self)
        let after = hover.pixels.data!.assumingMemoryBound(to: UInt8.self)
        var inside = 0.0, changed = 0.0, bright = 0.0, outside = 0.0, noise = 0.0
        var count = 0.0, sumX = 0.0, sumY = 0.0
        for y in Int(bounds.minY)..<Int(bounds.maxY) {
            for x in Int(bounds.minX)..<Int(bounds.maxX) {
                let i = y * pixels.bytesPerRow + x * 4
                let start = Int(before[i]) + Int(before[i + 1]) + Int(before[i + 2])
                let end = Int(after[i]) + Int(after[i + 1]) + Int(after[i + 2])
                let delta = Double(end - start) / 3
                let dx = Double(x) + 0.5 - center.x, dy = Double(y) + 0.5 - center.y
                let distance = hypot(dx, dy) / radius
                if distance <= 1 {
                    inside += 1
                    bright += delta
                    if delta >= 6 { changed += 1 }
                } else if distance >= 1.2 {
                    outside += 1
                    if abs(delta) >= 6 { noise += 1 }
                }
                if delta >= 6 && distance <= 1.2 {
                    count += 1
                    sumX += dx
                    sumY += dy
                }
            }
        }
        try writePair(hover, bounds, output)
        let coverage = changed / inside, background = noise / outside
        let offset = hypot(sumX, sumY) / max(count, 1) / scale
        let ratio = count / inside
        // Ambient motion cannot prove absence of hover for an outside sample.
        guard background < 0.15 else { throw Failure("Too much of the surrounding scene changed to isolate hover") }
        let hovered = coverage > 0.25 && bright / inside > 4
        // Allow antialiasing and a slight lift. A square enclosing the expected
        // circle brightens about 20% extra even inside the 1.2-radius crop.
        let aligned = hovered && coverage > 0.8 && ratio < 1.18 && offset < max(3, target.width * 0.06)
        return ["hovered": hovered, "aligned": aligned, "coverage": coverage,
                "outsideChanged": background, "meanBrightening": bright / inside,
                "changedAreaRatio": ratio, "centerOffsetPt": offset]
    }

    private func writePair(_ hover: ProbeFrame, _ bounds: CGRect, _ output: URL) throws {
        let side = 320
        guard let panel = CGContext(data: nil, width: side * 2 + 8, height: side, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: pixels.colorSpace!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure("Cannot create hover preview") }
        panel.interpolationQuality = .high
        for (index, image) in [pixels, hover.pixels].enumerated() {
            guard let crop = image.makeImage()?.cropping(to: bounds) else { throw Failure("Cannot crop hover target") }
            panel.draw(crop, in: CGRect(x: index * (side + 8), y: 0, width: side, height: side))
        }
        guard let result = panel.makeImage(),
              let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
        else { throw Failure("Cannot encode hover preview") }
        try png.write(to: output, options: .atomic)
    }
}
