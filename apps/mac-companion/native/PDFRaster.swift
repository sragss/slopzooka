import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private func rasterize(_ input: URL, to output: URL) -> Bool {
    guard let document = CGPDFDocument(input as CFURL), !document.isEncrypted, document.numberOfPages > 0 else {
        return false
    }
    for index in 1...min(document.numberOfPages, 24) {
        let saved = autoreleasepool {
            guard let page = document.page(at: index) else { return false }
            let pageBounds = page.getBoxRect(.cropBox)
            let rotated = abs(page.rotationAngle) % 180 == 90
            let width = rotated ? pageBounds.height : pageBounds.width
            let height = rotated ? pageBounds.width : pageBounds.height
            guard width.isFinite, height.isFinite, width > 0, height > 0 else { return false }
            let scale = min(1_280 / width, 1_600 / height)
            let pixelsWide = max(1, Int((width * scale).rounded(.up)))
            let pixelsHigh = max(1, Int((height * scale).rounded(.up)))
            guard let context = CGContext(data: nil, width: pixelsWide, height: pixelsHigh,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            let bounds = CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh)
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(bounds)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            let destination = output.appendingPathComponent("\(index).jpg")
            guard let image = context.makeImage(),
                let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                return false
            }
            CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            return CGImageDestinationFinalize(writer)
        }
        if !saved { return false }
    }
    print(document.numberOfPages)
    return true
}

guard CommandLine.arguments.count == 3,
    rasterize(URL(fileURLWithPath: CommandLine.arguments[1]), to: URL(fileURLWithPath: CommandLine.arguments[2]))
else { exit(1) }
