import AppKit
import SwiftUI

struct HandoffRow: Decodable, Identifiable, Equatable {
    enum Kind: String, Decodable {
        case terminal, working, idle, saved

        var label: String {
            switch self {
            case .terminal: return "Terminal"
            case .working: return "Working"
            case .idle: return "Idle"
            case .saved: return "Saved"
            }
        }

        var symbol: String {
            switch self {
            case .terminal: return "terminal"
            case .working: return "ellipsis.bubble"
            case .idle, .saved: return "bubble.left"
            }
        }
    }

    enum Attention: String, Decodable {
        case approval, question

        var label: String { self == .approval ? "Needs approval" : "Open question" }
        var symbol: String { self == .approval ? "bell.badge" : "questionmark.bubble" }
    }

    let id: String
    let kind: Kind
    let title: String
    let project: String
    let offer: String?
    let touchedAt: TimeInterval?
    let attention: Attention?

    var recency: String? {
        guard let touchedAt, touchedAt > 0 else { return nil }
        let date = Date(timeIntervalSince1970: touchedAt / 1000)
        if date.timeIntervalSinceNow > -60 { return "Just now" }
        return date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
    }
}

@MainActor
final class HeadsetHandoff: ObservableObject {
    struct Reply: Decodable {
        let requestId: String
        let rows: [HandoffRow]?
        let instance: String?
        let urls: [URL]?
        let codex: String?
    }

    @Published private(set) var rows: [HandoffRow] = []
    @Published private(set) var opening = false
    @Published private(set) var message: String?
    private var instance: String?
    private var pending: String?
    private var deadline: Task<Void, Never>?
    private let send: ([String: Any]) throws -> Void
    private let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
    private let codex = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
    var browser: String { chrome == nil ? "Browser" : "Chrome" }
    var hasCodex: Bool { codex != nil }

    init(send: @escaping ([String: Any]) throws -> Void) { self.send = send }

    func reset() {
        finish()
        instance = nil
        rows = []
        message = nil
    }

    func refresh() {
        guard pending == nil else { return }
        request(["type": "list-handoff"])
    }

    func open(_ selection: [HandoffRow], desktop: Bool = false) {
        guard let instance, !opening, !selection.isEmpty else { return }
        // A user action supersedes a background list refresh.
        finish()
        opening = true
        message = nil
        var command: [String: Any] = [
            "type": "open-handoff", "instance": instance,
            "ids": selection.map(\.id), "desktop": desktop && hasCodex,
        ]
        if desktop && hasCodex, let offer = selection.first?.offer { command["offer"] = offer }
        request(command)
    }

    private func request(_ command: [String: Any]) {
        let id = UUID().uuidString
        pending = id
        do {
            try send(command.merging(["requestId": id]) { _, new in new })
            deadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled, let self, self.pending == id else { return }
                self.failed()
            }
        } catch { failed() }
    }

    private func finish() {
        deadline?.cancel()
        deadline = nil
        pending = nil
        opening = false
    }

    private func failed() {
        if !opening { rows = [] }
        finish()
        message = "Couldn’t reach this session. Refresh and try again."
    }

    func receive(_ reply: Reply) {
        guard reply.requestId == pending else { return }
        if let list = reply.rows, let instance = reply.instance {
            self.instance = instance
            // The open menu's existing refresh also updates relative times.
            rows = list
            message = nil
            finish()
            return
        }
        guard opening, let urls = reply.urls, !urls.isEmpty, urls.count <= 6,
              urls.allSatisfy({ ["http", "https"].contains($0.scheme ?? "") }) else {
            failed()
            return
        }
        // Launch Services uses the installed app's normal navigation window.
        // A rejected deep link can fall back to the same one-use browser route.
        Task {
            defer { if pending == reply.requestId { finish() } }
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = false
            if let codex, let thread = reply.codex, UUID(uuidString: thread) != nil,
               let url = URL(string: "codex://threads/\(thread)"),
               (try? await NSWorkspace.shared.open([url], withApplicationAt: codex, configuration: config)) != nil { return }
            guard pending == reply.requestId else { return }
            if let chrome, (try? await NSWorkspace.shared.open(urls, withApplicationAt: chrome, configuration: config)) != nil { return }
            for url in urls where !NSWorkspace.shared.open(url) {
                message = "Couldn’t open the browser. Try again."
            }
        }
    }
}

struct HeadsetHandoffSection: View {
    @ObservedObject var handoff: HeadsetHandoff

    var body: some View {
        if !handoff.rows.isEmpty || handoff.message != nil {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Label("From Vision Pro", systemImage: "visionpro")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if handoff.opening { ProgressView().controlSize(.mini) }
                }
                .padding(.horizontal, 10)
                .frame(height: 22)
                ForEach(handoff.rows) { row in
                    session(row)
                }
                if let message = handoff.message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                    Button("Refresh") { handoff.refresh() }
                }
                MenuSeparator()
                if handoff.rows.count > 1 {
                    Button("Open All in " + handoff.browser) { handoff.open(handoff.rows) }
                }
            }
            .disabled(handoff.opening)
        }
    }

    private func session(_ row: HandoffRow) -> some View {
        let desktop = row.kind == .saved && handoff.hasCodex
        let destination = desktop ? "Codex" : handoff.browser
        let status = row.attention?.label ?? (desktop ? "Opens in Codex" : row.kind.label)
        return HStack(spacing: 0) {
            Button { handoff.open([row], desktop: desktop) } label: {
                Label {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.title)
                        HStack(spacing: 0) {
                            Text(status).fixedSize()
                            if !row.project.isEmpty { Text(" · " + row.project) }
                            if let time = row.recency { Text(" · " + time).fixedSize() }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: row.attention?.symbol ?? row.kind.symbol)
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .lineLimit(1)
                .padding(.vertical, 3)
            }
            .accessibilityHint("Open in " + destination)
            .help("Open \(row.title) in \(destination)")

            if desktop || (row.offer != nil && handoff.hasCodex) {
                Menu {
                    if desktop {
                        Button("Open in " + handoff.browser) { handoff.open([row]) }
                    } else {
                        Button("Move to Codex") { handoff.open([row], desktop: true) }
                        Text("Releases writing in SlopZooka while idle.")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("More options for " + row.title)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .frame(width: 34)
                .help("More options for " + row.title)
            }
        }
    }
}
