import SwiftUI

struct RunningLauncher: View {
    let hostID: String
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @State private var message: String?
    @State private var checking = true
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
        let terminals = windows.runningTerminals(hostID: hostID)
        let writers = windows.runningCodexThreads(hostID: hostID)
        VStack(alignment: .leading, spacing: 20) {
            if let message { Text(message).font(.footnote).foregroundStyle(.orange) }
            if !client.isReady {
                Text("Reconnect to your Mac to see running sessions.").foregroundStyle(.secondary)
            } else if checking && terminals.isEmpty && writers == nil {
                ProgressView("Checking running sessions…")
            } else {
                if !terminals.isEmpty {
                    Text("Terminals").font(.headline).accessibilityAddTraits(.isHeader)
                    LazyVStack(spacing: 8) {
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
                    Text("Codex threads").font(.headline).accessibilityAddTraits(.isHeader)
                    LazyVStack(spacing: 8) {
                        ForEach(writers.sorted { $0.updatedAt > $1.updatedAt }) { thread in
                            runningRow(target: .thread(ThreadWindowTarget(hostID: hostID, provider: thread.provider, threadID: thread.id))) {
                                open { try windows.openThread(thread, hostID: hostID) }
                            } label: {
                                threadRow(thread)
                            }
                        }
                    }
                }
                if terminals.isEmpty && writers?.isEmpty != false {
                    Text(writers == nil ? "No running terminals." : "No running terminals or Codex writers.")
                        .foregroundStyle(.secondary)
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
            checking = true
            await client.refreshSessions(hostID: hostID)
            if !Task.isCancelled { checking = false }
        }
    }

    private func runningRow<Label: View>(target: EndTarget, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        HStack(spacing: 0) {
            Button(action: action) {
                label()
                    .contentShape([.interaction, .hoverEffect], UnevenRoundedRectangle(
                        topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 8, topTrailingRadius: 8))
                    .hoverEffect(.highlight)
            }
            .buttonStyle(.plain)
            LauncherRowMenu(title: "Session actions") {
                Button("End Session", systemImage: "stop.fill", role: .destructive) { endTarget = target }
            }
        }
        .modifier(LauncherRowSurface(interactive: false))
        .disabled(ending.contains(target))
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
        HStack(spacing: 12) {
            Image(systemName: "text.bubble")
                .font(.body.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 40, height: 40).background(.quaternary, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(thread.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                let activity = thread.live == true ? "Working" : "Ready to continue"
                let project = URL(fileURLWithPath: thread.cwd).lastPathComponent
                Text(project.isEmpty ? activity : "\(activity) · \(project)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func open(_ action: () throws -> Void) {
        do { try action(); message = nil }
        catch { message = error.localizedDescription }
    }
}
