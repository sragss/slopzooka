import SwiftUI

// visionOS may restore the previous scene even when another scene requests
// launch. Register only the intended style for an automated capture.
@main
enum LabMain {
    @MainActor static func main() {
        #if targetEnvironment(simulator) && DEBUG && !TERMINAL_LAB_RELOAD
        if LabControlView.launchNonce != nil && LabModel.codexWindow {
            CodexCaptureApp.main()
            return
        }
        #endif
        TerminalLabApp.main()
    }
}

#if targetEnvironment(simulator) && DEBUG && !TERMINAL_LAB_RELOAD
private struct CodexCaptureApp: App {
    @State private var lab = LabModel()

    var body: some Scene {
        Window("Thread", id: "terminal") {
            if let nonce = LabControlView.launchNonce {
                LabPreviewHost(initial: lab, launchNonce: nonce)
            }
        }
        .defaultSize(width: 900, height: 760)
        .windowResizability(.contentSize)
    }
}
#endif

struct TerminalLabApp: App {
    @State private var lab: LabModel
    @State private var space = VoiceMagicSpace()
    @StateObject private var workspace = ImmersiveWorkspaceState()

    init() {
        let lab = LabModel()
        let arguments = ProcessInfo.processInfo.arguments
        lab.arrangement = Self.argument("--arrangement", in: arguments).flatMap { Arrangement(rawValue: $0) } ?? lab.arrangement
        let treatment = Self.argument("--dictation", in: arguments).flatMap { DictationTreatment(rawValue: $0) }
        lab.practice = VoiceShowcase.launchesTour
        lab.selectDictation(lab.practice ? .magic : treatment ?? .hold)
        lab.size = Self.argument("--size", in: arguments).flatMap { WindowSize(rawValue: $0) } ?? .standard
        let session = Self.argument("--session", in: arguments).flatMap { SessionState(rawValue: $0) }
        if let session { lab.selectSession(session) }
        _lab = State(initialValue: lab)
    }

    var body: some Scene {
        Window("Terminal", id: "terminal") {
            #if targetEnvironment(simulator) && DEBUG && !TERMINAL_LAB_RELOAD
            if let nonce = LabControlView.launchNonce {
                LabPreviewHost(initial: lab, launchNonce: nonce)
            } else {
                LabTerminalWindow().environment(lab).environmentObject(lab.voice)
                    .environment(\.voiceSpace, space).environmentObject(workspace)
            }
            #else
            LabTerminalWindow().environment(lab).environmentObject(lab.voice)
                .environment(\.voiceSpace, space).environmentObject(workspace)
            #endif
        }
        .defaultSize(width: 1280, height: 832)
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.presented)

        ImmersiveSpace(id: ImmersiveWorkspaceState.sceneID) {
            ZStack {
                SpatialVoiceEffects(space: space)
                if ProcessInfo.processInfo.arguments.contains("--wrist-picker") {
                    WristWorkspaceView().environment(\.voiceSpace, space)
                }
            }
            .environmentObject(lab.voice)
            .task { await space.track() }
            .onAppear { workspace.observe(isPresented: true) }
            .onDisappear { workspace.observe(isPresented: false) }
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)

        Window("Terminal Lab Controls", id: "controls") {
            LabControls()
                .environmentObject(workspace)
                .environment(\.voiceSpace, space)
                .environment(lab)
                .environmentObject(lab.voice)
        }
        .defaultSize(width: 535, height: 760)
        .defaultWindowPlacement { _, context in
            if let terminal = context.windows.first(where: { $0.id == "terminal" }) {
                return WindowPlacement(.trailing(terminal))
            }
            return WindowPlacement()
        }
        .defaultLaunchBehavior(.suppressed)

        Window("SlopZooka", id: "launcher") {
            ManualLauncher()
        }
        .defaultSize(width: 910, height: 580)
        .windowStyle(.plain)
        .defaultLaunchBehavior(.suppressed)

        Window("Ask SlopZooka", id: "ask") {
            LabCoordinator()
                .environment(lab)
                .environmentObject(lab.voice)
        }
        .defaultSize(width: 520, height: 460)
        .defaultLaunchBehavior(.suppressed)

