import Foundation

struct CompanionHealthResponse: Decodable, Equatable {
    static let isDev = Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true
    static let bonjourType = isDev ? "_slopzooka-dev._tcp." : "_slopzooka._tcp."
    var devBuild: String? = nil
    let hostId: String
    let paired: Bool
    let protocolVersion: Int
    let controlOrigin: String
    let logFilePath: String
    var bonjourServiceName: String? = nil
    var computerName: String? = nil
    var diagnosticsVersion: Int? = nil
    var transport: CompanionTransportSupport? = nil

    var displayName: String? {
        [computerName, bonjourServiceName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}

struct CompanionTransportSupport: Decodable, Equatable {
    let version: Int
    let direct: Bool
    let certificateAuthority: String?
}

struct RecentReposResponse: Decodable {
    let repos: [RecentRepoSummary]
    let githubUnavailable: Bool?
}

struct AvailableOwnersResponse: Decodable {
    let owners: [RepoOwnerSummary]
}

struct RepoOwnerSummary: Decodable, Identifiable {
    let login: String
    var id: String { login }
}

struct RecentRepoSummary: Decodable, Identifiable {
    struct OwnerSummary: Decodable {
        let avatarUrl: String
    }

    let nameWithOwner: String
    let isPrivate: Bool
    let defaultBranch: String?
    let owner: OwnerSummary

    var id: String { nameWithOwner }
    var avatarOwner: String? {
        owner.avatarUrl.isEmpty ? nil : nameWithOwner.split(separator: "/").first.map(String.init)
    }
}

struct LaunchWorkspaceResponse: Decodable {
    let branchName: String
    let workspaceId: String
    let repo: RecentRepoSummary
}

struct RecentWorkspacesResponse: Decodable {
    let workspaces: [WorkspaceSummary]
}

struct ArchiveWorkspaceResponse: Decodable {
    let workspace: WorkspaceSummary
}

struct PruneMissingWorkspacesResponse: Decodable {
    let archivedCount: Int
}

struct WorkspaceSummary: Decodable, Identifiable {
    let workspaceId: String
    let repo: RecentRepoSummary
    let branchName: String
    var name: String? = nil
    let existsOnDisk: Bool
    let worktreePath: String?
    let localCheckoutPath: String?
    var origin: String? = nil
    var codexThreadId: String? = nil

    var originTitle: String {
        switch origin {
        case "codex": "Codex"
        case "git": "Git"
        default: "SlopZooka"
        }
    }
    var id: String { workspaceId }
}

struct LaunchFeedback: Equatable {
    enum Style {
        case neutral
        case success
        case error
    }

    let message: String
    let style: Style
}

struct APIErrorResponse: Decodable {
    let error: String
}

// Resolved view data is deliberately not Codable. Persist WindowRecord instead.
struct TerminalWindowPayload: Equatable {
    let id: String
    let workspaceId: String
    let title: String
    let urlString: String
    var projectName: String? = nil
    var workspaceName: String? = nil
    var codexThreadId: String? = nil
    var displayTitle: String { [projectName, workspaceName, title].compactMap { $0 }.joined(separator: " / ") }

    var url: URL? {
        URL(string: urlString)
    }
}

struct FrontendSummary: Equatable, Decodable, Identifiable {
    struct WorktreeLabel: Equatable, Decodable {
        let repo: String
        let worktree: String
    }
    var worktreeLabel: WorktreeLabel? = nil
    let id: String
    let hostname: String
    let url: String
    let transport: String
    let title: String?
    let source: String?
    let status: String?
    let category: String?
    let project: String?
    let workspaceId: String?
    let workspaceVisible: Bool?
    var presentation: PresentationAvailability? = nil
    var displayTitle: String { title ?? hostname }
    var isService: Bool { category == "service" }
}
struct PresentationAvailability: Equatable, Decodable {
    let presentation: String
    let available: Bool
    let reasonCode: String?
    let message: String?
    let alternatives: [String]
}
struct NativeWindowSource: Equatable, Decodable, Identifiable {
    let id: String
    let title: String
    let application: String
    let contentWidth: Double
    let contentHeight: Double
}
struct NativeWindowCatalog: Equatable, Decodable {
    let sources: [NativeWindowSource]
    let state: String
    let presentation: PresentationAvailability
}
struct WindowPermissionReply: Decodable {
    enum Status: String, Decodable { case granted, requested, settingsOpened }
    let status: Status?
}
struct OpenWindowPreviewResponse: Decodable { let source: NativeWindowSource }
struct NativeWindowPayload {
    let source: NativeWindowSource
    let route: CompanionTransportRoute
}
struct FrontendCatalog: Equatable, Decodable {
    var windows: NativeWindowCatalog? = nil
    let frontends: [FrontendSummary]
    let warning: String?

    func visibleFrontends(workspaceID: String?) -> [FrontendSummary] {
        frontends.filter { workspaceID == nil || ($0.workspaceId == workspaceID && $0.workspaceVisible != false && !$0.isService) }
    }
}
struct OpenFrontendResponse: Decodable {
    let frontend: FrontendSummary
    let exposedPort: Int?
    let accessToken: String?
    let gatewayScheme: String?
    let certificateAuthority: String?
}
struct PreviewWindowPayload {
    var nativeWindow: NativeWindowPayload? = nil
    let id: String
    let title: String
    let urlString: String
    var certificateAuthority: String? = nil
    var usesGateway = false
    var url: URL? { URL(string: urlString) }
}

enum TerminalLoadState: Equatable {
    case ended(String)
    case idle
    case loading(String)
    case disconnected
    case loaded
    case failed(String)
}

enum HealthState {
    case reconnecting(String)
    case idle
    case checking
    case success
    case failure(String)

    var connectionError: String? {
        switch self {
        case .failure(let message), .reconnecting(let message): return message
        default: return nil
        }
    }
    var isReconnecting: Bool { if case .reconnecting = self { return true }; return false }
}

struct DiscoveredCompanion: Identifiable, Hashable {
    let id: String
    let name: String
    let candidateHosts: [String]
    var host: String { candidateHosts[0] }
}

enum LaunchTarget: String, CaseIterable, Identifiable, Hashable {
    case codexThread
    case codex
    case claude
    case antigravity
    case opencode
    case terminal

    var id: String { rawValue }

    var title: String {
        switch self {
        case .codexThread:
            return "Codex Chat"
        case .codex:
            return "Codex CLI"
        case .claude:
            return "Claude Code"
        case .antigravity:
            return "Antigravity CLI"
        case .opencode:
            return "OpenCode"
        case .terminal:
            return "Terminal"
        }
    }

    var openTitle: String {
        switch self {
        case .codexThread: "New Codex Chat"
        case .terminal: "Open Terminal"
        case .codex, .antigravity: "Open \(title)"
        case .claude, .opencode: "Open in \(title)"
        }
    }

    var workspaceProfile: String? {
        switch self {
        case .codexThread: LaunchTarget.codex.rawValue
        case .terminal: nil
        default: rawValue
        }
    }
}

enum CatalogState<Value> {
    case idle
    case loading(UUID, previous: Value?)
    case loaded(Value)
    case failure(String, previous: Value?)

    var value: Value? {
        switch self {
        case .idle: nil
        case .loaded(let value): value
        case .loading(_, let previous), .failure(_, let previous): previous
        }
    }
    var requestID: UUID? { if case .loading(let id, _) = self { return id }; return nil }
    var error: String? { if case .failure(let message, _) = self { return message }; return nil }
}

struct CompanionError: LocalizedError {
    let message: String
    var statusCode: Int? = nil
    var errorDescription: String? { message }
}

struct HostSession: Decodable, Identifiable {
    let id: String
    let workspaceId: String
    let title: String
    let cwd: String
    var name: String? = nil
    var projectName: String? = nil
    var workspaceName: String? = nil
    var codexThreadId: String? = nil
    var status: String? = nil
    var ending: Bool? = nil

    var isRunning: Bool { (status ?? "running") == "running" && ending != true }
}
struct HostSessionsResponse: Decodable {
    let sessions: [HostSession]
    var companionInstanceId: String? = nil
    var codexWriters: [ThreadSummary]? = nil
}
struct CreatedSessionResponse: Decodable { let session: HostSession }
struct APIAcknowledgement: Decodable { let ok: Bool }

/// Public issue projection only; diagnostic events never enter this model.
struct BugReportDraft: Decodable, Equatable {
    let draftId: String?
    let body: String
    let account: String?
    let browserURL: URL?

    static func isComposer(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com" && url.port == nil && url.user == nil && url.password == nil
            && url.path == "/sragss/slopzooka/issues/new" && url.fragment == nil
    }

    static func offline(title: String, description: String, around: String) -> Self {
        let body = "## What happened\n\n\(description)\n\n## Incident\n\nTime: \(around)\n\nNo diagnostic snapshot is attached."
        var url = URLComponents(string: "https://github.com/sragss/slopzooka/issues/new")!
        url.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "body", value: body)]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let destination = url.url.flatMap { $0.absoluteString.count <= 7800 ? $0 : nil }
        return Self(draftId: nil, body: body, account: nil, browserURL: destination)
    }
}

