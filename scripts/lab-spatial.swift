import Foundation

private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

private struct Input: Decodable {
    struct Frame: Decodable {
        let x, y, width, height: CGFloat
        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }
    let developerDirectory, udid, name, hoverImage: String
    let window, target: Frame
    let x, y: CGFloat
    var point: CGPoint { CGPoint(x: x, y: y) }

    func capture() throws -> ProbeFrame {
        let file = URL(fileURLWithPath: hoverImage).deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString + ".bmp")
        defer { try? FileManager.default.removeItem(at: file) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        task.arguments = ["simctl", "io", udid, "screenshot", "--type=bmp", file.path]
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Failure("Simulator screenshot failed") }
        return try ProbeFrame(url: file, window: window.rect.size)
    }
}

private func run(_ input: Input) throws -> [String: Any] {
    guard let id = UUID(uuidString: input.udid), input.name.hasPrefix("SlopZooka Lab "),
          input.window.rect.contains(input.point), input.window.rect.contains(input.target.rect)
    else { throw Failure("Invalid lab simulator or target") }
    let device = try LabSpatialInput(developerDirectory: input.developerDirectory, udid: id, name: input.name)
    let rest: ProbeFrame
    do {
        rest = try input.capture()
    } catch is ProbeFrame.MissingMarker {
        // The compositor can trail a resize. Retry only the initial capture.
        rest = try input.capture()
    }
    let gaze = try rest.gaze(at: input.point)
    func send(pinching: Bool) throws {
        try device.sendGazeX(Float(gaze.dx), y: Float(gaze.dy), pinching: pinching)
    }
    func pinch() throws {
        try send(pinching: true)
        Thread.sleep(forTimeInterval: 0.065)
        try send(pinching: false)
    }
    func parkGaze() throws {
        // Gaze persists across scenes. Stay inside the field of view to
        // avoid a visible pointer, but clear of even an expanded window.
        try device.sendGazeX(0.8, y: 0, pinching: false)
    }

    do {
        try send(pinching: false)
        Thread.sleep(forTimeInterval: 0.04)
        // The calibration surface records the unsnapped point. Once released,
        // give the real control time to highlight before the independent pinch.
        try pinch()
        Thread.sleep(forTimeInterval: 0.24)
        let hover = try input.capture()
        let result = try rest.compare(hover: hover, target: input.target.rect, output: URL(fileURLWithPath: input.hoverImage))
        try pinch()
        // A HID acknowledgement precedes SwiftUI delivery. Preserve the release
        // interval before the runner starts a new observation request.
        Thread.sleep(forTimeInterval: 0.08)
        try parkGaze()
        return result
    } catch {
        // A timed-out pinch may have arrived. Release it and clear any
        // highlight left by a failed capture without masking the first error.
        try? parkGaze()
        throw error
    }
}

@main
enum SpatialProbe {
    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else { throw Failure("Expected a lab probe request") }
            let input = try JSONDecoder().decode(Input.self, from: Data(CommandLine.arguments[1].utf8))
            let result = try run(input)
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result))
        } catch {
            fputs("Lab spatial input: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
