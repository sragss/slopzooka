import SwiftUI

struct ThreadsLauncher: View {
    private static let pageSize = 5

    let hostID: String
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @EnvironmentObject private var launcher: LauncherState

    @State private var message: String?
    @State private var opening = false
    @State private var pendingLaunch: (workspace: String, request: String)?
    @State private var pinnedLimit = Self.pageSize
    @State private var recentLimit = Self.pageSize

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
                rows("Pinned", matching.filter { $0.live != true && $0.pinned == true }, limit: $pinnedLimit)
                rows("Recent", matching.filter { $0.live != true && $0.pinned != true }
                    .sorted { $0.updatedAt > $1.updatedAt }, limit: $recentLimit)
            } else if case .failure(let error) = launcher.threadState {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            } else if message == nil {
                ProgressView("Loading threads…")
            }
        }
        .task(id: client.current?.revision) { await load() }
    }

    @ViewBuilder
    private func rows(_ title: String, _ threads: [ThreadSummary], limit: Binding<Int>? = nil) -> some View {
        let searching = !launcher.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let visibleCount = searching ? threads.count : (limit?.wrappedValue ?? threads.count)
        if !threads.isEmpty {
            Text(title).font(.headline)
            LazyVStack(spacing: 8) {
                ForEach(threads.prefix(visibleCount), id: \.key) { thread in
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
                                                 hostID: hostID, fallbackIcon: repository == nil ? "text.bubble" : "folder")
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
                        LauncherRowMenu(title: "Thread actions") {
                            if thread.provider == .codex {
                                ForEach([false, true], id: \.self) { worktree in
                                    Button(worktree ? "Branch in New Worktree" : "Branch Chat", systemImage: "arrow.branch") {
                                        Task {
                                            do {
                                                try await windows.branchThread(ThreadWindowTarget(
                                                    hostID: hostID, provider: thread.provider, threadID: thread.id), worktree: worktree)
                                                await load()
                                            } catch { message = error.localizedDescription }
                                        }
                                    }
                                    .disabled(!thread.canResumeTerminal)
                                }
                            }
                            Button("Resume in Terminal", systemImage: "terminal") {
                                Task {
                                    do { try await windows.resumeThreadTerminal(thread, hostID: hostID) }
                                    catch { message = error.localizedDescription }
                                }
                            }
                            .disabled(!thread.canResumeTerminal || thread.live == true)
                        }
                    }
                    .modifier(LauncherRowSurface(interactive: false))
                }
                if let limit, visibleCount < threads.count {
                    Button {
                        limit.wrappedValue += Self.pageSize
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "chevron.down")
                                .foregroundStyle(.secondary)
                                .frame(width: 40, height: 40)
                                .accessibilityHidden(true)
                            Text("Show more").font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                        .modifier(LauncherRowSurface())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show more \(title.lowercased()) threads")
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
                try await windows.launchThread(workspaceID: workspaceID, hostID: hostID, requestID: requestID)
                pendingLaunch = nil
                await load()
            } catch { message = error.localizedDescription }
        }
    }
}
