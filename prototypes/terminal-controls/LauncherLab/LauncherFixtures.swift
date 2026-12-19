import Foundation

/// A new graph for each scenario keeps search, refresh and selection local to the capture.
@MainActor
final class LauncherFixtures {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    let client: CompanionClient
    let state: LauncherState
    let windows: WindowGateway

    init(scenario: String, repoCount: Int? = nil) {
        let atlas = Self.repo("northstar/atlas", isPrivate: true)
        let compass = Self.repo("northstar/compass")
        let trails = Self.repo("fieldnotes/trails", branch: "develop")
        let repos: [RecentRepoSummary]
        switch scenario {
        case "launcher.empty": repos = []
        case "launcher.long-names":
            repos = [
                Self.repo("northstar/atlas-geospatial-data-pipeline-and-offline-synchronization",
                          branch: "release/offline-routing-and-background-refresh", isPrivate: true),
                Self.repo("fieldnotes/mobile-accessibility-and-internationalization-examples"),
                Self.repo("northstar/compass", branch: "feature/instrumentation-for-multi-region-navigation", isPrivate: true)
            ]
        default:
            let defaults = [atlas, compass, trails, Self.repo("fieldnotes/notebook", isPrivate: true), Self.repo("northstar/tiles")]
            repos = (0..<(repoCount ?? defaults.count)).map { index in
                index < defaults.count ? defaults[index] : Self.repo("northstar/project-\(index + 1)")
            }
        }

        let map = Self.worktree("atlas-map", atlas, "feature/map", name: "Map controls", origin: "codex", threadID: "thread-map")
        let guidance = Self.worktree("compass-nav", compass, "fix/navigation", name: "Route guidance")
        let worktrees = [
            map,
            Self.worktree("atlas-main", atlas, "main", origin: "git"),
            guidance,
            Self.worktree("compass-old", compass, "archive/prototype", available: false),
            Self.worktree("trails-import", trails, "feature/gpx-import", origin: "git")
        ]
        let threads = ThreadCatalog(threads: [
            Self.thread("thread-map", "Refine the map controls", "atlas", minutes: 0, live: true),
            Self.thread("thread-route", "Review route guidance", "compass", minutes: 45, pinned: true),
            Self.thread("thread-gpx", "Import GPX tracks", "trails", minutes: 90, provider: .claude),
            Self.thread("thread-cache", "Tune the offline tile cache", "atlas", minutes: 240),
            Self.thread("thread-icons", "Add labels to trail markers", "trails", minutes: 2_880)
        ], warnings: [:], workspaces: worktrees.filter(\.existsOnDisk).map {
            ThreadCatalog.Workspace(id: $0.id, title: $0.name ?? $0.branchName)
        }, canStartCodex: true)

        let repositories = RecentReposResponse(repos: repos, githubUnavailable: false)
        let workspaces = RecentWorkspacesResponse(workspaces: worktrees)
        let loading = scenario.hasSuffix("-loading")
        client = CompanionClient(repositories: repositories, workspaces: workspaces, threads: threads,
                                 frontends: Self.frontends, loading: loading)
        state = LauncherState(client: client, hostID: CompanionClient.hostID, repositories: repositories,
                              workspaces: workspaces, threads: threads)
        windows = WindowGateway(terminals: loading ? [] : [
            Self.terminal("terminal-map", map, "Codex CLI", focused: true),
            Self.terminal("terminal-nav", guidance, "Shell", focused: false)
        ], writers: loading ? nil : threads.threads.filter { $0.live == true })
        state.gateway = windows
    }

    private static func repo(_ name: String, branch: String = "main", isPrivate: Bool = false) -> RecentRepoSummary {
        RecentRepoSummary(nameWithOwner: name, isPrivate: isPrivate, defaultBranch: branch, owner: .init(avatarUrl: ""))
    }

    private static func worktree(_ id: String, _ repo: RecentRepoSummary, _ branch: String,
                                 name: String? = nil, origin: String? = nil, threadID: String? = nil,
                                 available: Bool = true) -> WorkspaceSummary {
        WorkspaceSummary(workspaceId: id, repo: repo, branchName: branch, name: name, existsOnDisk: available,
                         worktreePath: "/Projects/\(id)", localCheckoutPath: nil, origin: origin, codexThreadId: threadID)
    }

    private static func thread(_ id: String, _ title: String, _ project: String, minutes: Int,
                               provider: ThreadProvider = .codex, live: Bool = false, pinned: Bool = false) -> ThreadSummary {
        ThreadSummary(provider: provider, id: id, title: title, cwd: "/Projects/\(project)",
                      updatedAt: (now.timeIntervalSince1970 - Double(minutes * 60)) * 1000,
                      canResumeTerminal: true, repository: "~local/\(project)", pinned: pinned, live: live)
    }

    private static func terminal(_ id: String, _ workspace: WorkspaceSummary, _ title: String,
                                 focused: Bool) -> TerminalSessionState {
        let payload = TerminalWindowPayload(id: id, workspaceId: workspace.id, title: title, urlString: "",
                                            projectName: workspace.repo.nameWithOwner, workspaceName: workspace.name)
        return TerminalSessionState(payload: payload, isPresented: focused, isFocused: focused)
    }

    private static let frontends = FrontendCatalog(
        windows: NativeWindowCatalog(
            sources: [NativeWindowSource(id: "window:atlas", title: "Atlas", application: "Xcode",
                                         contentWidth: 1280, contentHeight: 800)],
            state: "ready", presentation: PresentationAvailability(
                presentation: "window", available: true, reasonCode: nil, message: nil, alternatives: [])),
        frontends: [
            frontend("web-atlas", "Atlas", "atlas", "atlas-map"),
            frontend("web-compass", "Compass", "compass", "compass-nav", status: "starting"),
            frontend("web-trails", "Trail guide", "trails", "trails-import", status: "stopped"),
            frontend("service-tiles", "Tile service", "tiles", "atlas-map", service: true)
        ], warning: nil)

    private static func frontend(_ id: String, _ title: String, _ name: String, _ workspace: String,
                                 status: String = "ready", service: Bool = false) -> FrontendSummary {
        let hostname = name + ".example.invalid"
        return FrontendSummary(id: id, hostname: hostname, url: "https://" + hostname, transport: "gateway",
                               title: title, source: "local", status: status, category: service ? "service" : "app",
                               project: name, workspaceId: workspace, workspaceVisible: true)
    }
}