struct CoordinatorWorker: Decodable, Identifiable, Equatable {
    var sessionId: String
    var workspaceId: String
    var status: String
    var result: String?
    var error: String?
    var question: CoordinatorQuestion?
    var id: String { sessionId }
}
struct CoordinatorQuestion: Decodable, Equatable {
    var id: String
    var title: String
    var details: String
    var choices: [String]
}
struct CoordinatorTurn: Decodable, Identifiable, Equatable {
    var requestId: String
    var text: String
    var workspaceId: String?
    var sessionId: String?
    var status: String
    var reply: String?
    var workStatus: String?
    var hasActiveWork: Bool?
    var canStopAgent: Bool?
    var agentStopError: String?
    var resultExcerpt: String?
    var id: String { requestId }

    var isWorking: Bool {
        status == "running" || (hasActiveWork ?? (workStatus == "running" || workStatus == "queued"))
    }

    var progress: String {
        if status == "sending" { return "Sending…" }
        if status == "unconfirmed" { return "Delivery not confirmed — retry keeps this request" }
        if status == "queued" { return "Queued" }
        if status == "failed" { return "Request failed" }
        if status == "stopped" && workStatus == nil { return "Ask stopped" }
        if status == "running" { return "Working…" }
        switch workStatus {
        case "queued": return "Queued in terminal · waiting to start"
        case "running": return "Agent working…"
        case "failed": return "Agent task failed"
        case "uncertain": return "Delivery unconfirmed"
        case "unavailable": return "Agent unavailable"
        case "interrupted": return "Interrupted"
        case "completed": return "Completed"
        default: return ""
        }
    }
}
struct CoordinatorSnapshot: Decodable, Equatable {
    var available: Bool
    var acceptsQueuedRequests: Bool?
    var message: String?
    var requestId: String?
    var status: String
    var activity: String?
    var reply: String?
    var workers: [CoordinatorWorker]
    var workerSessionIds: [String]?
    var turns: [CoordinatorTurn]?
}


