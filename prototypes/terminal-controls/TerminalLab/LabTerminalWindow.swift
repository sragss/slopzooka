import SwiftUI

struct LabTerminalWindow: View {
    @Environment(LabModel.self) private var lab
    @Environment(\.voiceSpace) private var space
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var menu = TerminalWindowMenu()
    @State private var editingName: TerminalVoiceController.NameTarget?
    @State private var showsScrollback = false
    @State private var dragScrollback = true
    @State private var showFrontends = false
    @State private var showReport = false

    var body: some View {
        // Keep the control channel mounted when the recovery view replaces the terminal.
        ZStack {
            if LabModel.codexWindow {
                // As in ThreadWindowView, inherit the system glass and use thread delivery.
                FixtureTerminalSurface()
                    .modifier(TerminalVoiceOverlay(id: LabModel.terminalID, isAvailable: true, canRename: lab.canRename, mode: .thread))
                    .ignoresSafeArea()
                    .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) {
                        ThreadWindowBar(id: LabModel.terminalID,
                            title: lab.payload.title == "Codex" ? "Review the release notes" : lab.payload.title,
                            codexThreadID: "fixture", width: lab.size.width, canRename: lab.canRename,
                            hints: [], status: "Live", live: true, needsApproval: false,
                            detailsOpen: lab.showDetails, canShowDetails: true, toggleDetails: { lab.showDetails.toggle() },
                            branching: false, branch: { _ in lab.lastAction = "Branch chat" },
                            openLauncher: { openWindow(id: "launcher") })
                            .padding(.bottom, 20)
                    }
            } else if lab.session.showsRecovery {
                let pairing = lab.session == .pairing
                WindowRecoverySurface(detail: pairing ? "Open the launcher to pair with your Mac." : "Reconnecting to your Mac…",
                                      active: !pairing, openLauncher: { openWindow(id: "launcher") }, close: close) {
                    if !pairing { Button("Retry", systemImage: "arrow.clockwise", action: lab.reload) }
                }
                .labTerminalBounds("recovery")
            } else if lab.practice, lab.dictation == .magic, let space, space.presented {
                VoiceShowcase(space: space)
                    .modifier(SpatialVoiceTarget(id: LabModel.terminalID))
                    .overlay { VoiceMagic() }
            } else {
                terminal
            }
        }
        .frame(width: lab.size.width, height: lab.size.height)
        .environment(\.labVoiceCheckpoint, lab.checkpoint)
        .modifier(LabControlView())
        .ornament(visibility: LabModel.codexWindow ? .hidden : .automatic, attachmentAnchor: .scene(.bottom), contentAlignment: .top) {
            VStack(spacing: 8) {
                if lab.arrangement == .bottom && !lab.session.showsRecovery {
                    inputGroup
                }
                if lab.dictation == .magic { LabImmersionControl(autoEnter: true) }
                // Keep lab navigation outside the evaluated terminal surface.
                Button("Lab Controls", systemImage: "slider.horizontal.3") { openWindow(id: "controls") }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 8)
        }
        .sheet(isPresented: $showReport) { FixtureBugReport() }
        .onAppear {
            lab.terminalVisible = true
        }
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--controls") { openWindow(id: "controls") }
            if let index = arguments.firstIndex(of: "--voice"), arguments.indices.contains(index + 1),
               let preset = VoiceScenario(rawValue: arguments[index + 1]) {
                lab.stageVoice(preset)
            }
            if let index = arguments.firstIndex(of: "--popover"), arguments.indices.contains(index + 1) {
                menu.previewsExpanded = arguments[index + 1] == "frontends" && lab.arrangement == .split
                menu.isPresented = arguments[index + 1] == "actions" || menu.previewsExpanded
                showFrontends = arguments[index + 1] == "frontends" && !menu.previewsExpanded
            }
        }
        .onDisappear { lab.closeTerminal() }
        .onChange(of: voice.targetID) { old, new in
            if old == LabModel.terminalID && new == nil { lab.clearVoiceFixture() }
        }
        .onChange(of: lab.arrangement) { _, _ in
            menu.isPresented = false
            showFrontends = false
        }
        .onChange(of: lab.probeID) { _, _ in menu = TerminalWindowMenu() }
    }

    private var terminal: some View {
        @Bindable var lab = lab
        return TerminalWindowSurface(
            payload: lab.payload,
            loadState: loadState, canUseKeyboard: lab.session.acceptsControls && editingName == nil,
            canReceiveVoice: lab.session.acceptsControls, canRename: lab.canRename,
            unread: lab.unread, editingName: $editingName,
            zoomSteps: $lab.zoom, defaultZoomSteps: TerminalZoom.initialDefaultSteps,
            showsScrollback: $showsScrollback, dragScrollback: $dragScrollback,
            showDetails: $lab.showDetails, detailsExpanded: $lab.detailsExpanded, menu: $menu,
            actions: TerminalWindowActions(
                interrupt: lab.interrupt,
                keyboard: { lab.focusedKeyboard = true },
                sendKey: { lab.lastAction = "Fixture key " + $0.rawValue },
                ask: { openWindow(id: "ask") },
                launcher: { openWindow(id: "launcher") },
                newShell: lab.openShell,
                reload: lab.reload,
                report: { showReport = true },
                close: close,
                end: lab.end,
                readNotifications: { lab.unread = false },
                rename: { lab.rename($0, target: $1) }
            ),
            voiceMode: lab.dictation != .review ? .terminal : .coordinator,
            alternateToolbar: alternateToolbar
        ) { _ in
            FixtureTerminalSurface()
        } previews: {
            FixtureFrontends { title in
                menu.isPresented = false
                openPreview(title)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if lab.dictation == .review { ReviewDictationBar() }
            if lab.dictation == .magic { VoiceMagic() }
        }
    }

    private var loadState: TerminalLoadState {
        switch lab.session {
        case .connected, .readOnly: .loaded
        case .connecting, .recovery, .pairing: .idle
        case .disconnected: .disconnected
        case .failed: .failed("The terminal content could not be loaded.")
        case .ended: .ended("Session ended")
        case .invalid: .loaded
        }
    }

    // Only the manually selected prototypes replace the production toolbar.
    private var alternateToolbar: AlternateTerminalToolbar? {
        guard lab.arrangement != .split else { return nil }
        return AlternateTerminalToolbar(
            leading: AnyView(frontendsButton), trailing: AnyView(alternateControls),
            keyboardInMenu: lab.arrangement == .overflow,
            endInMenu: lab.arrangement != .current
        )
    }

    @ViewBuilder private var alternateControls: some View {
        switch lab.arrangement {
        case .current:
            keyboardButton
            interruptButton
            stopButton
        case .grouped: inputGroup
        case .overflow: interruptButton
        case .bottom, .split: EmptyView()
        }
    }

    private var keyboardButton: some View {
        glassIcon("Show terminal keyboard", "keyboard") { lab.focusedKeyboard = true }
            .disabled(!lab.session.acceptsControls)
    }

    private var interruptButton: some View {
        Button(action: lab.interrupt) {
            Label("Interrupt", systemImage: "escape")
                .font(.body.weight(.medium))
                .padding(.horizontal, 20)
                .frame(minHeight: 60)
        }
        .buttonStyle(TerminalGlassControlStyle(shape: Capsule()))
        .disabled(!lab.session.acceptsControls)
        .accessibilityHint("Send Escape to the terminal")
    }

    private var stopButton: some View {
        glassIcon("End session", "stop.fill", role: .destructive) { menu.confirmEnd = true }
            .accessibilityHint("Confirm before stopping the terminal and its attached dev servers")
    }

    private var inputGroup: some View {
        HStack(spacing: 0) {
            Button {
                lab.focusedKeyboard = true
            } label: {
                Label("Show terminal keyboard", systemImage: "keyboard")
                    .labelStyle(.iconOnly).frame(width: 60, height: 60)
            }
            Divider().frame(height: 26).accessibilityHidden(true)
            Button(action: lab.interrupt) {
                Label("Interrupt", systemImage: "escape")
                    .padding(.horizontal, 16).frame(minHeight: 60)
            }
            .accessibilityHint("Send Escape to the terminal")
        }
        .buttonStyle(.borderless)
        .glassBackgroundEffect(in: Capsule())
        .disabled(!lab.session.acceptsControls)
    }

    private var frontendsButton: some View {
        let count = lab.frontends == .empty ? 0 : 2
        return Button { showFrontends.toggle() } label: {
            Image(systemName: "globe").font(.system(size: 26, weight: .medium)).frame(width: 72, height: 72)
        }
        .buttonStyle(TerminalGlassControlStyle(shape: Circle()))
        .overlay(alignment: .topTrailing) {
            if count > 0 {
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(Color("AccentHighlight"), in: Capsule())
                    .compositingGroup()
                    .clipShape(Capsule())
                    .offset(x: -2, y: 2)
                    .offset(z: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel("Show worktree frontends")
        .accessibilityValue(lab.frontends == .warning ? "\(count) frontends, discovery notice" : "\(count) frontends")
        .popover(isPresented: $showFrontends, arrowEdge: .top) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Web frontends", systemImage: "globe").font(.headline)
                    FixtureFrontends { title in
                        showFrontends = false
                        openPreview(title)
                    }
                }
                .padding(16)
            }
            .frame(width: 420)
            .frame(maxHeight: 420)
            .defaultScrollAnchor(.top, for: .alignment)
        }
    }

    private func openPreview(_ title: String) {
        lab.lastAction = "Opened \(title) preview"
        lab.previewTitle = title
        openWindow(id: "preview")
    }

    private func glassIcon(_ label: String, _ symbol: String, role: ButtonRole? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.medium))
                .frame(width: 60, height: 60)
        }
        .buttonStyle(TerminalGlassControlStyle(shape: Circle()))
        .accessibilityLabel(label)
    }

    private func close() {
        openWindow(id: "controls")
        dismissWindow(id: "terminal")
    }
}

struct LabImmersionControl: View {
    var autoEnter = false
    @Environment(\.openImmersiveSpace) private var enter
    @Environment(\.dismissImmersiveSpace) private var leave
    @EnvironmentObject private var workspace: ImmersiveWorkspaceState

    @State private var attemptedLaunch = false

    private func toggleSpace() {
        Task {
            await workspace.setEnabled(!workspace.isPresented, open: {
                switch await enter(id: ImmersiveWorkspaceState.sceneID) {
                case .opened: .opened
                case .userCancelled: .cancelled
                default: .failed
                }
            }, dismiss: { await leave() })
        }
    }

    var body: some View {
        Button(workspace.isPresented ? "Exit immersive mode" : "Enter immersive mode",
               action: toggleSpace)
            .disabled(workspace.isTransitioning)
            .task {
                guard autoEnter, !attemptedLaunch, !workspace.isPresented,
                      VoiceShowcase.launchesTour || ProcessInfo.processInfo.arguments.contains("--immersive") else { return }
                attemptedLaunch = true
                toggleSpace()
            }
    }
}
