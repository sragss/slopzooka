import AppKit

@MainActor
final class WebKitTestWindow: NSWindow {
    private static let showOnScreen = ProcessInfo.processInfo.environment["SLOPZOOKA_TEST_SHOW_WINDOWS"] == "1"

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // AppKit normally moves titled windows back onto a display.
        Self.showOnScreen ? super.constrainFrameRect(frameRect, to: screen) : frameRect
    }

    override var occlusionState: NSWindow.OcclusionState {
        // Keep WebKit's foreground rendering active while the fixture is ordered offscreen.
        if !Self.showOnScreen && isVisible { return .visible }
        return super.occlusionState
    }

    func show(behind: Bool = false) {
        if !Self.showOnScreen {
            // WebKit needs an ordered window for the same rendering and focus behavior.
            let leftEdge = NSScreen.screens.map { $0.frame.minX }.min() ?? 0
            setFrameOrigin(NSPoint(x: leftEdge - frame.width - 1, y: frame.minY))
        }
        if behind {
            orderBack(nil)
        } else {
            orderFront(nil)
        }
    }
}