        Window("Preview", id: "preview") {
            FixturePreview(title: lab.previewTitle)
        }
        .defaultSize(width: 740, height: 500)
        .defaultLaunchBehavior(.suppressed)
    }

    private static func argument(_ flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

struct LabControls: View {
    @Environment(LabModel.self) private var lab
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.voiceSpace) private var space
    @EnvironmentObject private var workspace: ImmersiveWorkspaceState

    var body: some View {
        @Bindable var lab = lab
        NavigationStack {
            Form {
                Section("Experiment") {
                    Picker("Controls", selection: $lab.arrangement) {
                        ForEach(Arrangement.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Text(lab.arrangement.summary).font(.footnote).foregroundStyle(.secondary)
                    Picker("Dictation", selection: Binding(get: { lab.dictation }, set: { lab.selectDictation($0) })) {
                        ForEach(DictationTreatment.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .disabled(workspace.isPresented || workspace.isTransitioning)
                    if lab.dictation == .magic {
                        Toggle("Practice stage", isOn: $lab.practice)
                            .disabled(voice.targetID != nil)
                        LabImmersionControl()
                        Text(workspace.error ?? space?.trackingNotice ??
                             "Hold the mic to gather light. Release to send. Hold again to recall.")
                            .font(.footnote)
                    }
                    Picker("Window size", selection: $lab.size) {
                        ForEach(WindowSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("Scenario") {
                    Picker("Terminal", selection: Binding(get: { lab.session }, set: { lab.selectSession($0) })) {
                        ForEach(SessionState.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Frontend catalog", selection: $lab.frontends) {
                        ForEach(FrontendFixture.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Unread notification", isOn: $lab.unread)
                    Toggle("Show Session Details", isOn: Binding(get: { lab.showDetails }, set: {
                        lab.showDetails = $0
                        lab.detailsExpanded = $0
                    }))
                    Menu("Stage voice") {
                        ForEach(VoiceScenario.allCases) { scenario in
                            Button(scenario.rawValue) {
                                if !lab.terminalVisible { showTerminal() }
                                lab.stageVoice(scenario)
                            }
                        }
                    }
                    if lab.dictation != .review {
                        Button("Start simulated hold") { voice.beginTerminalHold(LabModel.terminalID) }
                            .disabled(!lab.session.acceptsControls || voice.heldTargetID != nil)
                        Button("Release simulated hold") { voice.endTerminalHold(LabModel.terminalID) }
                            .disabled(voice.targetID != LabModel.terminalID || voice.sendDeadline != nil)
                    }
                }
                Section("Fixture activity") {
                    LabeledContent("Last action", value: lab.lastAction)
                    Button("Show Launcher", systemImage: "sidebar.left") { openWindow(id: "launcher") }
                    Button("Show Terminal", systemImage: "terminal", action: showTerminal)
                    Button("Reset Scenario", systemImage: "arrow.counterclockwise") { lab.reset() }
                }
            }
            .navigationTitle("Terminal Lab Controls")
        }
    }

    private func showTerminal() {
        lab.terminalVisible = true
        openWindow(id: "terminal")
    }

}

private struct ManualLauncher: View {
    @State private var fixtures = LauncherFixtures(scenario: "launcher.repos")

    var body: some View {
        ContentView(labSection: .repos)
            .environmentObject(fixtures.state)
            .environmentObject(fixtures.windows)
            .environmentObject(fixtures.client)
    }
}

private struct LabCoordinator: View {
    @Environment(LabModel.self) private var lab
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack {
            Text("Ask SlopZooka").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            Text("Hold to ask about this terminal.").foregroundStyle(.secondary)
            Spacer()
            TerminalVoiceButton(id: "coordinator-fixture", isAvailable: lab.session.acceptsControls, mode: .coordinator)
            Button("Close") { dismissWindow(id: "ask") }
        }
        .padding(24)
        .modifier(TerminalVoiceOverlay(id: "coordinator-fixture", isAvailable: lab.session.acceptsControls,
                                       canRename: false, mode: .coordinator))
    }
}
