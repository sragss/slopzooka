import SwiftUI

// Compile only in the lab target. Keep the production catalogs and state,
// but give view actions no path to a Mac, a real session or a shared file.
private let readOnly = CompanionError(message: "This action is unavailable in the launcher lab.")

struct ConnectedHost: Equatable {
    let id: String
    let revision = 1
}

enum CompanionTransportRoute {}

struct LauncherWidgetProject {
    let hostID: String
    let repository: String
    func matches(hostID: String?, repository: String) -> Bool { false }
}

enum LauncherWidgetCatalog {
    static let sharedFile: URL? = nil
    static func publish(hostID: String, repositories: [String]?, workspaceRepositories: [String]?, to file: URL) throws {
        throw readOnly
    }
}

@MainActor
final class CompanionClient: ObservableObject {
    static let hostID = "launcher-fixture"
    let current: ConnectedHost? = ConnectedHost(id: hostID)
    let catalogEndpoint: URL? = nil
    let launcherConnectionLabel = "Studio Mac"
    let hasWorkspace = true
    let isReady = true
    let needsPairing = false
    let healthState: HealthState = .success
    let isActivelyReconnecting = false
    let pairedHostIDs: Set<String> = [hostID]
    var onConnected: ((ConnectedHost) -> Void)?

    let loading: Bool
    private let repos: RecentReposResponse
    private let trees: RecentWorkspacesResponse
    private let threads: ThreadCatalog
    private let catalog: FrontendCatalog

    init(repositories: RecentReposResponse, workspaces: RecentWorkspacesResponse, threads: ThreadCatalog,
         frontends: FrontendCatalog, loading: Bool = false) {
        self.loading = loading
        repos = repositories
        trees = workspaces
        self.threads = threads
        catalog = loading ? FrontendCatalog(frontends: [], warning: nil) : frontends
    }

    // Keep cold requests pending until the scene changes and SwiftUI cancels the task.
    private func waitForCatalog() async throws {
        while loading { try await Task.sleep(for: .seconds(60)) }
    }

    func repositories(hostID: String) async throws -> RecentReposResponse {
        try await waitForCatalog()
        return repos
    }
    func workspaces(hostID: String) async throws -> RecentWorkspacesResponse {
        try await waitForCatalog()
        return trees
    }
    func threadCatalog(hostID: String) async throws -> ThreadCatalog {
        try await waitForCatalog()
        return threads
    }
    func owners(hostID: String) async throws -> AvailableOwnersResponse { AvailableOwnersResponse(owners: []) }
    func sessionLoadError(for hostID: String) -> String? { nil }
    func hasSessionSnapshot(for hostID: String) -> Bool { !loading }
    func hasFrontendCatalog(for hostID: String?) -> Bool { !loading }
    func frontends(for hostID: String?) -> FrontendCatalog { catalog }
    func refreshFrontends(hostID: String, force: Bool) async {}
    func refreshSessions(hostID: String, force: Bool = false) async { try? await waitForCatalog() }
    func frontendOpenError(id: String, hostID: String) -> String? {
        guard let frontend = catalog.frontends.first(where: { $0.id == id }), frontend.status != "stopped" else {
            return "Start this app on your Mac first."
        }
        return nil
    }

    func repositoryAvatar(hostID: String, owner: String) async throws -> Data { throw readOnly }
    func windowPermission(hostID: String, settings: Bool) async throws -> WindowPermissionReply { throw readOnly }
    func addFrontend(hostID: String, url: String) async throws { throw readOnly }
    func removeFrontend(hostID: String, id: String) async throws { throw readOnly }
    func createSharedWorktree(hostID: String, workspaceID: String, requestID: String) async throws -> LaunchWorkspaceResponse {
        throw readOnly
    }
    func launchWorkspace(hostID: String, nameWithOwner: String, profile: String?, requestID: String) async throws -> LaunchWorkspaceResponse {
        throw readOnly
    }
    func createRepository(hostID: String, owner: String?, name: String, isPrivate: Bool,
                          profile: String?, requestID: String) async throws -> LaunchWorkspaceResponse { throw readOnly }
    func reopenWorkspace(hostID: String, id: String, profile: String?) async throws -> LaunchWorkspaceResponse { throw readOnly }
    func archiveWorkspace(hostID: String, id: String) async throws { throw readOnly }
    func pruneMissingWorkspaces(hostID: String) async throws -> PruneMissingWorkspacesResponse { throw readOnly }
}

struct TerminalSessionState: Identifiable {
    let payload: TerminalWindowPayload
    var id: String { payload.id }
    let isPresented: Bool
    let isFocused: Bool
    let isRunning = true
    let loadState: TerminalLoadState = .loaded
}

@MainActor
final class WindowGateway: ObservableObject {
    let terminalSessions: [TerminalSessionState]
    private let writers: [ThreadSummary]?

    init(terminals: [TerminalSessionState], writers: [ThreadSummary]?) {
        terminalSessions = terminals
        self.writers = writers
    }

    struct Reference { let hostID: String }
    func reference(for id: String) -> Reference? {
        terminalSessions.contains { $0.id == id } ? Reference(hostID: CompanionClient.hostID) : nil
    }
    func runningTerminals(hostID: String) -> [TerminalSessionState] { terminalSessions }
    func runningCodexThreads(hostID: String) -> [ThreadSummary]? { writers }

    func openCoordinator() {}
    func open(id: String) throws { throw readOnly }
    func openThread(_ thread: ThreadSummary, hostID: String) throws { throw readOnly }
    func openThread(_ target: ThreadWindowTarget) throws { throw readOnly }
    func openPreview(_ frontend: FrontendSummary, hostID: String, sessionID: String?) throws { throw readOnly }
    func openWindowPreview(_ source: NativeWindowSource, hostID: String) throws { throw readOnly }
    func branchThread(_ target: ThreadWindowTarget, worktree: Bool) async throws { throw readOnly }
    func resumeThreadTerminal(_ thread: ThreadSummary, hostID: String) async throws { throw readOnly }
    func endSession(id: String) async throws { throw readOnly }
    func endThreadSession(_ target: ThreadWindowTarget) async throws { throw readOnly }
    func launchProject(_ source: LauncherState.WorkspaceSource, hostID: String, target: LaunchTarget) async throws -> LaunchWorkspaceResponse {
        throw readOnly
    }
    func launchWorkspace(workspaceID: String, hostID: String, action: WorktreeAction) async throws { throw readOnly }
}
