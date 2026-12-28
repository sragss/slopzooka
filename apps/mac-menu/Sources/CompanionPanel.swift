import AppKit
import ServiceManagement
import SwiftUI

struct CompanionPanel: View {
    @ObservedObject var model: CompanionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            status
            MenuSeparator()
            if model.ready {
                HeadsetHandoffSection(handoff: model.handoff)
                Button(model.openingDashboard ? "Opening Dashboard…" : "Open Dashboard") {
                    model.openDashboard()
                }
                .disabled(model.openingDashboard)
                if let error = model.dashboardError { notice(error) }
            } else if model.state == "Needs attention" {
                Button("Try Again") { model.retryStart() }
            }
            settings
            if let error = model.serviceError { notice(error) }
            if let message = model.loginNotice {
                notice(message)
                Button("Open Login Settings…") { SMAppService.openSystemSettingsLoginItems() }
            }
            MenuSeparator()
            Button("Quit " + CompanionEdition.name) { NSApp.terminate(nil) }
                .help("Quit the menu app. Terminal sessions keep running.")
        }
        .font(Font(NSFont.menuFont(ofSize: 0)))
        .labelStyle(MenuLabelStyle())
        .buttonStyle(MenuRowStyle())
        .padding(6)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var status: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(CompanionEdition.name).fontWeight(.semibold)
                    if let build = CompanionEdition.build {
                        Text(build.prefix(8)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if !model.ready { Text(model.state).foregroundStyle(.secondary) }
                }
                .padding(.bottom, 2)
                Text(model.detail)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.ready {
                    let terminals = model.sessions == 1 ? "1 terminal" : "\(model.sessions) terminals"
                    let frontends = model.frontends == 1 ? "1 frontend" : "\(model.frontends) frontends"
                    Text(terminals + " · " + frontends).font(.callout).foregroundStyle(.secondary)
                }
            }
            if model.ready {
                VStack(spacing: 2) {
                    Text("Pairing code").font(.subheadline).foregroundStyle(.secondary)
                    Text(model.code)
                        .font(.system(size: 21, weight: .regular, design: .monospaced))
                        .tracking(1.5)
                        .textSelection(.enabled)
                        .accessibilityLabel("Connection code")
                        .accessibilityValue(model.code.map(String.init).joined(separator: " "))
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 3)
    }

    private var settings: some View {
        Menu {
            Toggle("Start at Login", isOn: Binding(get: { model.loginEnabled }, set: { model.setLogin($0) }))
            Divider()
            Button("Restart Companion") { model.restartCompanion() }.disabled(!model.ready || model.serviceBusy)
            Button("Restart Session Service…") { model.manageSessionService(restart: true) }.disabled(!model.ready || model.serviceBusy)
            Button("End All Sessions and Stop Service…") { model.manageSessionService(restart: false) }.disabled(!model.ready || model.serviceBusy)
            Divider()
            Button("Report a Bug…") { model.reportBug() }.disabled(model.openingDashboard)
            Button("View Logs…") { model.showLogs() }
            Divider()
            Button("Screen Recording Settings…") { model.openScreenRecordingSettings() }
            Button("Login Settings…") { SMAppService.openSystemSettingsLoginItems() }
        } label: {
            HStack {
                Text("Settings")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
    }

    private func notice(_ message: String) -> some View {
        Text(message).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 4)
    }
}

private struct MenuLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.font(.body).frame(width: 16)
            configuration.title
        }
    }
}

struct MenuSeparator: View {
    var body: some View {
        Divider().padding(.horizontal, 10).padding(.vertical, 6)
    }
}

// Keep the popover's live status updates, with the same inset and selection
// treatment for a thread, a command and a submenu.
struct MenuRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            let selected = enabled && (hovered || configuration.isPressed)
            let highlight = Color(nsColor: .selectedMenuItemTextColor)
            configuration.label
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .padding(.horizontal, 10)
                .foregroundStyle(selected ? highlight : .primary, selected ? highlight.opacity(0.88) : .secondary)
                .background(selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: AppCorners.compact)
                .opacity(enabled ? 1 : 0.55)
                .contentShape(AppCorners.compact)
                .onHover { hovered = $0 }
        }
    }
}
