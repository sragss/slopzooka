import Foundation

struct LauncherWidgetProject: Hashable, Sendable {
    static let isDev = Bundle.main.bundleIdentifier?.split(separator: ".").contains("dev") == true
    static let sceneMatch = isDev ? "slopzooka-dev://launcher" : "slopzooka://launcher"
    static let launcherURL = URL(string: sceneMatch)!

    let hostID: String
    let repository: String

    init?(hostID: String, repository: String) {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard !hostID.isEmpty, hostID.utf8.count <= 200, repository.utf8.count <= 300,
            !hostID.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            !repository.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        self.hostID = hostID
        self.repository = repository
    }

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme == Self.launcherURL.scheme, components.host == Self.launcherURL.host,
            components.path == "/project", components.user == nil, components.password == nil,
            components.port == nil, components.fragment == nil,
            let items = components.queryItems, items.count == 2,
            let hostID = items.first(where: { $0.name == "host" })?.value,
            let repository = items.first(where: { $0.name == "repo" })?.value else { return nil }
        self.init(hostID: hostID, repository: repository)
    }

    var url: URL {
        var components = URLComponents()
        components.scheme = Self.launcherURL.scheme
        components.host = Self.launcherURL.host
        components.path = "/project"
        components.queryItems = [URLQueryItem(name: "host", value: hostID), URLQueryItem(name: "repo", value: repository)]
        return components.url!
    }

    var name: String { String(repository.split(separator: "/").last ?? "") }

    func matches(hostID: String?, repository: String) -> Bool {
        self.hostID == hostID && self.repository.caseInsensitiveCompare(repository) == .orderedSame
    }
}

/// Only launcher repository names and the stable Mac ID cross into the extension.
struct LauncherWidgetCatalog: Codable, Equatable {
    private static let groupID = "group.com.samragsdale.SlopZooka" + (LauncherWidgetProject.isDev ? ".dev" : "")
    static var sharedFile: URL? {
        #if os(visionOS)
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)?
            .appendingPathComponent("launcher-projects-v1.json")
        #else
        nil
        #endif
    }

    let hostID: String
    private var repositories: [String] = []
    private var workspaceRepositories: [String] = []

    var projects: [LauncherWidgetProject] {
        var seen: Set<String> = []
        return (repositories + workspaceRepositories).compactMap { name in
            guard seen.insert(name.lowercased()).inserted else { return nil }
            return LauncherWidgetProject(hostID: hostID, repository: name)
        }.sorted { $0.repository.localizedStandardCompare($1.repository) == .orderedAscending }
    }

    static func read(from file: URL) -> Self? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func publish(hostID: String, repositories: [String]? = nil, workspaceRepositories: [String]? = nil,
        to file: URL) throws {
        let previous = read(from: file)
        var next = previous.flatMap { $0.hostID == hostID ? $0 : nil } ?? Self(hostID: hostID)
        if let repositories { next.repositories = repositories }
        if let workspaceRepositories { next.workspaceRepositories = workspaceRepositories }
        guard next != previous else { return }
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
    }
}