enum ThreadProvider: String, Codable, CaseIterable {
    case codex, claude

    var title: String { self == .codex ? "Codex" : "Claude Code" }
}

struct ThreadSummary: Codable, Identifiable, Equatable {
    let provider: ThreadProvider
    let id: String
    let title: String
    let cwd: String
    let updatedAt: Double
    let canResumeTerminal: Bool
    var repository: String? = nil
    var model: String? = nil
    var effort: String? = nil
    let pinned: Bool?
    let live: Bool?

    var key: String { "\(provider.rawValue):\(id)" }

    func age(at date: Date) -> String {
        let elapsed = date.timeIntervalSince1970 - updatedAt / 1000
        let units: [(Double, Duration.UnitsFormatStyle.Unit)] = [(86_400, .days), (3_600, .hours), (60, .minutes)]
        for (seconds, unit) in units where elapsed >= seconds {
            let rounded = (elapsed / seconds).rounded(.down) * seconds
            return Duration.seconds(rounded).formatted(.units(allowed: [unit], width: .abbreviated))
        }
        return "Now"
    }
}

struct ThreadCatalog: Decodable {
    struct Workspace: Decodable, Identifiable {
        let id: String
        let title: String
    }

    let threads: [ThreadSummary]
    let warnings: [String: String]
    let workspaces: [Workspace]
    let canStartCodex: Bool
}

