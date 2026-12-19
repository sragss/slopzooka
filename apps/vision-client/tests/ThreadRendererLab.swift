import AppKit
import WebKit

/// Capture the same generated Threads document and bridge replies as ThreadRendererChecks.
@main
@MainActor
final class ThreadRendererLab: ThreadRendererFixture, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let lab = ThreadRendererLab()
        app.delegate = lab
        withExtendedLifetime(lab) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let assets = URL(fileURLWithPath: args[1])
        let output = URL(fileURLWithPath: args[2])
        let scenario = args[3]
        let appearance = args[4]
        let retry = scenario == "threads.question-retry"
        let sweep = args[5] == "--sweep"
        let (frame, view) = makeWindow(micClearance: WindowVoiceControlLayout.threadMicClearance)
        frame.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        awaitingInitialSnapshot = false

        Task { @MainActor in
            var widths = args.dropFirst(5).makeIterator()
            var name = scenario
            do {
                // A sweep keeps the same live question while the host refines
                // its sample grid. Ordinary captures exercise each width afresh.
                while let request = sweep ? readLine() : widths.next() {
                    let capture = !sweep || request.hasPrefix("capture ")
                    let value = sweep && capture ? request.dropFirst("capture ".count) : request[...]
                    guard let width = Int(value), (320...2400).contains(width)
                    else { throw NSError(domain: "Invalid Threads width", code: 1) }
                    name = "\(scenario)-\(width)-\(appearance)"
                    let start = ProcessInfo.processInfo.systemUptime
                    frame.setContentSize(NSSize(width: width, height: 620))
                    frame.show(behind: true)
                    if !sweep || view.url == nil {
                        try await load(view, assets: assets, width: width, appearance: appearance, retry: retry)
                    }
                    let measurements = try await measure(view, width: width, retry: retry)
                    if capture {
                        let image = try await view.takeSnapshot(configuration: nil)
                        guard image.size == view.bounds.size,
                              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
                        else { throw NSError(domain: "Invalid Threads screenshot", code: 1) }
                        try png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
                    }
                    let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    // Capture the failed reply before exercising recovery.
                    if retry && !sweep { try await retryQuestion(view) }
                    try emit([
                        "name": name, "measurements": measurements, "captureMs": elapsed,
                        "answerAttempts": questionRequests.count,
                        // Scrollbars affect the textarea's intrinsic minimum width in WebKit.
                        "scrollerStyle": NSScroller.preferredScrollerStyle == .overlay ? "overlay" : "legacy"
                    ])
                }
                if sweep {
                    if retry { try await retryQuestion(view) }
                    try emit(["answerAttempts": questionRequests.count])
                }
                exit(0)
            } catch {
                fputs("\(name) failed: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    private func emit(_ data: [String: Any]) throws {
        print(String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self))
        fflush(stdout)
    }

    private func load(_ view: WKWebView, assets: URL, width: Int, appearance: String, retry: Bool) async throws {
        questionRequests.removeAll()
        // Never accept the outgoing document when a reload is still in flight.
        if view.url != nil { _ = try await view.evaluateJavaScript("window.leaving = true") }
        view.loadFileURL(assets.appendingPathComponent("index.html"), allowingReadAccessTo: assets)
        try await check("""
        !window.leaving && document.readyState === 'complete' &&
        innerWidth === \(width) && innerHeight === 620 &&
        matchMedia('(prefers-color-scheme: \(appearance))').matches &&
        document.body.hasAttribute('data-native-voice') &&
        document.querySelector('.question-title')?.textContent === 'How should older messages load?' &&
        document.querySelector('.question-send')?.disabled &&
        document.querySelector('#send')?.getAttribute('aria-label') === 'Stop turn'
        """)
        if retry { try await submitQuestion(view) }
        // Thumbnails are inserted by an intersection observer after the bridge replies.
        // Load both even at narrow widths. measure() anchors history to the end again.
        _ = try await view.evaluateJavaScript("document.querySelector('.viewed-images').scrollIntoView({block: 'center'}); 0")
        try await waitForViewedThumbnails()
        _ = try await view.callAsyncJavaScript("""
        await document.fonts.ready;
        await Promise.all(Array.from(document.images, image => image.decode().catch(() => {})));
        for (const animation of document.getAnimations()) {
          if (animation.effect?.getTiming().iterations === Infinity) {
            animation.pause();
            animation.currentTime = 0;
          }
        }
        """, arguments: [:], in: nil, contentWorld: .page)
    }

    private func measure(_ view: WKWebView, width: Int, retry: Bool) async throws -> [String: Any] {
        let result = try await view.callAsyncJavaScript("""
        function bounds() {
          if (innerWidth !== width || innerHeight !== 620 || document.fonts.status !== 'loaded') return;
          // Reflow at a smaller width can leave the transcript scrolled up.
          // Anchor it to the same end position as a newly opened thread.
          const history = document.querySelector('#history');
          history.scrollTop = history.scrollHeight;
          const composer = document.querySelector('#composer').getBoundingClientRect();
          const question = document.querySelector('.thread-question');
          const card = question.getBoundingClientRect();
          const button = question.querySelector('.question-send');
          const readyToRetry = !button.disabled;
          if (readyToRetry !== retry || (retry && (
            question.querySelector('.notice').textContent !== 'Reply lost' ||
            question.querySelectorAll('.question-option')[1].getAttribute('aria-pressed') !== 'true'
          ))) throw new Error('Question state changed during resize');
          const send = button.getBoundingClientRect();
          const response = question.querySelector('textarea');
          const placeholderOverflowPx = response.matches(':placeholder-shown') ?
            Math.max(0, response.scrollHeight - response.clientHeight, response.scrollWidth - response.clientWidth) : 0;
          // The fixture uses .click() to stage a lost reply. Independently check
          // which element would receive input at each enabled control's center.
          const siblings = [];
          const blocked = [];
          let controlOverflowPx = 0;
          for (const control of question.elements) {
            if (control.hidden) continue;
            const {left, right, top, bottom} = control.getBoundingClientRect();
            const option = control.querySelector('.question-number');
            if (option && (bottom - top < 44 || right - left < control.parentElement.clientWidth - 1))
              throw new Error('Expected a full-width choice with a gaze target at least 44px high');
            const name = option ? 'Option ' + option.textContent : control === response ? 'the response field' :
              control.getAttribute('aria-label') || control.textContent.trim();
            controlOverflowPx = Math.max(controlOverflowPx, card.left - left, right - card.right,
                                         card.top - top, bottom - card.bottom);
            if (control !== button) siblings.push({name, left, right, top, bottom});
            if (!control.disabled && !control.contains(document.elementFromPoint((left + right) / 2, (top + bottom) / 2)))
              blocked.push(name);
          }
          return {
            viewportWidth: innerWidth, viewportHeight: innerHeight, scrollWidth: document.documentElement.scrollWidth,
            micClearancePx: parseFloat(getComputedStyle(document.body).getPropertyValue('--native-mic-clearance')),
            composerRight: composer.right, composerBottom: composer.bottom,
            cardLeft: card.left, cardRight: card.right, cardTop: card.top, cardBottom: card.bottom,
            responseBottom: response.getBoundingClientRect().bottom, placeholderOverflowPx,
            sendLeft: send.left, sendRight: send.right, sendTop: send.top, sendBottom: send.bottom,
            sendPastEdgePx: send.right - card.right, controlOverflowPx, siblings, blocked
          };
        }
        let last = bounds();
        for (let i = 0; i < 60; i++) {
          await new Promise(requestAnimationFrame);
          const current = bounds();
          if (current && JSON.stringify(current) === JSON.stringify(last)) return current;
          last = current;
        }
        throw new Error('Unstable Threads geometry: ' + JSON.stringify(last));
        """, arguments: ["width": width, "retry": retry], in: nil, contentWorld: .page)
        guard let measurements = result as? [String: Any],
              measurements["micClearancePx"] as? Double == Double(WindowVoiceControlLayout.threadMicClearance)
        else { throw NSError(domain: "Missing Threads geometry or incorrect mic clearance", code: 1) }
        return measurements
    }
}
