import SwiftUI

struct FrontendListView: View {
    let hostID: String?
    var workspaceId: String? = nil
    var sessionID: String? = nil
    var onOpen: (() -> Void)? = nil
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var client: CompanionClient
    @State private var error: String?
    @State private var failureAction = "complete this action"
    @State private var showAddURL = false
    private var catalog: FrontendCatalog { client.frontends(for: hostID) }
    private var visibleFrontends: [FrontendSummary] {
        catalog.visibleFrontends(workspaceID: workspaceId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if workspaceId == nil {
                HStack {
                    Label("Web frontends", systemImage: "globe").font(.headline)
                    Spacer()
                    Button("Add URL", systemImage: "plus") { showAddURL = true }
                        .disabled(hostID == nil)
                }
            }
            if let warning = catalog.warning {
                DisclosureGroup("Discovery notice") { Text(warning).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                    .font(.caption).foregroundStyle(.orange)
            }
            if let error {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Couldn’t \(failureAction). Try again, or check Details.").foregroundStyle(.red)
                    DisclosureGroup("Details") { Text(error).textSelection(.enabled) }
                }.font(.caption)
            }
            if visibleFrontends.allSatisfy({ $0.isService }) && catalog.warning == nil {
                Text(workspaceId == nil
                    ? "Ask your agent to start a web app on your Mac, or add a URL."
                    : "No frontends for this worktree yet. Ask your agent to start a web app on your Mac.").font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(visibleFrontends.filter { !$0.isService }) { frontend in
                frontendRow(frontend)
            }
            if workspaceId == nil, let native = catalog.windows {
                Divider()
                Label("Mac windows", systemImage: "macwindow").font(.headline)
                if native.state == "permissionRequired", let hostID {
                    ScreenRecordingSetup(hostID: hostID)
                        .id(hostID)
                } else if !native.presentation.available {
                    Text(native.presentation.message ?? "Window sharing unavailable.").font(.caption).foregroundStyle(.orange)
                    Button("Check Mac Again") {
                        if let hostID { Task { await client.refreshFrontends(hostID: hostID, force: true) } }
                    }.disabled(hostID == nil)
                } else if native.sources.isEmpty {
                    Text("No Mac windows to share. Open a window on your Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(native.sources) { source in
                    Button {
                        guard let hostID else { return }
                        do { try windows.openWindowPreview(source, hostID: hostID) }
                        catch { self.error = error.localizedDescription }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(source.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text("\(source.application) · Full Mac window").font(.caption).foregroundStyle(.secondary)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain).modifier(LauncherRowSurface())
                        .disabled(!native.presentation.available || hostID == nil)
                }
            }
            let services = visibleFrontends.filter { $0.isService }
            if !services.isEmpty {
                DisclosureGroup("Other services (\(services.count))") {
                    ForEach(services) { frontend in frontendRow(frontend) }
                }.font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $showAddURL) {
            if let hostID { AddFrontendSheet(hostID: hostID) }
        }
    }

    @ViewBuilder
    private func frontendRow(_ frontend: FrontendSummary) -> some View {
        HStack(spacing: 0) {
            Button {
                open(frontend)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "globe")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 40)
                        .background(.quaternary, in: Circle())
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(frontend.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let availability = frontend.presentation, !availability.available {
                            Text(availability.message ?? "Unavailable on this connection")
                                .font(.caption).foregroundStyle(.orange)
                        } else if frontend.status == "starting" || frontend.status == "stopped" {
                            Text(frontend.status == "stopped" ? "Stopped" : "Waiting for response")
                                .font(.caption).foregroundStyle(.orange)
                        } else {
                            Text(frontend.source == "local" ? frontend.hostname : (frontend.project ?? (frontend.transport == "direct" ? "Web" : "On your Mac")))
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.forward")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape([.interaction, .hoverEffect], AppCorners.surface)
            }
            .buttonStyle(.plain)
            .disabled(hostID.map { client.frontendOpenError(id: frontend.id, hostID: $0) != nil } != false)
            .hoverEffectDisabled()
        }
        .modifier(LauncherRowSurface())
        .contextMenu {
            if frontend.source == "manual" {
                Button("Remove URL", role: .destructive) { Task { await remove(frontend) } }
            }
        }
    }

    private func remove(_ frontend: FrontendSummary) async {
        guard let hostID else { return }
        error = nil
        failureAction = "remove this URL"
        do {
            try await client.removeFrontend(hostID: hostID, id: frontend.id)
        } catch { self.error = error.localizedDescription }
    }

    private func open(_ frontend: FrontendSummary) {
        guard let hostID else { return }
        error = nil
        failureAction = "open this frontend"
        do {
            try windows.openPreview(frontend, hostID: hostID, sessionID: sessionID)
            onOpen?()
        } catch { self.error = error.localizedDescription }
    }
}

/// Both the catalog and interrupted preview windows use the same permission flow.
struct ScreenRecordingSetup: View {
    let hostID: String
    var onReady: () -> Void = {}

    @EnvironmentObject private var client: CompanionClient
    @State private var action: Action?
    @State private var feedback: String?
    @State private var failure = false

    private enum Action { case request, settings, check }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Screen Recording required").font(.headline)
            Text("On your Mac, allow the app shown in the prompt. If no prompt appears, open System Settings → Privacy & Security → Screen & System Audio Recording. Enable SlopZooka, or use + to add the copy you’re running.")
                .font(.caption).foregroundStyle(.secondary)
            Text("If macOS asks you to quit and reopen SlopZooka, do that on the Mac. Your terminals keep running. Then choose Check Again.")
                .font(.caption).foregroundStyle(.secondary)
            if let feedback {
                Text(feedback).font(.caption).foregroundStyle(failure ? Color.orange : .secondary)
            }
            if action != nil { ProgressView("Contacting your Mac…").font(.caption) }
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
            .disabled(action != nil || !client.pairedHostIDs.contains(hostID))
        }
        .padding(16)
        .background(.thinMaterial, in: AppCorners.surface)
        .task(id: action) {
            if let action { await perform(action) }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button("Request Access") { action = .request }
        Button("Open Mac Settings") { action = .settings }
        Button("Check Again") { action = .check }
    }

    private func perform(_ action: Action) async {
        feedback = nil
        failure = false
        defer { self.action = nil }
        do {
            switch action {
            case .request:
                let reply = try await client.windowPermission(hostID: hostID, settings: false)
                if reply.status == .granted { await check() }
                else { feedback = "Check your Mac for the system prompt. If it doesn’t appear, use Open Mac Settings." }
            case .settings:
                _ = try await client.windowPermission(hostID: hostID, settings: true)
                feedback = "Enable Screen Recording on your Mac, then choose Check Again."
            case .check:
                await check()
            }
        } catch {
            guard !Task.isCancelled else { return }
            failure = true
            feedback = error.localizedDescription
        }
    }

    private func check() async {
        await client.refreshFrontends(hostID: hostID, force: true)
        guard !Task.isCancelled else { return }
        let catalog = client.frontends(for: hostID)
        switch catalog.windows?.state {
        case "ready": onReady()
        case "permissionRequired":
            feedback = "macOS still reports Screen Recording is off. If it’s already enabled in Settings, quit and reopen SlopZooka on your Mac and check again."
        default:
            feedback = catalog.windows?.presentation.message ?? catalog.warning ?? "Couldn’t verify Screen Recording. Reconnect to your Mac and try again."
        }
        failure = catalog.windows?.state != "ready"
    }
}

private struct AddFrontendSheet: View {
    let hostID: String
    @EnvironmentObject private var client: CompanionClient
    @Environment(\.dismiss) private var dismiss
    @State private var urlInput = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var urlFocused: Bool
    private var url: String { urlInput.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Add URL").font(.title2.weight(.semibold))
            TextField("http://localhost:3000 or https://…", text: $urlInput)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($urlFocused)
                .onSubmit { Task { await save() } }
                .disabled(saving)
            if let error { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button(saving ? "Adding…" : "Add URL") { Task { await save() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving || url.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
        .task {
            await Task.yield()
            urlFocused = true
        }
    }

    private func save() async {
        guard !saving, !url.isEmpty else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await client.addFrontend(hostID: hostID, url: url)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