struct ThreadCreated: Decodable {
    let thread: ThreadSummary
}

struct ThreadQuestion: Codable {
    struct Option: Codable { let label: String; let description: String? }
    let id: String
    let title: String
    let header: String?
    let options: [Option]
    let allowOther: Bool
    let secret: Bool?
}

struct ThreadQuestionRequest: Codable {
    let id: String
    let questions: [ThreadQuestion]
}

struct ThreadQuestionAnswer: Codable {
    let id: String
    let answer: String
}

struct ThreadHistoryPage: Codable {
    let turns: [ThreadUpdate.Snapshot.Turn]
    let nextCursor: String?
}

struct ThreadRenameResponse: Decodable { let title: String }

struct ThreadUpdate: Codable {
    struct Snapshot: Codable {
        struct Turn: Codable {
            struct Item: Codable {
                let id: String
                let kind: String
                let text: String
                var recordedAt: Double? = nil
                struct Delegation: Codable { let sentAt: Double? }
                let delegation: Delegation?
                // Preserve future actions and statuses when bridging the Mac response to WebKit.
                struct Agent: Codable {
                    struct Target: Codable {
                        let name: String?
                        let status: String?
                    }
                    let action: String
                    let status: String
                    let targets: [Target]
                }
                let agent: Agent?
                var questions: [ThreadQuestion]? = nil
                var answeredQuestionIds: [String]? = nil
                let completedLabel: String?
                let label: String?
                let activeLabel: String?
                let icon: Icon?
                let href: String?
                let imageName: String?
                struct Icon: Codable { let kind: String; let id: String; let name: String? }
                struct Source: Codable { let id: String; let name: String }
                let sources: [Source]?
            }
            let id: String
            let state: String
            let items: [Item]
            var partial: Bool? = nil
            let startedAt: Double?
            let durationMs: Double?
        }
        struct Approval: Codable {
            let id: String
            let title: String
            let detail: String
        }
        let thread: ThreadSummary
        let revision: String
        let turns: [Turn]
        var hasOlderTurns: Bool? = nil
        let approvals: [Approval]
        var questions: [ThreadQuestionRequest]? = nil
        let canSend: Bool
        var canAttachImages: Bool? = nil
        var canEnableWriting: Bool? = nil
        let busy: Bool
    }

    let snapshot: Snapshot?
}

/// The first snapshot is a silent baseline. Unchanged updates leave it intact.
struct ThreadApprovalObservation {
    static let chimeEnabledKey = "threadApprovalChimeEnabled"
    static let chimeDefault = true

    static func chimeEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: chimeEnabledKey) as? Bool ?? chimeDefault
    }

    private var pendingIDs: Set<String>?

    var hasPending: Bool { pendingIDs?.isEmpty == false }

    mutating func observe(_ approvalIDs: [String]) -> Bool {
        let next = Set(approvalIDs)
        let hasNew = pendingIDs.map { !next.isSubset(of: $0) } ?? false
        pendingIDs = next
        return hasNew
    }
}

struct ThreadWindowTarget: Hashable {
    let hostID: String
    let provider: ThreadProvider
    let threadID: String

    var apiPath: String { "/api/threads/\(provider.rawValue)/\(threadID)" }
}
