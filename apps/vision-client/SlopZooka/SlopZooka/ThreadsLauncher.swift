import SwiftUI

struct ThreadsLauncher: View {
    private static let pageSize = 5

    let hostID: String
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @EnvironmentObject private var launcher: LauncherState

    @State private var message: String?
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
        VStack(alignment: .leading, spacing: 10) {
            if let message { Text(message).font(.footnote).foregroundStyle(.orange) }
            if let error = launcher.threadState.error { LauncherNotice(message: error, failure: true) }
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
                if matching.isEmpty { LauncherNotice(message: "No matching threads.") }
                rows("Active", matching.filter { $0.live == true })
                rows("Pinned", matching.filter { $0.live != true && $0.pinned == true }, limit: $pinnedLimit)
                rows("Recent", matching.filter { $0.live != true && $0.pinned != true }
                    .sorted { $0.updatedAt > $1.updatedAt }, limit: $recentLimit)
            } else if launcher.threadState.error == nil {
                LauncherLoadingRows(section: .threads)
            }
        }
        .task(id: client.current?.revision) { await load() }
    }

    @ViewBuilder
    private func rows(_ title: String, _ threads: [ThreadSummary], limit: Binding<Int>? = nil) -> some View {
        let searching = !launcher.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let visibleCount = searching ? threads.count : (limit?.wrappedValue ?? threads.count)
        if !threads.isEmpty {
            LauncherHeading(title: title, count: threads.count)
            LazyVStack(spacing: 10) {
                ForEach(threads.prefix(visibleCount), id: \.key) { thread in
                    LauncherRow {
                        do { try windows.openThread(thread, hostID: hostID) }
                        catch { message = error.localizedDescription }
                    } label: {
                        ThreadRowLabel(thread: thread, hostID: hostID, context: thread.provider.title)
                    } actions: {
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

}

struct ThreadRowLabel: View {
    @EnvironmentObject private var launcher: LauncherState
    let thread: ThreadSummary
    let hostID: String
    let context: String

    var body: some View {
        let repository = launcher.threadRepository(thread)
        let project = repository?.replacingOccurrences(of: "~local/", with: "", options: .anchored)
            ?? URL(fileURLWithPath: thread.cwd).lastPathComponent
        LauncherRowLabel(title: thread.title, detail: project.isEmpty ? context : "\(context) · \(project)") {
            RepositoryAvatar(owner: repository.flatMap(launcher.threadAvatarOwner),
                             hostID: hostID, fallbackIcon: repository == nil ? "text.bubble" : "folder")
        } accessory: {
            TimelineView(.periodic(from: .now, by: 60)) { tick in
                #if LAUNCHER_LAB
                Text(thread.age(at: LauncherFixtures.now))
                #else
                Text(thread.age(at: tick.date))
                #endif
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

struct NewThreadMenu: View {
    let hostID: String
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var launcher: LauncherState
    @State private var opening = false

    var body: some View {
        let catalog = launcher.threadState.value
        Menu("New Codex thread", systemImage: "plus") {
            ForEach(catalog?.workspaces ?? []) { workspace in
                Button(workspace.title) { start(workspace.id) }
            }
        }
        .disabled(opening || catalog?.canStartCodex != true || catalog?.workspaces.isEmpty != false)
    }

    private func start(_ workspaceID: String) {
        guard !opening else { return }
        opening = true
        Task {
            defer { opening = false }
            do {
                try await windows.launchWorkspace(workspaceID: workspaceID, hostID: hostID, action: .open(.codexThread))
                await launcher.loadThreads(hostID: hostID)
            } catch { launcher.feedback = LaunchFeedback(message: error.localizedDescription, style: .error) }
        }
    }
}
