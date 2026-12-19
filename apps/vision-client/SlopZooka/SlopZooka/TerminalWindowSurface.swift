import SwiftUI

enum TerminalControlKey: String {
    case up = "ArrowUp"
    case down = "ArrowDown"
    case left = "ArrowLeft"
    case right = "ArrowRight"
    case enter = "Enter"
}

struct TerminalWindowActions {
    let interrupt: () -> Void
    let keyboard: () -> Void
    let sendKey: (TerminalControlKey) -> Void
    let ask: () -> Void
    let launcher: () -> Void
    let newShell: () -> Void
    let reload: () -> Void
    let report: () -> Void
    let close: () -> Void
    let end: () -> Void
    let readNotifications: () -> Void
    let rename: (String, TerminalVoiceController.NameTarget) async throws -> Void
}

struct TerminalWindowMenu {
    var isPresented = false
    var previewsExpanded = false
    var confirmEnd = false
}

/// Optional slots for trying other toolbar arrangements in the manual lab.
/// The app and automated captures always use the standard controls.
struct AlternateTerminalToolbar {
    let leading: AnyView
    let trailing: AnyView
    let keyboardInMenu: Bool
    let endInMenu: Bool
}

struct TerminalWindowSurface<Terminal: View, Previews: View>: View {
    let payload: TerminalWindowPayload
    let loadState: TerminalLoadState
    let canUseKeyboard: Bool
    let canReceiveVoice: Bool
    let canRename: Bool
    let unread: Bool
    @Binding var editingName: TerminalVoiceController.NameTarget?
    @Binding var zoomSteps: Int
    let defaultZoomSteps: Int
    @Binding var showsScrollback: Bool
    @Binding var dragScrollback: Bool
    @Binding var showDetails: Bool
    @Binding var detailsExpanded: Bool
    @Binding var menu: TerminalWindowMenu
    let actions: TerminalWindowActions
    var voiceMode: TerminalVoiceController.Mode = .terminal
    var alternateToolbar: AlternateTerminalToolbar?
    @ViewBuilder let terminal: (URL) -> Terminal
    @ViewBuilder let previews: () -> Previews

    @State private var afterMenu: (() -> Void)?

