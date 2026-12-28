import AppKit
import Combine
import ServiceManagement
import SwiftUI

enum CompanionEdition {
    static let build = Bundle.main.object(forInfoDictionaryKey: "SlopZookaDevBuild") as? String
    static let name = build == nil ? "SlopZooka" : "SlopZooka Dev"
}

@main
struct SlopZookaCompanionApp {
    @MainActor
    static func main() {
        if let build = CompanionEdition.build {
            let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".slopzooka-dev").path
            setenv("SLOPZOOKA_HOME", home, 1)
            setenv("SLOPZOOKA_DEV_BUILD", build, 1)
            setenv("SLOPZOOKA_PORT", "7780", 1)
            setenv("SLOPZOOKA_PORTLESS", "0", 1)
            setenv("SLOPZOOKA_DIRECT", "0", 1)
            setenv("SLOPZOOKA_PREVIEW_REGISTRY", home + "/preview-destinations", 1)
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let model = CompanionModel()
    private var terminating = false
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var menuRefresh: Task<Void, Never>?
    private var statusObservation: AnyCancellable?
    private var codeObservation: AnyCancellable?
    private let codeWindow = ConnectionCodeWindow()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Construct and lay out once, before the first click. Keep the same SwiftUI tree alive.
        let hosting = NSHostingController(rootView: CompanionPanel(model: model))
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = false
        _ = hosting.view
        hosting.view.layoutSubtreeIfNeeded()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.image = CompanionIcon.image(size: 22)
            if CompanionEdition.build != nil {
                button.title = " DEV"
                button.font = .systemFont(ofSize: 10, weight: .black)
                button.imagePosition = .imageLeading
            }
            button.target = self
            button.action = #selector(togglePopover)
            // Show at press time, without waiting for release or system menu tracking.
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.setAccessibilityLabel(CompanionEdition.name)
        }
        statusObservation = model.$state.combineLatest(model.$ready)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .sink { [weak self] state, ready in
                self?.statusItem?.button?.alphaValue = ready ? 1 : 0.45
                self?.statusItem?.button?.toolTip = "\(CompanionEdition.name) · \(state)"
            }
        codeObservation = model.$pairingDisplayUntil.combineLatest(model.$ready)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .sink { [weak self] until, ready in
                guard let self else { return }
                self.codeWindow.update(until: ready ? until : 0, model: self.model)
            }
        model.start()
    }

    func popoverDidShow(_ notification: Notification) {
        menuRefresh?.cancel()
        menuRefresh = Task { [weak self] in
            while !Task.isCancelled, let self, self.popover.isShown {
                if self.model.ready { self.model.handoff.refresh() }
                try? await Task.sleep(for: .seconds(self.model.ready ? 6 : 1))
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        menuRefresh?.cancel()
        menuRefresh = nil
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // No process, network, image generation, or view construction in the click path.
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        model.onStopped = { NSApp.reply(toApplicationShouldTerminate: true) }
        // Defer even the no-child case until AppKit has received terminateLater.
        Task { model.stop() }
        return .terminateLater
    }
}
