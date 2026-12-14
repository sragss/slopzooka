import AppKit

@main
struct HoverChecks {
    static func main() throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let preview = dir.appendingPathComponent("pair.png")
        let window = CGSize(width: 320, height: 240)
        let target = CGRect(x: 60, y: 50, width: 60, height: 60)

        // A 1.5x projection with a nonzero origin catches mixing up window points
        // and screenshot pixels. Use the same top-left coordinates as SwiftUI.
        func frame(_ highlight: CGRect? = nil, shift: CGFloat = 0, missing: Bool = false,
                   square: Bool = false, width: Int = 800) throws -> ProbeFrame {
            let c = CGContext(data: nil, width: width, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(gray: 0.3, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: width, height: 450))
            c.translateBy(x: 30 + shift, y: 400)
            c.scaleBy(x: 1.5, y: -1.5)
            let colors: [CGColor] = [
                CGColor(red: 1, green: 0, blue: 1, alpha: 1),
                CGColor(red: 0, green: 1, blue: 1, alpha: 1),
                CGColor(red: 1, green: 1, blue: 0, alpha: 1),
                CGColor(red: 0, green: 1, blue: 0, alpha: 1)
            ]
            for (i, color) in colors.enumerated() where !missing || i != 3 {
                c.setFillColor(color)
                c.fill(CGRect(x: i % 2 == 0 ? 4 : 304, y: i < 2 ? 4 : 224, width: 12, height: 12))
            }
            if let highlight {
                c.setFillColor(CGColor(gray: 0.38, alpha: 1))
                if square { c.fill(highlight) } else { c.fillEllipse(in: highlight) }
            }
            let url = dir.appendingPathComponent("sample.png")
            try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
            return try ProbeFrame(url: url, window: window)
        }

        let rest = try frame()
        let center = rest.project(CGPoint(x: target.midX, y: target.midY))
        precondition(hypot(center.x - 165, center.y - 170) < 0.1)
        let gaze = try rest.gaze(at: CGPoint(x: target.midX, y: target.midY))
        precondition(abs(gaze.dx + 235.0 / 400) < 0.001 && abs(gaze.dy - 55.0 / 400) < 0.001)
        do {
            _ = try frame(width: 560).gaze(at: .zero)
            fatalError("Accepted an unknown camera projection")
        } catch { precondition(error.localizedDescription.contains("camera")) }
        func check(_ sample: ProbeFrame, hovered: Bool, aligned: Bool) throws {
            let report = try rest.compare(hover: sample, target: target, output: preview)
            precondition(report["hovered"] as? Bool == hovered && report["aligned"] as? Bool == aligned,
                         "Unexpected hover measurements \(report)")
        }
        try check(rest, hovered: false, aligned: false)
        try check(frame(target), hovered: true, aligned: true)
        try check(frame(target.offsetBy(dx: 10, dy: 0)), hovered: true, aligned: false)
        try check(frame(target.insetBy(dx: 8, dy: 8)), hovered: true, aligned: false)
        try check(frame(target, square: true), hovered: true, aligned: false)
        do {
            _ = try frame(missing: true)
            fatalError("Accepted a missing calibration marker")
        } catch { precondition(error.localizedDescription.contains("green calibration square")) }
        do {
            _ = try rest.compare(hover: frame(target, shift: 8), target: target, output: preview)
            fatalError("Compared a moving window")
        } catch { precondition(error.localizedDescription.contains("window moved")) }
    }
}