    var body: some View {
        let windowShape = AppCorners.surface
        ZStack(alignment: .top) {
            if let url = payload.url {
                terminal(url)
                    .id(payload.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(windowShape)
            } else {
                ContentUnavailableView(
                    "Invalid Terminal URL",
                    systemImage: "exclamationmark.triangle",
                    description: Text("SlopZooka could not open the terminal surface.")
                )
                .frame(maxWidth: .infinity, minHeight: 360)
            }

            if let notice = terminalConnectionNotice {
                WindowLoadView(notice.title, detail: notice.guidance, active: loadState != .disconnected)
                #if TERMINAL_LAB
                .labTerminalBounds("connectionNotice")
                #endif
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .allowsHitTesting(false)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    if let alternateToolbar { alternateToolbar.leading }
                    else { actionsButton }
                    if let statusText = terminalStatusText {
                        Text(statusText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(terminalStatusColor)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 12) {
                        if let alternateToolbar {
                            actionsButton
                            alternateToolbar.trailing
                        } else {
                            standardControls
                        }
                    }
                }

                if showDetails {
                    terminalUtilitiesSection
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(14)
        }
        .modifier(TerminalVoiceOverlay(id: payload.id, isAvailable: canReceiveVoice, canRename: canRename, mode: voiceMode))
        .modifier(SpatialVoiceTarget(id: payload.id))
        .overlay {
            if unread {
                WindowAttentionBorder()
            }
        }
        .containerShape(windowShape)
        .overlay(alignment: .bottomLeading) {
            if unread {
                Label("Unread notification", systemImage: "bell.badge.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
        .simultaneousGesture(TapGesture().onEnded { actions.readNotifications() })
        .ornament(attachmentAnchor: .scene(.top), contentAlignment: .bottom) {
            TerminalNameHeader(payload: payload, isAvailable: canRename, editingName: $editingName, rename: actions.rename)
                .frame(maxWidth: 720)
                .padding(.bottom, 20)
                .onDisappear { editingName = nil }
        }
        .confirmationDialog("End this session?", isPresented: $menu.confirmEnd, titleVisibility: .visible) {
            Button("End Session", role: .destructive, action: actions.end)
        } message: {
            Text("This stops the terminal and its attached dev servers and closes its session-owned previews. Close the window to keep them running.")
        }
    }

    @ViewBuilder private var standardControls: some View {
        Button(action: actions.interrupt) {
            Image(systemName: "hand.raised.fill")
                .font(.title3.weight(.medium))
                .frame(width: 60, height: 60)
                #if TERMINAL_LAB
                .labTerminalBounds("interrupt")
                #endif
        }
        .buttonStyle(TerminalGlassControlStyle(shape: Circle()))
        .disabled(!canUseKeyboard)
        .accessibilityLabel("Interrupt")
        .accessibilityHint("Send Escape to the terminal")

        Button(role: .destructive) {
            menu.confirmEnd = true
        } label: {
            Image(systemName: "stop.fill")
                .font(.title3.weight(.medium))
                .frame(width: 60, height: 60)
                #if TERMINAL_LAB
                .labTerminalBounds("end")
                #endif
        }
        .buttonStyle(TerminalGlassControlStyle(shape: Circle()))
        .accessibilityLabel("End session")
        .accessibilityHint("Confirm before stopping the terminal and its attached dev servers")
    }

    private var terminalKeys: some View {
        HStack(spacing: 8) {
            terminalKey(.left, title: "Left Arrow", symbol: "arrow.left")
            terminalKey(.up, title: "Up Arrow", symbol: "arrow.up")
            terminalKey(.down, title: "Down Arrow", symbol: "arrow.down")
            terminalKey(.right, title: "Right Arrow", symbol: "arrow.right")
            Button {
                actions.sendKey(.enter)
            } label: {
                Label("Return", systemImage: "return")
                    .padding(.horizontal, 12)
                    .frame(minHeight: 60)
            }
            .buttonStyle(TerminalGlassControlStyle(shape: Capsule()))
        }
        .disabled(!canUseKeyboard)
    }

    private func terminalKey(_ key: TerminalControlKey, title: String, symbol: String) -> some View {
        Button {
            actions.sendKey(key)
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.title3.weight(.medium))
                .frame(width: 60, height: 60)
        }
        .buttonStyle(TerminalGlassControlStyle(shape: Circle()))
        .accessibilityLabel(title)
    }

    private var actionsButton: some View {
        Button {
            menu.isPresented.toggle()
        } label: {
            Image(systemName: "ellipsis")
                .font(.title3.weight(.medium))
                .frame(width: 60, height: 60)
                #if TERMINAL_LAB
                .labTerminalBounds("actions")
                #endif
        }
        .buttonStyle(TerminalGlassControlStyle(shape: Circle()))
        .accessibilityLabel("Session actions")
        .popover(isPresented: $menu.isPresented, arrowEdge: .top) {
            terminalActions
                #if TERMINAL_LAB && targetEnvironment(simulator)
                .modifier(LabMenuObservation())
                #endif
                .onDisappear {
                    menu.previewsExpanded = false
                    // The popover must release focus before showing the keyboard or sheet.
                    let pending = afterMenu
                    afterMenu = nil
                    pending?()
                }
        }
    }

    private var terminalActions: some View {
        ScrollView {
            VStack(spacing: 8) {
                TerminalZoomControls(steps: $zoomSteps, defaultSteps: defaultZoomSteps)
                Divider()
                if alternateToolbar == nil {
                    DisclosureGroup(isExpanded: $menu.previewsExpanded) {
                        previews().padding(.top, 8)
                    } label: {
                        Label("Previews", systemImage: "globe")
                            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                    }
                    Divider()
                }
                if alternateToolbar?.keyboardInMenu ?? true {
                    TerminalMenuAction(title: "Show Terminal Keyboard", symbol: "keyboard") {
                        afterMenu = actions.keyboard
                        menu.isPresented = false
                    }
                    .disabled(!canUseKeyboard)
                }
                TerminalMenuAction(title: "Ask SlopZooka", symbol: "mic.badge.plus") {
                    menu.isPresented = false
                    actions.ask()
                }
                TerminalMenuAction(title: "Open Launcher", symbol: "square.grid.2x2") {
                    menu.isPresented = false
                    actions.launcher()
                }
                Divider()
                terminalKeys
                TerminalMenuAction(
                    title: dragScrollback ? "Disable Pinch to Scroll" : "Enable Pinch to Scroll",
                    symbol: "hand.draw"
                ) {
                    dragScrollback.toggle()
                    menu.isPresented = false
                }
                TerminalMenuAction(
                    title: showsScrollback ? "Hide Scrollback Strip" : "Show Scrollback Strip",
                    symbol: "arrow.up.and.down"
                ) {
                    showsScrollback.toggle()
                    menu.isPresented = false
                }
                Divider()
                TerminalMenuAction(title: "New Shell", symbol: "terminal") {
                    menu.isPresented = false
                    actions.newShell()
                }
                TerminalMenuAction(title: "Reload Content", symbol: "arrow.clockwise") {
                    menu.isPresented = false
                    actions.reload()
                }
                TerminalMenuAction(title: "Session Details", symbol: "info.circle") {
                    menu.isPresented = false
                    showDetails.toggle()
                    detailsExpanded = showDetails
                }
                TerminalMenuAction(title: "Report a Bug", symbol: "ladybug") {
                    afterMenu = actions.report
                    menu.isPresented = false
                }
                Divider()
                TerminalMenuAction(title: "Close Window", symbol: "xmark") {
                    menu.isPresented = false
                    actions.close()
                }
                if alternateToolbar?.endInMenu == true {
                    TerminalMenuAction(title: "End Session", symbol: "stop.fill", role: .destructive) {
                        afterMenu = { menu.confirmEnd = true }
                        menu.isPresented = false
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 400)
        .frame(maxHeight: 690)
        .defaultScrollAnchor(.top, for: .alignment)
    }

    private var terminalUtilitiesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if case .failed(let message) = loadState {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            DisclosureGroup(isExpanded: $detailsExpanded) {
                VStack(alignment: .leading, spacing: 12) {
                    labeledDetailRow(label: "Session", value: payload.title)

                    if let host = payload.url?.host {
                        labeledDetailRow(label: "Connected Host", value: host)
                    }

                    labeledDetailRow(label: "Terminal URL", value: payload.urlString)

                    DebugLogView()
                }
                .padding(.top, 8)
            } label: {
                Label("Session Details", systemImage: "list.bullet.rectangle")
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(14)
        .frame(maxWidth: 520, alignment: .leading)
        .background(.regularMaterial, in: AppCorners.surface)
    }

    private func labeledDetailRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(value)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
        }
    }

    private var terminalConnectionNotice: (title: String, guidance: String?)? {
        switch loadState {
        case .disconnected:
            return ("Connection lost", "Reopen SlopZooka on your Mac.")
        case .idle, .loading:
            return ("Connecting to your Mac", nil)
        case .loaded, .failed, .ended:
            return nil
        }
    }

    private var terminalStatusText: String? {
        switch loadState {
        case .ended(let message):
            return message
        case .idle, .loaded, .loading, .disconnected:
            return nil
        case .failed:
            return "Failed"
        }
    }

    private var terminalStatusColor: AnyShapeStyle {
        switch loadState {
        case .failed:
            return AnyShapeStyle(.red)
        case .loading, .disconnected, .idle, .loaded, .ended:
            return AnyShapeStyle(.secondary)
        }
    }
}

/// Observe diagnostic updates only in the debug panel, not in every terminal.
private struct DebugLogView: View {
    @ObservedObject private var debugLog = NativeDiagnostics.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Debug Log")
                .font(.headline)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(debugLog.recentEntries.suffix(20).enumerated()), id: \.offset) { _, entry in
                        Text(entry)
                            .font(.caption2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 180)
        }
        .padding(16)
        .background(.thinMaterial, in: AppCorners.compact)
    }

}

/// Standard controls own gaze feedback; the label fills the entire visible row.
private struct TerminalMenuAction: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 12))
    }
}
