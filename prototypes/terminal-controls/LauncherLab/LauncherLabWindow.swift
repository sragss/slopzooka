import SwiftUI

private struct LauncherBounds: PreferenceKey {
    static let defaultValue: [String: [Anchor<CGRect>]] = [:]

    static func reduce(value: inout [String: [Anchor<CGRect>]], nextValue: () -> [String: [Anchor<CGRect>]]) {
        value.merge(nextValue(), uniquingKeysWith: +)
    }
}

extension View {
    func labLauncherBounds(_ name: String) -> some View {
        transformAnchorPreference(key: LauncherBounds.self, value: .bounds) { anchors, bounds in
            anchors[name, default: []].append(bounds)
        }
    }
}

extension ContentView.LauncherSection {
    // A cosmetic edit can change the displayed title without changing the fixture.
    var labID: String {
        switch self {
        case .repos: "repos"
        case .worktrees: "worktrees"
        case .threads: "threads"
        case .running: "running"
        case .frontends: "frontends"
        }
    }

    var labContentKey: String { "content." + labID }
}

private struct LauncherObservation: Encodable, Equatable {
    let section: String
    let frames: [String: LabFrame]
    var repos: Int?
}

@MainActor
private final class LauncherScene {
    let monitor = LabWindowProbe.Monitor()
    let id: String
    let scenario: String
    let section: ContentView.LauncherSection
    let size: CGSize
    let fixtures: LauncherFixtures

    init(_ request: LabRequest) throws {
        guard request.action == nil, let scenario = request.scenario else { throw InvalidRequest() }
        if scenario == "launcher.empty" || scenario == "launcher.long-names" {
            section = .repos
        } else {
            let tabScenario = scenario.hasSuffix("-loading") ? String(scenario.dropLast("-loading".count)) : scenario
            guard let tab = ContentView.LauncherSection.allCases.first(where: { "launcher." + $0.labID == tabScenario })
            else { throw InvalidRequest() }
            section = tab
        }
        if let count = request.repos {
            guard (0...100).contains(count), scenario == (count == 0 ? "launcher.empty" : "launcher.repos")
            else { throw InvalidRequest() }
        }
        var dimensions: CGSize
        switch request.size {
        case "compact": dimensions = CGSize(width: 760, height: 500)
        case "production": dimensions = CGSize(width: 910, height: 580)
        case "expanded": dimensions = CGSize(width: 1200, height: 800)
        default: throw InvalidRequest()
        }
        if let width = request.width {
            guard (760...1400).contains(width) else { throw InvalidRequest() }
            dimensions.width = CGFloat(width)
        }
        size = dimensions
        id = request.id
        self.scenario = scenario
        fixtures = LauncherFixtures(scenario: scenario, repoCount: request.repos)
    }

    private struct InvalidRequest: LocalizedError {
        var errorDescription: String? { "Invalid launcher scenario, size, repository count or action." }
    }

    // Reject a stale loading state, a stale tab, or a layout from the previous size.
    func ready(_ sample: LauncherObservation) -> Bool {
        let frames = sample.frames
        guard (frames["loading"] != nil) == scenario.hasSuffix("-loading"),
              monitor.isReady(for: size), sample.section == section.labID, let window = frames["window"],
              abs(window.width - size.width) < 0.005, abs(window.height - size.height) < 0.005,
              frames["sidebar"] != nil, frames["header"] != nil, frames["connection"] != nil,
              frames["title"] != nil, frames["content"] != nil, frames["viewport"] != nil else { return false }
        if section != .frontends {
            guard frames["search"] != nil else { return false }
        }
        if section == .repos || section == .worktrees || section == .threads {
            guard frames["controls"] != nil else { return false }
        }
        return frames[scenario == "launcher.empty" ? "empty" : "row"] != nil
    }
}

struct LauncherLabWindow: View {
    let nonce: String
    let initialized: ContinuousClock.Instant
    @State private var control = LabChannel<LauncherObservation>()
    @State private var scene: LauncherScene?

    var body: some View {
        ZStack {
            if let scene {
                ContentView(labSection: scene.section)
                    .environmentObject(scene.fixtures.state)
                    .environmentObject(scene.fixtures.windows)
                    .environmentObject(scene.fixtures.client)
                    .background(LabWindowProbe(monitor: scene.monitor))
                    .overlayPreferenceValue(LauncherBounds.self) { anchors in
                        GeometryReader { proxy in
                            let sample = observation(anchors, proxy)
                            Color.clear.onChange(of: sample, initial: true) { _, new in
                                control.observe(id: scene.id, state: new)
                            }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .id(scene.id)
            }
        }
        .frame(width: scene?.size.width ?? 910, height: scene?.size.height ?? 580)
        .task {
            await control.serve(nonce: nonce, directory: .documentsDirectory) { request, firstServe in
                await control.measure(request, initialized: initialized, firstServe: firstServe,
                                      missing: LauncherObservation(section: "", frames: [:])) {
                    let next = try LauncherScene(request)
                    scene = next
                    return { next.ready($0) }
                }
            }
        }
    }

    private func observation(_ anchors: LauncherBounds.Value, _ proxy: GeometryProxy) -> LauncherObservation {
        var frames = anchors.compactMapValues { $0.first.map { LabFrame(proxy[$0]) } }
        // Read selection from the mounted production view, independently of the request.
        let selected = ContentView.LauncherSection.allCases.first { frames[$0.labContentKey] != nil }
        if let selected { frames["content"] = frames.removeValue(forKey: selected.labContentKey) }
        frames["window"] = LabFrame(CGRect(origin: .zero, size: proxy.size))
        if let viewport = anchors["viewport"]?.first {
            let visible = proxy[viewport]
            let row = anchors["row"]?.map { proxy[$0] }.filter { $0.intersects(visible) }.min { $0.minY < $1.minY }
            frames["row"] = row.map(LabFrame.init)
        }
        let repos = selected == .repos ? scene?.fixtures.state.filteredRepos.count : nil
        return LauncherObservation(section: selected?.labID ?? "", frames: frames, repos: repos)
    }
}

#if targetEnvironment(simulator) && DEBUG && TERMINAL_LAB_RELOAD
@MainActor @_cdecl("makeTerminalLabSurface")
public func makeLauncherSurface(_ token: UnsafePointer<CChar>) -> Unmanaged<AnyObject> {
    let view = LauncherLabWindow(nonce: String(cString: token), initialized: .now)
    return Unmanaged.passRetained(AnyView(view) as AnyObject)
}
#endif
