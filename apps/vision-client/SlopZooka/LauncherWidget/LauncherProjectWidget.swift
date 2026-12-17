import AppIntents
import SwiftUI
import WidgetKit

struct LauncherProjectEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static var defaultQuery = LauncherProjectQuery()

    let project: LauncherWidgetProject
    var id: String { project.url.absoluteString }
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(project.repository)", image: .init(systemName: "folder"))
    }
}

struct LauncherProjectQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LauncherProjectEntity] {
        identifiers.compactMap { identifier in
            guard let url = URL(string: identifier), let project = LauncherWidgetProject(url: url) else { return nil }
            return LauncherProjectEntity(project: project)
        }
    }

    func suggestedEntities() async throws -> [LauncherProjectEntity] { projects }

    func entities(matching string: String) async throws -> [LauncherProjectEntity] {
        projects.filter { $0.project.repository.localizedCaseInsensitiveContains(string) }
    }

    private var projects: [LauncherProjectEntity] {
        guard let file = LauncherWidgetCatalog.sharedFile, let catalog = LauncherWidgetCatalog.read(from: file) else {
            return []
        }
        return catalog.projects.map(LauncherProjectEntity.init)
    }
}

struct ChooseLauncherProject: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Project Shortcut"
    static var description = IntentDescription("Open SlopZooka’s launcher to a project.")

    @Parameter(title: "Project")
    var project: LauncherProjectEntity?
}

private struct ProjectEntry: TimelineEntry {
    let date: Date
    let project: LauncherWidgetProject?
    var isPlaceholder = false
}

private struct ProjectProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> ProjectEntry { ProjectEntry(date: .now, project: nil, isPlaceholder: true) }

    func snapshot(for configuration: ChooseLauncherProject, in context: Context) async -> ProjectEntry {
        ProjectEntry(date: .now, project: configuration.project?.project, isPlaceholder: context.isPreview)
    }

    func timeline(for configuration: ChooseLauncherProject, in context: Context) async -> Timeline<ProjectEntry> {
        Timeline(entries: [ProjectEntry(date: .now, project: configuration.project?.project)], policy: .never)
    }
}

private struct ProjectWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ProjectEntry

    var body: some View {
        layout
            .overlay(alignment: .bottomLeading) {
                if LauncherWidgetProject.isDev {
                    Text("DEV").font(.caption2.bold()).foregroundStyle(.black).padding(4)
                        .background(.orange, in: Capsule()).allowsHitTesting(false)
                }
            }
            .containerBackground(.clear, for: .widget)
            .widgetURL(entry.project?.url ?? LauncherWidgetProject.launcherURL)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.project.map { "Open \($0.repository) in SlopZooka" } ?? "Open SlopZooka launcher")
    }

    @ViewBuilder
    private var layout: some View {
        if isRectangular {
            HStack(spacing: 8) {
                folder.font(.title3)
                caption
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                folder
                    .font(.title2)
                    .frame(width: 48, height: 48)
                    .background(.primary.opacity(0.08), in: Circle())
                Spacer(minLength: 0)
                caption
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var isRectangular: Bool {
        // The visionOS 26 SDK does not define WidgetFamily.accessoryRectangular.
        #if compiler(>=6.4)
        if #available(visionOS 27, *) { return family == .accessoryRectangular }
        #endif
        return false
    }

    private var folder: some View {
        Image(systemName: "folder.fill").accessibilityHidden(true)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.project?.name ?? (entry.isPlaceholder ? "SlopZooka" : "Launcher"))
                .font(.headline)
                .lineLimit(1)
            Text(entry.project != nil || entry.isPlaceholder ? "Open project" : "Open Projects")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

@main
struct LauncherProjectWidget: Widget {
    private var families: [WidgetFamily] {
        #if compiler(>=6.4)
        if #available(visionOS 27, *) { return [.accessoryRectangular, .systemSmall] }
        #endif
        return [.systemSmall]
    }

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "LauncherProject", intent: ChooseLauncherProject.self, provider: ProjectProvider()) { entry in
            ProjectWidgetView(entry: entry)
        }
        .configurationDisplayName(LauncherWidgetProject.isDev ? "Project Shortcut Dev" : "Project Shortcut")
        .description("Pin a shortcut to a project in the SlopZooka launcher.")
        .supportedFamilies(families)
    }
}
