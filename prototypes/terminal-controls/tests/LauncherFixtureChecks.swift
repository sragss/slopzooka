import Foundation

enum LauncherFixtureChecks {
    @MainActor static func run() async throws {
        let repos = LauncherFixtures(scenario: "launcher.repos")
        let host = CompanionClient.hostID
        precondition(repos.state.catalogHostID == host && repos.state.gateway === repos.windows)
        precondition(repos.state.selectedTool == .codex)
        precondition(repos.state.recentRepos.count == 5 && repos.state.recentWorkspaces.count == 5)
        precondition(repos.state.recentWorkspaces.contains { !$0.existsOnDisk })
        repos.state.searchText = "compass"
        precondition(repos.state.filteredRepos.map(\.nameWithOwner) == ["northstar/compass"])
        await repos.state.loadRepositories(hostID: host)
        precondition(repos.state.recentRepos.count == 5)
        let many = LauncherFixtures(scenario: "launcher.repos", repoCount: 30)
        let ids = many.state.filteredRepos.map(\.id)
        precondition(Set(ids).count == 30)
        await many.state.loadRepositories(hostID: host)
        precondition(many.state.filteredRepos.map(\.id) == ids)
        precondition(LauncherFixtures(scenario: "launcher.repos", repoCount: 1).state.filteredRepos.map(\.id) == [ids[0]])
        let empty = LauncherFixtures(scenario: "launcher.empty")
        precondition(empty.state.filteredRepos.isEmpty && empty.state.searchText.isEmpty)
        precondition(empty.state.repoState.value?.githubUnavailable == false)
        let names = LauncherFixtures(scenario: "launcher.long-names")
        precondition(names.state.filteredRepos.first?.nameWithOwner.count ?? 0 > 60)
        let threads = LauncherFixtures(scenario: "launcher.threads")
        let catalog = try await threads.client.threadCatalog(hostID: host)
        precondition(catalog.threads.first?.age(at: LauncherFixtures.now) == "Now")
        precondition(catalog.threads.map(\.key) == threads.state.threadState.value?.threads.map(\.key))
        precondition(threads.windows.runningCodexThreads(hostID: host)?.count == 1)
        precondition(threads.windows.runningTerminals(hostID: host).count == 2)
        let frontends = threads.client.frontends(for: host)
        precondition(frontends.frontends.count == 4 && frontends.windows?.sources.count == 1)
        do {
            try threads.windows.open(id: "terminal-map")
            preconditionFailure("The fixture gateway must not open real windows")
        } catch is CompanionError {}
    }
}
