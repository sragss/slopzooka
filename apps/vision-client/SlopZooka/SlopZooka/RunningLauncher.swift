import SwiftUI

struct RunningLauncher: View {
    let hostID: String
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @EnvironmentObject private var launcher: LauncherState
    @State private var message: String?
    @State private var endTarget: EndTarget?
    @State private var ending: Set<EndTarget> = []

    private enum EndTarget: Hashable {
        case terminal(String)
        case thread(ThreadWindowTarget)

        var confirmation: String {
            switch self {
            case .terminal: "This stops the terminal and its attached dev servers and closes its session-owned previews."
            case .thread: "This stops the current Codex turn and closes the live session. The chat stays in Threads."
            }
        }
    }

    var body: some View {
        let query = launcher.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let terminals = windows.runningTerminals(hostID: hostID).filter {
            query.isEmpty || $0.payload.displayTitle.localizedCaseInsensitiveContains(query)
        }
        let writers = windows.runningCodexThreads(hostID: hostID)?.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.cwd.localizedCaseInsensitiveContains(query)
                || launcher.threadRepository($0)?.localizedCaseInsensitiveContains(query) == true
        }
        let hasRows = !terminals.isEmpty || writers?.isEmpty == false
        let hasSnapshot = client.hasSessionSnapshot(for: hostID)
        let loadFailed = client.sessionLoadError(for: hostID) != nil
        VStack(alignment: .leading, spacing: 10) {
            if let message { Text(message).font(.footnote).foregroundStyle(.orange) }
            if !client.isReady {
                LauncherNotice(message: "Reconnect to your Mac to update running sessions.")
            } else if loadFailed {
                LauncherNotice(message: hasRows
                    ? "Couldn’t refresh running sessions. Showing the last known sessions."
                    : "Couldn’t load running sessions. Use Refresh to try again.", failure: true)
            } else if !hasSnapshot && !hasRows {
                LauncherLoadingRows(section: .running)
            }
            if !terminals.isEmpty {
                LauncherHeading(title: "Terminals", count: terminals.count)
                LazyVStack(spacing: 10) {
                    ForEach(terminals) { session in
                        runningRow(target: .terminal(session.id)) {
                            open { try windows.open(id: session.id) }
                        } label: {
                            TerminalRowView(session: session)
                        }
                    }
                }
            }
            if let writers, !writers.isEmpty {
                LauncherHeading(title: "Codex threads", count: writers.count)
                LazyVStack(spacing: 10) {
                    ForEach(writers.sorted { $0.updatedAt > $1.updatedAt }) { thread in
                        runningRow(target: .thread(ThreadWindowTarget(hostID: hostID, provider: thread.provider, threadID: thread.id))) {
                            open { try windows.openThread(thread, hostID: hostID) }
                        } label: {
                            threadRow(thread)
                        }
                    }
                }
            }
            if client.isReady && hasSnapshot && !loadFailed {
                if !hasRows {
                    let empty = writers == nil ? "No running terminals." : "No running terminals or Codex writers."
                    LauncherNotice(message: query.isEmpty ? empty : "No matching sessions.")
                }
                if writers == nil {
                    Text("Update and restart the Mac session service to see active Codex writers here.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog("End this session?", isPresented: Binding(
            get: { endTarget != nil }, set: { if !$0 { endTarget = nil } }), titleVisibility: .visible, presenting: endTarget) { target in
                Button("End Session", role: .destructive) { Task { await end(target) } }
            } message: { target in
                Text(target.confirmation)
            }
        .task(id: client.current?.revision) {
            await client.refreshSessions(hostID: hostID)
        }
    }

    private func runningRow<Label: View>(target: EndTarget, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) -> some View {
        LauncherRow(open: action, label: label) {
            LauncherRowMenu(title: "Session actions") {
                Button("End Session", systemImage: "stop.fill", role: .destructive) { endTarget = target }
            }
        }
        .disabled(!client.isReady || ending.contains(target))
    }

    private func end(_ target: EndTarget) async {
        guard ending.insert(target).inserted else { return }
        defer { ending.remove(target) }
        do {
            switch target {
            case .terminal(let id): try await windows.endSession(id: id)
            case .thread(let thread): try await windows.endThreadSession(thread)
            }
            message = nil
            await client.refreshSessions(hostID: hostID, force: true)
        } catch { message = error.localizedDescription }
    }

    private func threadRow(_ thread: ThreadSummary) -> some View {
        let activity = thread.live == true ? "Working" : "Ready to continue"
        return ThreadRowLabel(thread: thread, hostID: hostID, context: activity)
    }

    private func open(_ action: () throws -> Void) {
        do { try action(); message = nil }
        catch { message = error.localizedDescription }
    }
}
