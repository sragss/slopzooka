import SwiftUI

struct TerminalWindowView: View {
    let sessionID: String?

    @EnvironmentObject private var windows: WindowGateway
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadState: TerminalLoadState = .idle
    @State private var isUtilitiesExpanded = false
    @State private var menu = TerminalWindowMenu()
    @State private var isSessionDetailsExpanded = false
    @State private var report: Report?
    @State private var editingName: TerminalVoiceController.NameTarget?
    private struct Report: Identifiable {
        let id = UUID()
        let hostID: String?
    }
    @State private var focusRequestToken = 0
    @State private var interruptRequestToken = 0
    @State private var controlKeyRequest: TerminalControlKeyRequest?
    @AppStorage(TerminalZoom.defaultStepsKey) private var defaultTerminalZoomSteps = TerminalZoom.initialDefaultSteps
    @SceneStorage("terminalZoomSteps") private var terminalZoomSteps: Int?
    @SceneStorage("terminalScrollStrip") private var showsScrollback = false
    @SceneStorage("terminalDragScrollback") private var dragScrollback = true

    private var zoomSteps: Binding<Int> {
        Binding(
            get: { TerminalZoom.resolvedSteps(scene: terminalZoomSteps, defaultSteps: defaultTerminalZoomSteps) },
            set: { terminalZoomSteps = $0 }
        )
    }

    private var defaultZoomSteps: Int {
        TerminalZoom.resolvedSteps(scene: nil, defaultSteps: defaultTerminalZoomSteps)
    }

    var body: some View {
        Group {
            if let payload {
                terminalMode(payload: payload)
            } else {
                WindowRecoveryView(id: sessionID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $report) { report in
            BugReportView(hostID: report.hostID)
        }
    }

    private var payload: TerminalWindowPayload? {
        guard let sessionID else {
            return nil
        }

        return windows.terminalPayload(for: sessionID)
    }

    private func terminalMode(payload: TerminalWindowPayload) -> some View {
        let hostID = windows.reference(for: payload.id)?.hostID
        return TerminalWindowSurface(
            payload: payload, loadState: loadState, canUseKeyboard: canUseKeyboard,
            canReceiveVoice: windows.canReceiveVoice(payload.id), canRename: canRename,
            unread: windows.hasUnreadNotification(payload.id), editingName: $editingName,
            zoomSteps: zoomSteps, defaultZoomSteps: defaultZoomSteps,
            showsScrollback: $showsScrollback, dragScrollback: $dragScrollback,
            showDetails: $isUtilitiesExpanded, detailsExpanded: $isSessionDetailsExpanded, menu: $menu,
            actions: TerminalWindowActions(
                interrupt: { interruptRequestToken += 1 },
                keyboard: { focusRequestToken += 1 },
                sendKey: { controlKeyRequest = TerminalControlKeyRequest($0) },
                ask: { windows.openCoordinator(from: payload.id) },
                launcher: { windows.openLauncher(from: .terminal) },
                newShell: { Task { await newShell(payload: payload) } },
                reload: { windows.reload(id: payload.id) },
                report: { report = Report(hostID: hostID) },
                close: { windows.close(id: payload.id) },
                end: { Task { await endSession(payload: payload) } },
                readNotifications: { windows.readTerminalNotifications(id: payload.id) },
                rename: { try await windows.rename(id: payload.id, name: $0, target: $1) }
            )
        ) { url in
            CompanionWebView(
                url: url,
                hostID: hostID,
                reloadToken: windows.reloadToken(for: payload.id),
                loadState: $loadState,
                isActive: scenePhase == .active && editingName == nil,
                focusRequestToken: focusRequestToken,
                interruptRequestToken: interruptRequestToken,
                controlKeyRequest: controlKeyRequest,
                zoom: TerminalZoom.scale(steps: zoomSteps.wrappedValue),
                showsScrollback: showsScrollback,
                dragScrollback: dragScrollback,
                onNotification: { sequence, instance in
                    windows.receiveTerminalNotification(id: payload.id, sequence: sequence, serviceInstanceID: instance)
                },
                onSelect: {
                    windows.readTerminalNotifications(id: payload.id)
                    windows.noteInteraction(id: payload.id)
                }
            )
        } previews: {
            FrontendListView(hostID: hostID, workspaceId: payload.workspaceId, sessionID: payload.id,
                             onOpen: { menu.isPresented = false })
        }
        .onAppear {
            slzLog("terminal scene appeared \(payload.id)")
        }
        .onChange(of: loadState) { _, newLoadState in
            windows.updateTerminalLoadState(id: payload.id, loadState: newLoadState)
        }
    }

    private var canRename: Bool {
        scenePhase == .active && sessionID.map(windows.canRename) == true
    }

    private var canUseKeyboard: Bool {
        scenePhase == .active && loadState == .loaded && editingName == nil
    }

    private func newShell(payload: TerminalWindowPayload) async {
        do { try await windows.newShell(for: payload.id) }
        catch { loadState = .failed(error.localizedDescription) }
    }

    private func endSession(payload: TerminalWindowPayload) async {
        do { try await windows.endSession(id: payload.id) }
        catch { loadState = .failed(error.localizedDescription) }
    }
}
