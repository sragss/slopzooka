import SwiftUI

struct ThreadsLauncher: View {
    let hostID: String
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @EnvironmentObject private var launcher: LauncherState

    @State private var message: String?
    @State private var opening = false
    @State private var pendingLaunch: (workspace: String, request: String)?

    private var catalog: ThreadCatalog? { launcher.threadState.value }

    private var matching: [ThreadSummary] {
        let search = launcher.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return (catalog?.threads ?? []).filter { thread in
            search.isEmpty || thread.title.localizedCaseInsensitiveContains(search) ||
                thread.cwd.localizedCaseInsensitiveContains(search) || thread.provider.title.localizedCaseInsensitiveContains(search) ||
                launcher.threadRepository(thread)?.localizedCaseInsensitiveContains(search) == true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Menu("New Codex thread", systemImage: "plus") {
                    ForEach(catalog?.workspaces ?? []) { workspace in
                        Button(workspace.title) { start(workspace.id) }
                    }
                }
                .disabled(opening || catalog?.canStartCodex != true || catalog?.workspaces.isEmpty != false)
                Spacer()
                Button("Refresh threads", systemImage: "arrow.clockwise") { Task { await load() } }
                    .labelStyle(.iconOnly)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.orange) }
            if let catalog {
                ForEach(catalog.warnings.keys.sorted(), id: \.self) { provider in
                    if let warning = catalog.warnings[provider] { Text(warning).font(.footnote) }
                }
                if !catalog.canStartCodex {
                    Text("Restart the Mac session service to start live Codex threads.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if catalog.workspaces.isEmpty {
                    Text("Open a project first to start a new thread.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if matching.isEmpty { Text("No matching threads").foregroundStyle(.secondary) }
                rows("Active", matching.filter { $0.live == true })
                rows("Pinned", matching.filter { $0.live != true && $0.pinned == true })
                rows("Recent", matching.filter { $0.live != true && $0.pinned != true }
                    .sorted { $0.updatedAt > $1.updatedAt })
            } else if case .failure(let error) = launcher.threadState {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            } else if message == nil {
                ProgressView("Loading threads…")
            }
        }
        .task(id: client.current?.revision) { await load() }
    }

    @ViewBuilder
    private func rows(_ title: String, _ threads: [ThreadSummary]) -> some View {
        if !threads.isEmpty {
            Text(title).font(.headline)
            LazyVStack(spacing: 8) {
                ForEach(threads, id: \.key) { thread in
                    HStack(spacing: 0) {
                        Button {
                            do { try windows.openThread(thread, hostID: hostID) }
                            catch { message = error.localizedDescription }
                        } label: {
                            let repository = launcher.threadRepository(thread)
                            let project = repository?.replacingOccurrences(of: "~local/", with: "", options: .anchored)
                                ?? URL(fileURLWithPath: thread.cwd).lastPathComponent
                            HStack(spacing: 12) {
                                RepositoryAvatar(owner: repository.flatMap(launcher.threadAvatarOwner),
                                                 hostID: hostID, fallbackIcon: "text.bubble")
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(thread.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text("\(thread.provider.title) · \(project)")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                TimelineView(.periodic(from: .now, by: 60)) { context in
                                    Text(thread.age(at: context.date))
                                }
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 8)
                            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                            .contentShape([.interaction, .hoverEffect], UnevenRoundedRectangle(
                                topLeadingRadius: 18, bottomLeadingRadius: 18,
                                bottomTrailingRadius: 8, topTrailingRadius: 8
                            ))
                            .hoverEffect(.highlight)
                        }
                        .buttonStyle(.plain)
                        Menu {
                            Button("Resume in Terminal", systemImage: "terminal") {
                                Task {
                                    do { try await windows.resumeThreadTerminal(thread, hostID: hostID) }
                                    catch { message = error.localizedDescription }
                                }
                            }
                            .disabled(!thread.canResumeTerminal || thread.live == true)
                        } label: {
                            Image(systemName: "ellipsis")
                                .accessibilityHidden(true)
                                .frame(width: 44, height: 44)
                                .background {
                                    Circle().fill(.white.opacity(0.14))
                                        .hoverEffect { effect, isActive, _ in effect.opacity(isActive ? 1 : 0) }
                                        .allowsHitTesting(false)
                                }
                                .contentShape([.interaction, .hoverEffect], Circle())
                                .hoverEffectGroup()
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .accessibilityLabel("Thread actions")
                        .padding(.trailing, 8)
                    }
                    .modifier(LauncherRowSurface(interactive: false))
                }
            }
        }
    }

    private func load() async {
        await launcher.loadThreads(hostID: hostID)
    }

    private func start(_ workspaceID: String) {
        guard !opening else { return }
        let requestID = pendingLaunch.flatMap { $0.workspace == workspaceID ? $0.request : nil } ?? UUID().uuidString
        pendingLaunch = (workspaceID, requestID)
        opening = true
        Task {
            defer { opening = false }
            do {
                let response = try await client.createThread(hostID: hostID, workspaceID: workspaceID, requestID: requestID)
                guard client.current?.id == hostID else { return }
                try windows.openThread(response.thread, hostID: hostID)
                pendingLaunch = nil
                await load()
            } catch { message = error.localizedDescription }
        }
    }
}
