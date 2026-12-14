import CoreGraphics
import Foundation
import ImageIO

// Use exact channel values and integer edges so antialiasing cannot create
// additional differences. Odd image dimensions exercise the final pixel.
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for sample in ["base", "noise", "dot", "corner", "shift", "shade", "narrow", "speckled", "tile"] {
    let width = sample == "narrow" ? 190 : 191
    let height = 127
    let left = sample == "shift" ? 32 : 31
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        for x in 0..<width {
            let missing = sample == "corner" && x == 31 && y == 23
            var level = (left..<160).contains(x) && (23..<104).contains(y) && !missing ? 144 : 72
            if (sample == "noise" || sample == "speckled") && (13 * x + y) % 19 == 0 {
                level += x.isMultiple(of: 2) ? 2 : -2
            }
            if (sample == "dot" || sample == "speckled") && x == width - 1 && y == height - 1 { level = 255 }
            if sample == "tile" && x < 8 && y < 8 { level += 1 }
            if sample == "shade" { level += 2 }
            let offset = (y * width + x) * 4
            for channel in 0..<3 { bytes[offset + channel] = UInt8(level) }
            bytes[offset + 3] = 255
        }
    }
    let url = dir.appendingPathComponent(sample + ".png")
    let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(writer, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(writer))
}
