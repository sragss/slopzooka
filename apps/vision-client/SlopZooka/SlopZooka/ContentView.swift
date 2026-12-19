import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var state: LauncherState
    @EnvironmentObject private var client: CompanionClient
    #if LAUNCHER_LAB
    @State private var labImmersive = false
    @State private var section: LauncherSection

    init(labSection: LauncherSection) {
        _section = State(initialValue: labSection)
    }
    #else
    @AppStorage("launcherSection") private var section: LauncherSection = .repos
    #endif
    private enum Sheet: String, Identifiable {
        case settings, newRepo, connection
        var id: String { rawValue }
    }
    @State private var refreshing: Set<LauncherSection> = []
    @State private var activeSheet: Sheet?
    @State private var widgetProject: LauncherWidgetProject?
    @State private var createRepoTask: Task<Void, Never>?
    @FocusState private var projectSearchFocused: Bool
    @State private var collapsedRepos: Set<String> = []

    var body: some View {
        Group {
            if client.hasWorkspace {
                workspace.frame(minWidth: 760, maxWidth: .infinity, minHeight: 500, maxHeight: .infinity)
            } else {
                #if !LAUNCHER_LAB
                MacConnectionFlow(isSetup: true)
                    .frame(maxWidth: 550)
                    .frame(minWidth: 550, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
                #endif
            }
        }
        .glassBackgroundEffect(in: AppCorners.panel)
        #if !LAUNCHER_LAB
        .sheet(item: $activeSheet, onDismiss: {
            createRepoTask?.cancel()
            createRepoTask = nil
            state.cancelRepoCreation()
        }) { sheet in
            switch sheet {
            case .settings:
                LauncherSettingsView()
            case .connection:
                MacConnectionFlow(isSetup: false)
                    .frame(width: 540, height: 620)
            case .newRepo:
                NewRepoSheetView(
                    owners: state.availableOwners,
                    ownersUnavailable: state.ownersUnavailable,
                    suggestedOwnerLogin: state.preferredOwnerLogin(),
                    selectedTool: state.selectedTool,
                    isSubmitting: state.isCreatingRepo,
                    error: state.repoCreationError
                ) { owner, repoName, isPrivate in
                    createRepoTask = Task {
                        let didCreate = await state.createRepoAndLaunch(
                            owner: owner, repoName: repoName, isPrivate: isPrivate)
                        guard !Task.isCancelled else { return }
                        if didCreate { activeSheet = nil }
                    }
                }
            }
        }
        #endif
        .onChange(of: section) { _, _ in state.searchText = "" }
        .onChange(of: state.catalogHostID) { _, _ in collapsedRepos.removeAll() }
        #if !LAUNCHER_LAB
        .onChange(of: state.selectedTool) { _, _ in
            state.persistSelectedTool()
        }
        .onOpenURL { url in
            let project = LauncherWidgetProject(url: url)
            guard project != nil || url == LauncherWidgetProject.launcherURL else { return }
            projectSearchFocused = false
            widgetProject = project
            section = .repos
            AppLog("launcher-widget").info("shortcut.opened", ["hasProject": String(project != nil)])
        }
        .handlesExternalEvents(preferring: [LauncherWidgetProject.sceneMatch], allowing: [LauncherWidgetProject.sceneMatch])
        #endif
    }

    enum LauncherSection: String, CaseIterable, Identifiable {
        case threads = "Threads", running = "Running", repos = "Projects", worktrees = "Terminals", frontends = "Frontends"
        var id: Self { self }
        var title: String {
            switch self {
            case .repos: "Repos"
            case .worktrees: "Worktrees"
            default: rawValue
            }
        }
        var icon: String {
            switch self {
            case .repos: "folder"
            case .worktrees: "point.topleft.down.to.point.bottomright.curvepath"
            case .threads: "text.bubble"
            case .running: "play.circle"
            case .frontends: "globe"
            }
        }
    }

    private var workspace: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 20) {
                Text("SlopZooka").font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader).padding(.horizontal, 12)
                VStack(spacing: 4) {
                    ForEach(LauncherSection.allCases) { item in
                        if item == .frontends { Divider().padding(.vertical, 8) }
                        sidebarRow(item.title, icon: item.icon, selected: section == item) { section = item }
                    }
                }
                Spacer()
                VStack(spacing: 4) {
                    sidebarRow("Ask SlopZooka", icon: "mic") { windows.openCoordinator() }
                    sidebarRow("Settings", icon: "gearshape") { activeSheet = .settings }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 24).frame(width: 230)
            .background(.black.opacity(0.12))
            #if LAUNCHER_LAB
            .labLauncherBounds("sidebar")
            #endif
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(section.title).font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    #if LAUNCHER_LAB
                    .labLauncherBounds("title")
                    #endif
                    Spacer()
                    #if LAUNCHER_LAB
                    ImmersiveShortcut(active: labImmersive, busy: false) { labImmersive.toggle() }
                    #else
                    ImmersiveWorkspaceControl(quick: true)
                    #endif
                    Button {
                        activeSheet = .connection
                    } label: {
                        Label {
                            Text(client.launcherConnectionLabel).lineLimit(1)
                        } icon: {
                            Image(systemName: client.isReady || client.isActivelyReconnecting
                                  ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark")
                                .foregroundStyle(client.isActivelyReconnecting ? Color.cyan : (client.isReady ? .primary : .orange))
                                .overlay {
                                    if client.isActivelyReconnecting { ConnectionActivityRing().frame(width: 25, height: 25) }
                                }
                                .accessibilityHidden(true)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                    #if LAUNCHER_LAB
                    .labLauncherBounds("connection")
                    #endif
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens connection controls")
                }
                .padding(.horizontal, 36).padding(.vertical, 24)
                #if LAUNCHER_LAB
                .labLauncherBounds("header")
                #endif
                Divider()
                if section == .worktrees || (section == .repos && !widgetNeedsConnection) || section == .threads {
                    launchControls.padding(.horizontal, 36).padding(.top, 16)
                    #if LAUNCHER_LAB
                    .labLauncherBounds("controls")
                    #endif
                }
                if let prompt = searchPrompt {
                    HStack(spacing: 12) {
                        searchField(prompt)
                        Button {
                            guard let hostID = state.catalogHostID else { return }
                            let tab = section
                            Task { await refresh(tab, hostID: hostID) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .opacity(refreshInProgress ? 0 : 1)
                                .overlay { if refreshInProgress { ProgressView().controlSize(.small) } }
                        }
                        .accessibilityLabel(refreshInProgress ? "Refreshing \(section.title)" : "Refresh \(section.title)")
                        .disabled(!client.isReady || state.isMutatingWorkspace || refreshInProgress)
                    }
                    .padding(.horizontal, 36).padding(.top, 12)
                }
                ScrollViewReader { reader in
                    ScrollView {
                        launcherMode.frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.horizontal, 36).padding(.vertical, 20)
                            .id(section)
                            #if LAUNCHER_LAB
                            .labLauncherBounds(section.labContentKey)
                            #endif
                    }
                    .scrollIndicators(.hidden)
                    #if LAUNCHER_LAB
                    .labLauncherBounds("viewport")
                    #endif
                    .onChange(of: state.searchText) { _, _ in
                        reader.scrollTo(section, anchor: .top)
                    }
                }
            }
        }
    }

    private func sidebarRow(_ title: String, icon: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        let shape = AppCorners.surface
        return Button(action: action) {
            Label {
                Text(title).font(.body.weight(selected ? .semibold : .regular))
            } icon: {
                Image(systemName: icon).font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected ? Color.cyan : Color.secondary)
                    .frame(width: 28, height: 28).accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .background(.white.opacity(selected ? 0.16 : 0), in: shape)
            .contentShape([.interaction, .hoverEffect], shape)
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var launcherMode: some View {
        // A saved Mac can restore the launcher before a route is available.
        // Once connection fails there is no catalog request to finish loading.
        if client.needsPairing || (client.current == nil && client.healthState.connectionError != nil && !client.isActivelyReconnecting) {
            VStack(alignment: .leading, spacing: 12) {
                compactEmptyView(client.needsPairing
                    ? "Pair with your Mac to continue."
                    : "Connect to your Mac to load this list.")
                Button("Connection Settings") { activeSheet = .connection }
            }
        } else {
            launcherContent
        }
    }

    private var launcherContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let feedback = state.feedback { feedbackBanner(feedback) }
            switch section {
            case .repos:
                if let widgetProject, widgetNeedsConnection {
                    widgetProjectHeading(widgetProject)
                    compactEmptyView("Connect to the Mac you selected this project from.")
                    Button("Connection Settings") { activeSheet = .connection }
                } else {
                    projectsContent
                }
            case .worktrees:
                quickWorkspaceContent(state.filteredWorkspaces, emptyMessage:
                    state.worktreeSearchTerms.isEmpty ? "Your worktrees will appear here." : "No matching worktrees.")
            case .threads:
                if let hostID = state.catalogHostID {
                    ThreadsLauncher(hostID: hostID).id(hostID).disabled(!client.isReady)
                } else { LauncherLoadingRows(section: .threads) }
            case .running:
                if let hostID = state.catalogHostID {
                    RunningLauncher(hostID: hostID).id(hostID)
                } else { LauncherLoadingRows(section: .running) }
            case .frontends:
                FrontendListView(hostID: state.catalogHostID).disabled(!client.isReady)
            }
        }
    }

    private var widgetNeedsConnection: Bool {
        guard let widgetProject else { return false }
        return widgetProject.hostID != client.current?.id
    }

    private var searchPrompt: String? {
        switch section {
        case .repos: widgetProject == nil ? "Search repos" : nil
        case .worktrees: "Search repos, branches or paths"
        case .threads: "Search threads or repos"
        case .running: "Search running sessions"
        case .frontends: nil
        }
    }

    private var refreshInProgress: Bool {
        if refreshing.contains(section) { return true }
        switch section {
        case .repos: return state.repoState.requestID != nil
        case .worktrees: return state.workspaceState.requestID != nil
        case .threads: return state.threadState.requestID != nil
        case .running, .frontends: return false
        }
    }

    private func refresh(_ tab: LauncherSection, hostID: String) async {
        guard refreshing.insert(tab).inserted else { return }
        defer { refreshing.remove(tab) }
        switch tab {
        case .repos: await state.loadRepositories(hostID: hostID)
        case .worktrees: await state.loadWorkspaces(hostID: hostID)
        case .threads: await state.loadThreads(hostID: hostID)
        case .running: await client.refreshSessions(hostID: hostID, force: true)
        case .frontends: break
        }
    }

    @ViewBuilder
    private var launchControls: some View {
        if section == .threads {
            HStack {
                Spacer()
                NewThreadMenu(hostID: state.catalogHostID ?? "")
                    .id(state.catalogHostID).disabled(!client.isReady || state.catalogHostID == nil)
            }
        } else {
            workspaceControls
        }
    }

    private var workspaceControls: some View {
        HStack {
            Picker("Open with", selection: $state.selectedTool) {
                ForEach(LaunchTarget.allCases) { target in Text(target.title).tag(target) }
            }
            .pickerStyle(.menu)
            .disabled(state.isMutatingWorkspace)
            Spacer()
            if section == .repos {
                Button("New Repo…", systemImage: "plus") {
                    state.repoCreationError = nil
                    activeSheet = .newRepo
                }
                .disabled(!client.isReady || state.isMutatingWorkspace)
            } else {
                let exitedTerminals = windows.terminalSessions.filter {
                    !$0.isRunning && windows.reference(for: $0.id)?.hostID == state.catalogHostID
                }
                Menu("More", systemImage: "ellipsis") {
                    if !exitedTerminals.isEmpty {
                        Menu("Exited Terminals", systemImage: "terminal") {
                            ForEach(exitedTerminals) { session in
                                Button(session.payload.displayTitle) {
                                    do { try windows.open(id: session.id) }
                                    catch { state.feedback = LaunchFeedback(message: error.localizedDescription, style: .error) }
                                }
                            }
                        }
                    }
                    Button("Hide Missing Worktrees") { Task { await state.pruneMissingWorkspaces() } }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("More worktree actions")
                .disabled(!client.isReady || state.isMutatingWorkspace)
            }
        }
    }

    private var projectsContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let widgetProject {
                widgetProjectHeading(widgetProject)
            }
            if state.repoState.value?.githubUnavailable == true {
                HStack {
                    Text("GitHub repos are unavailable on your Mac.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry") {
                        if let hostID = client.current?.id { Task { await state.loadRepositories(hostID: hostID) } }
                    }
                    .disabled(!client.isReady)
                }
                .font(.footnote)
            }
            quickRepoContent.disabled(!client.isReady)
            if let widgetProject {
                Divider()
                quickWorkspaceContent(state.recentWorkspaces.filter {
                    widgetProject.matches(hostID: state.catalogHostID, repository: $0.repo.nameWithOwner)
                }, emptyMessage: "No worktrees for this project.")
            }
        }
    }

    private func searchField(_ prompt: String) -> some View {
        HStack(spacing: 12) {
            TextField(prompt, text: $state.searchText)
                .textFieldStyle(.plain)
                .focused($projectSearchFocused)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .hoverEffectDisabled()
            if state.searchText.isEmpty {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            } else {
                Button {
                    state.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .contentShape([.interaction, .hoverEffect], AppCorners.surface)
        #if LAUNCHER_LAB
        .labLauncherBounds("search")
        #endif
        .onTapGesture { projectSearchFocused = true }
        .background {
            AppCorners.surface
                .fill(.white)
                .hoverEffect { effect, isActive, _ in
                    effect.opacity(isActive ? 0.16 : 0.08)
                }
        }
        .overlay {
            AppCorners.surface
                .strokeBorder(.white.opacity(projectSearchFocused ? 0.4 : 0.16), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func widgetProjectHeading(_ project: LauncherWidgetProject) -> some View {
        HStack {
            Label(project.repository, systemImage: "folder")
                .font(.headline)
            Spacer()
            Button("All Projects") { widgetProject = nil }
        }
    }

    private var matchingRepos: [RecentRepoSummary] {
        guard let widgetProject else { return state.filteredRepos }
        return state.recentRepos.filter { widgetProject.matches(hostID: client.current?.id, repository: $0.nameWithOwner) }
    }

    @ViewBuilder
    private func worktreeHeading(_ repo: String, count: Int, canCollapse: Bool) -> some View {
        let collapsed = collapsedRepos.contains(repo)
        let heading = LauncherHeading(title: repo, count: count, collapsed: canCollapse ? collapsed : nil)
            .background(.regularMaterial, in: AppCorners.compact)
            .contentShape([.interaction, .hoverEffect], AppCorners.compact)
            .accessibilityLabel("\(repo), \(count) \(count == 1 ? "worktree" : "worktrees")")
        if canCollapse {
            Button {
                if collapsed { collapsedRepos.remove(repo) } else { collapsedRepos.insert(repo) }
            } label: { heading }
            .buttonStyle(.plain)
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        } else {
            heading
        }
    }

    @ViewBuilder
    private func quickWorkspaceContent(_ workspaces: [WorkspaceSummary], emptyMessage: String) -> some View {
        if let error = state.workspaceState.error { LauncherNotice(message: error, failure: true) }
        if state.workspaceState.value != nil {
            if workspaces.isEmpty {
                compactEmptyView(emptyMessage)
            } else {
                let groups = Dictionary(grouping: workspaces) { $0.repo.nameWithOwner }
                let order = orderedWorktreeRepos(in: groups)
                let sessions = state.catalogHostID.map { windows.runningTerminals(hostID: $0) } ?? []
                let sessionsByWorktree = Dictionary(grouping: sessions, by: \.payload.workspaceId)
                let canCollapse = section == .worktrees && state.worktreeSearchTerms.isEmpty
                LazyVStack(alignment: .leading, spacing: 10, pinnedViews: [.sectionHeaders]) {
                    ForEach(order, id: \.self) { repo in
                        let rows = groups[repo] ?? []
                        Section {
                            if !canCollapse || !collapsedRepos.contains(repo) {
                                ForEach(rows) { workspace in
                                    workspaceRow(workspace, sessionCount: sessionsByWorktree[workspace.id]?.count ?? 0)
                                }
                            }
                        } header: {
                            worktreeHeading(repo, count: rows.count, canCollapse: canCollapse)
                        }
                    }
                }
            }
        } else if state.workspaceState.error == nil {
            LauncherLoadingRows(section: .worktrees)
        }
    }

    private func orderedWorktreeRepos(in groups: [String: [WorkspaceSummary]]) -> [String] {
        var remaining = Set(groups.keys)
        let catalogOrder = state.recentRepos.map(\.nameWithOwner).filter { remaining.remove($0) != nil }
        return catalogOrder + remaining.sorted()
    }

    @ViewBuilder
    private func workspaceRow(_ workspace: WorkspaceSummary, sessionCount: Int) -> some View {
        let tool = state.selectedTool
        let name = workspace.name ?? workspace.branchName
        let row = WorkspaceRowView(workspace: workspace, selectedTool: tool,
                                   isBusy: state.busyWorkspaceID == workspace.id,
                                   sessionCount: sessionCount, lastKnown: !client.isReady)
        LauncherRow(enabled: client.isReady && workspace.existsOnDisk) {
            projectSearchFocused = false
            Task { await state.launch(workspace, action: .open(tool)) }
        } label: {
            row
        } actions: {
            if client.isReady {
                if let threadID = workspace.codexThreadId, let hostID = state.catalogHostID {
                    Button {
                        do { try windows.openThread(ThreadWindowTarget(hostID: hostID, provider: .codex, threadID: threadID)) }
                        catch { state.feedback = LaunchFeedback(message: error.localizedDescription, style: .error) }
                    } label: {
                        Image(systemName: "bubble.left").frame(width: 44, height: 44)
                            .contentShape([.interaction, .hoverEffect], Circle())
                            .hoverEffect(.highlight)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open saved Codex chat for \(name)")
                    .help("Open saved Codex chat")
                }
                LauncherRowMenu(title: "More actions for \(name)") {
                    if workspace.existsOnDisk {
                        Button("New Shared Worktree · \(tool.title)", systemImage: "arrow.branch") {
                            Task { await state.launch(workspace, action: .shared(tool)) }
                        }
                        Button("New Codex Worktree · CLI", systemImage: "arrow.triangle.branch") {
                            Task { await state.launch(workspace, action: .nativeCodex) }
                        }
                        Divider()
                    }
                    Button("Hide in SlopZooka", systemImage: "eye.slash") {
                        Task { await state.archive(workspace) }
                    }
                }
            }
        }
        .disabled(state.isMutatingWorkspace)
    }

    @ViewBuilder
    private var quickRepoContent: some View {
        if let error = state.repoState.error { LauncherNotice(message: error, failure: true) }
        if state.repoState.value != nil {
            let quickRepos = matchingRepos

            if quickRepos.isEmpty {
                compactEmptyView(widgetProject == nil && state.searchText.isEmpty
                    ? "No recent repositories yet." : "No matching repositories.")
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(quickRepos) { repo in
                        LauncherRow {
                            projectSearchFocused = false
                            Task { await state.launch(repo) }
                        } label: {
                            RepoRowView(repo: repo, hostID: state.catalogHostID,
                                        isBusy: state.busyRepoID == repo.id, selectedTool: state.selectedTool)
                        } actions: {}
                        .disabled(state.isMutatingWorkspace)
                    }
                }
            }
        } else if state.repoState.error == nil {
            LauncherLoadingRows(section: .repos)
        }
    }

    private func feedbackBanner(_ feedback: LaunchFeedback) -> some View {
        HStack(spacing: 10) {
            Image(systemName: feedbackIconName(for: feedback.style))
                .foregroundStyle(feedbackColor(for: feedback.style))
                .accessibilityHidden(true)

            Text(feedback.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(2)
            Button {
                state.feedback = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain).accessibilityLabel("Dismiss status")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.thinMaterial, in: AppCorners.surface)
    }

    private func feedbackColor(for style: LaunchFeedback.Style) -> AnyShapeStyle {
        switch style {
        case .neutral:
            return AnyShapeStyle(.secondary)
        case .success:
            return AnyShapeStyle(.green)
        case .error:
            return AnyShapeStyle(.orange)
        }
    }

    private func feedbackIconName(for style: LaunchFeedback.Style) -> String {
        switch style {
        case .neutral:
            return "info.circle"
        case .success:
            return "checkmark.circle"
        case .error:
            return "exclamationmark.triangle"
        }
    }

    private func compactEmptyView(_ message: String) -> some View {
        LauncherNotice(message: message)
            #if LAUNCHER_LAB
            .labLauncherBounds("empty")
            #endif
    }
}


struct ImmersiveShortcut: View {
    let active: Bool
    let busy: Bool
    let action: () -> Void

    var body: some View {
        let title = active ? "Exit Immersive" : "Immersive"
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: "visionpro").fixedSize()
                Image(systemName: "visionpro")
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(active ? Color.cyan : Color.primary)
            .opacity(busy ? 0 : 1)
            .overlay { if busy { ProgressView().controlSize(.small) } }
        }
        .buttonStyle(.bordered)
        .disabled(busy)
        .accessibilityLabel(active ? "Exit immersive mode" : "Enter immersive mode")
        .help(active ? "Exit immersive mode" : "Enter immersive mode")
    }
}
