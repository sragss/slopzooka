import SwiftUI
import UIKit

// A fixed SwiftUI frame can reach its requested size while the containing
// visionOS window still clips it. Observe the exact window hosting the lab.
struct LabWindowProbe: UIViewRepresentable {
    @MainActor
    final class Monitor {
        fileprivate weak var view: UIView?
        private var pendingSize: CGSize?
        private var nextResize = ContinuousClock.now

        // Called throughout the stable-layout interval, even when the
        // SwiftUI frames haven't changed since the last measurement.
        func isReady(for size: CGSize) -> Bool {
            guard let window = view?.window, let scene = window.windowScene else { return false }
            if window.bounds.size == size {
                pendingSize = nil
                return true
            }
            // Give SwiftUI time to resize the window before correcting stale
            // constraints. Throttle requests while waiting for the scene.
            if pendingSize != size {
                pendingSize = size
                nextResize = .now + .milliseconds(180)
            } else if ContinuousClock.now >= nextResize {
                nextResize = .now + .seconds(1)
                scene.requestGeometryUpdate(.Vision(size: size, minimumSize: size, maximumSize: size)) { error in
                    AppLog("terminal-lab").error("resize.failed", error: error)
                }
            }
            return false
        }
    }

    let monitor: Monitor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        monitor.view = view
    }
}
