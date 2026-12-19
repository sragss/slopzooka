import Combine
import SwiftUI

enum WorktreeAction: Hashable {
    case open(LaunchTarget)
    case shared(LaunchTarget)
    case nativeCodex

    var target: LaunchTarget {
        switch self {
        case .open(let tool), .shared(let tool): tool
        case .nativeCodex: .codex
        }
    }
}

@MainActor
final class LauncherState: ObservableObject {
    let client: CompanionClient

    #if LAUNCHER_LAB
    init(client: CompanionClient, hostID: String, repositories: RecentReposResponse,
         workspaces: RecentWorkspacesResponse, threads: ThreadCatalog) {
        self.client = client
        catalogHostID = hostID
        if client.loading {
            repoState = .loading(UUID(), previous: nil)
            workspaceState = .loading(UUID(), previous: nil)
            threadState = .loading(UUID(), previous: nil)
        } else {
            repoState = .loaded(repositories)
            workspaceState = .loaded(workspaces)
            threadState = .loaded(threads)
        }
    }
    #endif

    init(client: CompanionClient) {
        self.client = client
        selectedTool = LaunchTarget(rawValue: UserDefaults.standard.string(forKey: "selectedTool") ?? "") ?? .codex
        client.onConnected = { [weak self] target in
            guard let self else { return }
            self.catalogTask?.cancel()
            // A Mac can reconnect on a new transport revision. A different
            // endpoint can also advertise the same ID and must start clean.
            let endpoint = self.client.catalogEndpoint
            if self.catalogHostID != target.id || self.catalogEndpoint != endpoint || self.client.needsPairing {
                self.availableOwners = []
                self.ownersUnavailable = false
                self.repoState = .idle
                self.workspaceState = .idle
                self.threadState = .idle
            }
            self.catalogEndpoint = endpoint
            self.catalogHostID = target.id
            self.feedback = nil
            guard !self.client.needsPairing else { return }
            self.catalogTask = Task { [weak self] in
                guard let self else { return }
                async let workspaces: Void = self.loadWorkspaces(hostID: target.id)
                async let repositories: Void = self.loadRepositories(hostID: target.id)
                async let owners: Void = self.loadOwners(hostID: target.id)
                _ = await (workspaces, repositories, owners)
            }
        }
    }
    deinit { catalogTask?.cancel() }
    private var catalogEndpoint: URL?
    private var catalogTask: Task<Void, Never>?
    var recentRepos: [RecentRepoSummary] { repoState.value?.repos ?? [] }
    var recentWorkspaces: [WorkspaceSummary] { workspaceState.value?.workspaces ?? [] }
    func voiceNames(for hostID: String?) -> [String] {
        guard let hostID, client.current?.id == hostID else { return [] }
        return (recentRepos.prefix(12).map(\.nameWithOwner) + recentWorkspaces.prefix(12).map(\.name))
            .compactMap { $0 }.filter { !$0.isEmpty && $0.utf16.count <= 256 }
    }
    @Published private(set) var availableOwners: [RepoOwnerSummary] = []
    @Published private(set) var ownersUnavailable = false
    @Published private(set) var catalogHostID: String?
    @Published private(set) var repoState: CatalogState<RecentReposResponse> = .idle
    @Published private(set) var workspaceState: CatalogState<RecentWorkspacesResponse> = .idle
    @Published private(set) var threadState: CatalogState<ThreadCatalog> = .idle
    @Published var selectedTool: LaunchTarget = .codex
    @Published var searchText = ""
    @Published var repoCreationError: String?
    private enum Operation: Equatable {
        case launchRepo(String)
        case reopenWorkspace(String)
        case createRepo(UUID)
        case archiveWorkspace
        case pruneWorkspaces
    }
    @Published private var operation: Operation?
    var busyRepoID: String? { if case .launchRepo(let id) = operation { return id }; return nil }
    var busyWorkspaceID: String? { if case .reopenWorkspace(let id) = operation { return id }; return nil }
    var isCreatingRepo: Bool { if case .createRepo = operation { return true }; return false }
    var isPruningMissingWorkspaces: Bool { operation == .pruneWorkspaces }
    @Published var feedback: LaunchFeedback?
    weak var gateway: WindowGateway?
    var isMutatingWorkspace: Bool { operation != nil }
    var filteredRepos: [RecentRepoSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty
            ? recentRepos : recentRepos.filter { $0.nameWithOwner.localizedCaseInsensitiveContains(query) }
    }
    var worktreeSearchTerms: [String] {
        searchText.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var filteredWorkspaces: [WorkspaceSummary] {
        let terms = worktreeSearchTerms
        guard !terms.isEmpty else { return recentWorkspaces }
        return recentWorkspaces.filter { workspace in
            let fields = [workspace.repo.nameWithOwner, workspace.name, workspace.originTitle,
                          workspace.branchName, workspace.worktreePath]
            let text = fields.compactMap { $0 }.joined(separator: " ")
            return terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    func threadRepository(_ thread: ThreadSummary) -> String? {
        if let repository = thread.repository { return repository }
        // Worktree and checkout paths are Mac paths. Match on directory boundaries.
        let paths = recentWorkspaces.flatMap { workspace in
            [workspace.worktreePath, workspace.localCheckoutPath].compactMap { $0 }
                .map { (path: $0, name: workspace.repo.nameWithOwner) }
        }
        return paths.filter { thread.cwd == $0.path || thread.cwd.hasPrefix($0.path + "/") }
            .max { $0.path.count < $1.path.count }?.name
    }

    func threadAvatarOwner(_ repository: String) -> String? {
        if repository.hasPrefix("~local/") { return nil }
        return repository.split(separator: "/").first.map(String.init)
    }

    func persistSelectedTool() { UserDefaults.standard.set(selectedTool.rawValue, forKey: "selectedTool") }
    func preferredOwnerLogin() -> String? {
        let saved = UserDefaults.standard.string(forKey: "newRepoOwnerLogin")
        return availableOwners.first(where: { $0.login == saved })?.login ?? availableOwners.first?.login
    }

    func loadRepositories(hostID: String) async {
        if let result = await load(\.repoState, hostID: hostID, fetch: client.repositories) {
            publishWidgetProjects(hostID: hostID, repositories: result.repos.map(\.nameWithOwner))
        }
    }
    func loadWorkspaces(hostID: String) async {
        if let result = await load(\.workspaceState, hostID: hostID, fetch: client.workspaces) {
            publishWidgetProjects(hostID: hostID,
                workspaceRepositories: result.workspaces.filter(\.existsOnDisk).map(\.repo.nameWithOwner))
        }
    }
    func loadThreads(hostID: String) async {
        _ = await load(\.threadState, hostID: hostID, fetch: client.threadCatalog)
    }
    private func load<Value>(
        _ state: ReferenceWritableKeyPath<LauncherState, CatalogState<Value>>,
        hostID: String, fetch: @MainActor (String) async throws -> Value
    ) async -> Value? {
        guard !Task.isCancelled, let target = client.current, target.id == hostID else { return nil }
        let requestID = UUID()
        let previous = self[keyPath: state].value
        self[keyPath: state] = .loading(requestID, previous: previous)
        defer {
            // A cancelled view task must not leave the refresh control spinning.
            if self[keyPath: state].requestID == requestID {
                self[keyPath: state] = previous.map(CatalogState.loaded) ?? .idle
            }
        }
        do {
            let result = try await fetch(hostID)
            guard !Task.isCancelled, target == client.current, self[keyPath: state].requestID == requestID else { return nil }
            self[keyPath: state] = .loaded(result)
            return result
        } catch {
            guard !Task.isCancelled, target == client.current, self[keyPath: state].requestID == requestID else { return nil }
            self[keyPath: state] = .failure(error.localizedDescription, previous: previous)
            return nil
        }
    }
    private func publishWidgetProjects(hostID: String, repositories: [String]? = nil, workspaceRepositories: [String]? = nil) {
        guard !Task.isCancelled, client.current?.id == hostID, let file = LauncherWidgetCatalog.sharedFile else { return }
        do {
            try LauncherWidgetCatalog.publish(hostID: hostID, repositories: repositories,
                workspaceRepositories: workspaceRepositories, to: file)
        } catch {
            AppLog("launcher-widget").error("catalog.publish.failed", error: error)
        }
    }
    private func loadOwners(hostID: String) async {
        guard !Task.isCancelled, let target = client.current, target.id == hostID else { return }
        do {
            let result = try await client.owners(hostID: hostID)
            guard !Task.isCancelled, target == client.current else { return }
            availableOwners = result.owners
            ownersUnavailable = false
        } catch {
            guard !Task.isCancelled, target == client.current else { return }
            ownersUnavailable = true
        }
    }

    enum WorkspaceSource: Hashable {
        case repo(String)
        case shared(String)
        case create(String?, String, Bool)
    }

    func prepare(_ source: WorkspaceSource, hostID: String, target: LaunchTarget, requestID: String) async throws -> LaunchWorkspaceResponse {
        let started = operation
        let workspace: LaunchWorkspaceResponse
        switch source {
        case .shared(let id):
            workspace = try await client.createSharedWorktree(hostID: hostID, workspaceID: id, requestID: requestID)
        case .repo(let name):
            workspace = try await client.launchWorkspace(hostID: hostID, nameWithOwner: name,
                profile: target.workspaceProfile, requestID: requestID)
        case .create(let owner, let name, let isPrivate):
            workspace = try await client.createRepository(hostID: hostID, owner: owner, name: name,
                isPrivate: isPrivate, profile: target.workspaceProfile, requestID: requestID)
        }
        try Task.checkCancellation()
        guard operation == started, client.current?.id == hostID else { throw CancellationError() }
        return workspace
    }

    private func launch(_ source: WorkspaceSource, hostID: String) async throws {
        guard let gateway else { throw CancellationError() }
        let workspace = try await gateway.launchProject(source, hostID: hostID, target: selectedTool)
        didLaunch(workspace)
    }

    func launch(_ repo: RecentRepoSummary) async {
        await mutateWorkspace(.launchRepo(repo.id)) { hostID in
            try await launch(.repo(repo.id), hostID: hostID)
        }
    }

    func createRepoAndLaunch(owner: String?, repoName: String, isPrivate: Bool) async -> Bool {
        guard !isMutatingWorkspace, client.isReady, let hostID = client.current?.id else { return false }
        let creation = Operation.createRepo(UUID())
        operation = creation
        repoCreationError = nil
        defer {
            if operation == creation { operation = nil }
        }
        do {
            try await launch(.create(owner, repoName, isPrivate), hostID: hostID)
            if let owner { UserDefaults.standard.set(owner, forKey: "newRepoOwnerLogin") }
            await loadWorkspaces(hostID: hostID)
            await loadRepositories(hostID: hostID)
            return true
        } catch {
            if !Task.isCancelled && operation == creation { repoCreationError = error.localizedDescription }
            return false
        }
    }

    func cancelRepoCreation() {
        guard isCreatingRepo else { return }
        operation = nil
        feedback = LaunchFeedback(message: "Stopped waiting. The repo may still finish creating on your Mac; check your repos before trying again.", style: .neutral)
    }

    func launch(_ workspace: WorkspaceSummary, action: WorktreeAction) async {
        await mutateWorkspace(.reopenWorkspace(workspace.id)) { hostID in
            guard let gateway else { throw CancellationError() }
            if case .open(let target) = action {
                let result = try await client.reopenWorkspace(hostID: hostID, id: workspace.id, profile: target.workspaceProfile)
                try Task.checkCancellation()
                try await gateway.launchWorkspace(workspaceID: result.workspaceId, hostID: hostID, action: action)
                didLaunch(result)
            } else {
                try await gateway.launchWorkspace(workspaceID: workspace.id, hostID: hostID, action: action)
            }
        }
    }

    private func didLaunch(_ workspace: LaunchWorkspaceResponse) {
        feedback = LaunchFeedback(message: "\(workspace.repo.nameWithOwner) • \(workspace.branchName)", style: .success)
    }

    func archive(_ workspace: WorkspaceSummary) async {
        await mutateWorkspace(.archiveWorkspace) { hostID in
            try await client.archiveWorkspace(hostID: hostID, id: workspace.id)
        }
    }
    func pruneMissingWorkspaces() async {
        await mutateWorkspace(.pruneWorkspaces) { hostID in
            let result = try await client.pruneMissingWorkspaces(hostID: hostID)
            feedback = LaunchFeedback(message: "Hidden \(result.archivedCount) missing worktrees", style: .success)
        }
    }

    private func mutateWorkspace(_ nextOperation: Operation, action: @MainActor (String) async throws -> Void) async {
        guard operation == nil, let hostID = client.current?.id else { return }
        operation = nextOperation
        defer { operation = nil }
        do {
            try await action(hostID)
            await loadWorkspaces(hostID: hostID)
        } catch { feedback = LaunchFeedback(message: error.localizedDescription, style: .error) }
    }
}
