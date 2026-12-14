import SwiftUI

extension EnvironmentValues {
    @Entry var labVoiceTarget: String?
    @Entry var labVoiceCheckpoint: VoiceCheckpoint?
}

struct LabVoiceStyle: ViewModifier {
    @Environment(LabModel.self) private var lab
    @Environment(\.labVoiceTarget) private var target

    func body(content: Content) -> some View {
        if lab.probeID != nil {
            // Coordinate probes must use the shipping style without a trigger override.
            content.buttonStyle(.plain).labTerminalBounds(target)
        } else {
            content.buttonStyle(LabVoiceButtonStyle())
        }
    }
}

struct LabMenuObservation: ViewModifier {
    @Environment(LabModel.self) private var lab

    func body(content: Content) -> some View {
        content
            .onAppear { lab.menuVisible = true }
            .onDisappear { lab.menuVisible = false }
    }
}

// Trigger the very same SwiftUI Button that a user can press. Keeping its
// configuration local to the view prevents an old module firing after reload.
struct LabVoiceButtonStyle: PrimitiveButtonStyle {
    @Environment(LabModel.self) private var lab
    @Environment(\.labVoiceTarget) private var target
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.plain)
            .labTerminalBounds(target)
            .onChange(of: lab.cancelRequest) { _, id in
                guard let id, target == "cancel", enabled else { return }
                lab.activateCancel(id, trigger: configuration.trigger)
            }
    }
}

private struct TerminalBounds: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    func labTerminalBounds(_ name: String?, visible: Bool = true) -> some View {
        // Preserve nested measurements, such as the viewport inside the draft.
        transformAnchorPreference(key: TerminalBounds.self, value: .bounds) { bounds, anchor in
            if let name, visible { bounds[name] = anchor }
        }
    }
}

struct LabControlView: ViewModifier {
    @Environment(LabModel.self) private var lab
    // The voice controller publishes separately from the observable fixture.
    @EnvironmentObject private var voice: TerminalVoiceController
    @State private var control = LabControl()
    @State private var monitor = LabWindowProbe.Monitor()

    private struct Sample: Equatable {
        let id: String?
        let state: LabObservation
    }

    static let launchNonce: String? = {
        #if targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let flag = args.firstIndex(of: "--lab-control"), args.indices.contains(flag + 1),
           UUID(uuidString: args[flag + 1]) != nil { return args[flag + 1] }
        #endif
        return nil
    }()

    func body(content: Content) -> some View {
        if let nonce = lab.controlNonce ?? Self.launchNonce {
            let seed = lab.probeID
            let calibrating = seed != nil && lab.aim == nil
            content
                .background(LabWindowProbe(monitor: monitor))
                .simultaneousGesture(SpatialTapGesture().onEnded { event in
                    guard let seed, seed == lab.probeID, lab.tap == nil else { return }
                    lab.tap = LabTap(x: event.location.x, y: event.location.y)
                }, isEnabled: seed != nil && !calibrating)
                .overlay {
                    // Measure the first pinch without button targeting. Release
                    // exposes the original controls to hover and the next pinch.
                    if calibrating {
                        Color.black.opacity(0.015).contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { event in
                                guard seed == lab.probeID else { return }
                                lab.aim = LabTap(x: event.location.x, y: event.location.y)
                            })
                    }
                }
                .overlayPreferenceValue(TerminalBounds.self) { anchors in
                    GeometryReader { proxy in
                        let frames = anchors.mapValues { LabFrame(proxy[$0]) }
                            .merging(["window": LabFrame(CGRect(origin: .zero, size: proxy.size))]) { _, new in new }
                        let state = LabObservation(lab: lab, frames: frames)
                        let sample = Sample(id: control.requestID, state: state)
                        Color.clear.onChange(of: sample, initial: true) { _, new in
                            control.observe(id: new.id, state: new.state)
                        }
                        if seed != nil && state.tap == nil {
                            calibrationMarks(in: proxy.size)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .task {
                    await control.serve(nonce: nonce, directory: .documentsDirectory, lab: lab, windowReady: monitor.isReady)
                }
        } else {
            content
        }
    }

    // Noninteractive reference points for projecting window coordinates onto
    // the simulator's canvas, independent of the target's own appearance.
    @ViewBuilder private func calibrationMarks(in size: CGSize) -> some View {
        Color(red: 1, green: 0, blue: 1).frame(width: 12, height: 12).position(x: 10, y: 10)
        Color(red: 0, green: 1, blue: 1).frame(width: 12, height: 12).position(x: size.width - 10, y: 10)
        Color(red: 1, green: 1, blue: 0).frame(width: 12, height: 12).position(x: 10, y: size.height - 10)
        Color(red: 0, green: 1, blue: 0).frame(width: 12, height: 12).position(x: size.width - 10, y: size.height - 10)
    }
}

#if targetEnvironment(simulator) && DEBUG
#if TERMINAL_LAB_RELOAD
// The factory and its SwiftUI graph belong to a new Swift module on every
// edit. Only a retained, type-erased view crosses the C entry point.
@MainActor @_cdecl("makeTerminalLabSurface")
public func makeTerminalLabSurface(_ token: UnsafePointer<CChar>) -> Unmanaged<AnyObject> {
    let model = LabModel()
    model.controlNonce = String(cString: token)
    return Unmanaged.passRetained(AnyView(LabTerminalWindow().environment(model).environmentObject(model.voice)) as AnyObject)
}
#else
struct LabPreviewHost: View {
    let initial: LabModel
    let launchNonce: String
    @State private var replacement: (nonce: String, view: AnyView)?

    private typealias MakeSurface = @convention(c) (UnsafePointer<CChar>) -> Unmanaged<AnyObject>
    @State private var factories: [String: MakeSurface] = [:]

    private struct Refresh: Decodable {
        let reuse: String?
        let reloadFrom, nonce: String
    }

    var body: some View {
        (replacement?.view ?? initialView)
            .id(replacement?.nonce ?? launchNonce)
            .task { await watch() }
    }

    private var initialView: AnyView {
        if ProcessInfo.processInfo.arguments.contains("--launcher") {
            return AnyView(LauncherLabWindow(nonce: launchNonce, initialized: initial.initializedAt))
        }
        return AnyView(LabTerminalWindow().environment(initial).environmentObject(initial.voice))
    }

    // Only the automated Debug simulator opens modules. Accept a handoff from
    // the active nonce, never a path or symbol supplied by a request. Swift
    // metadata can outlive a view, so keep modules loaded until the runner
    // recycles the process.
    private func watch() async {
        let directory = URL.documentsDirectory
        let request = directory.appendingPathComponent("lab-request.json")
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(60))
            let current = replacement?.nonce ?? launchNonce
            guard !Task.isCancelled, let data = try? Data(contentsOf: request),
                  let refresh = try? JSONDecoder().decode(Refresh.self, from: data),
                  refresh.reloadFrom == current, refresh.nonce != current, UUID(uuidString: refresh.nonce) != nil else { continue }
            guard let view = surface(for: refresh, in: directory) else {
                AppLog("terminal-lab").error("refresh.failed", [:])
                return
            }
            replacement = (refresh.nonce, view)
        }
    }

    // Remember constructors only. Returning to a revision always creates
    // a new view, model graph and control channel with a fresh nonce.
    private func surface(for refresh: Refresh, in directory: URL) -> AnyView? {
        let factory: MakeSurface
        switch refresh.reuse {
        case "launcher":
            return AnyView(LauncherLabWindow(nonce: refresh.nonce, initialized: .now))
        case "terminal":
            let model = LabModel()
            model.controlNonce = refresh.nonce
            return AnyView(LabTerminalWindow().environment(model).environmentObject(model.voice))
        case let id?:
            guard let cached = factories[id] else { return nil }
            factory = cached
        case nil:
            let file = directory.appendingPathComponent("lab-" + refresh.nonce + ".dylib")
            guard let handle = dlopen(file.path, RTLD_NOW | RTLD_LOCAL),
                  let symbol = dlsym(handle, "makeTerminalLabSurface") else { return nil }
            factory = unsafeBitCast(symbol, to: MakeSurface.self)
            factories[refresh.nonce] = factory
        }
        return refresh.nonce.withCString { factory($0).takeRetainedValue() as? AnyView }
    }
}
#endif
#endif
