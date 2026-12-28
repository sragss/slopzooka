import SwiftUI

struct TerminalNameHeader: View {
    let payload: TerminalWindowPayload
    let isAvailable: Bool
    @Binding var editingName: TerminalVoiceController.NameTarget?
    let rename: (String, TerminalVoiceController.NameTarget) async throws -> Void
    @EnvironmentObject private var voice: TerminalVoiceController
    private let outline = AppCorners.surface

    var body: some View {
        HStack(spacing: 0) {
            if let project = payload.projectName {
                Text(project).frame(maxWidth: 180)
                    .fixedSize(horizontal: true, vertical: false).padding(.horizontal, 18)
            }
            if let workspace = payload.workspaceName {
                name(workspace, target: .workspace, leadingDivider: payload.projectName != nil)
            }
            name(payload.title, target: payload.codexThreadId.map(TerminalVoiceController.NameTarget.thread) ?? .window,
                leadingDivider: payload.projectName != nil || payload.workspaceName != nil)
        }
        .font(.system(size: 28, weight: .bold, design: .rounded))
        .lineLimit(1)
        .frame(minHeight: 54)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(outline)
        .contentShape(outline)
        .glassBackgroundEffect(in: outline)
        .accessibilityAddTraits(.isHeader)
    }

    private func name(_ text: String, target: TerminalVoiceController.NameTarget, leadingDivider: Bool) -> some View {
        HStack(spacing: 0) {
            VoiceNameButton(id: payload.id, text: text, target: target, leadingDivider: leadingDivider,
                maxWidth: 190, isAvailable: isAvailable && editingName == nil)

            if target.threadID == nil {
                NameEditorButton(title: text,
                    isAvailable: isAvailable && !voice.isSubmitting && !(voice.mode == .rename && voice.targetID == payload.id)
                        && (editingName == nil || editingName == target),
                    subject: target.subject,
                    onEditingChanged: { presented in
                        if presented { editingName = target }
                        else if editingName == target { editingName = nil }
                    },
                    save: { try await rename($0, target) })
                    // Keep the title's bold, single-line style out of the editor.
                    .font(.body)
                    .lineLimit(nil)
                    .onDisappear { if editingName == target { editingName = nil } }
                    .id(target)
                    .padding(.trailing, 10)
            }
        }
        .overlay(alignment: .leading) {
            if leadingDivider {
                HeaderSlash().stroke(.secondary, lineWidth: 2)
                    .frame(width: HeaderSegment.dividerWidth)
                    .offset(x: -HeaderSegment.dividerWidth / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Both Codex views use the title itself as the voice rename target.
private struct VoiceNameButton: View {
    let id: String
    let text: String
    let target: TerminalVoiceController.NameTarget
    var hints: [String] = []
    var leadingDivider = false
    var maxWidth: CGFloat?
    let isAvailable: Bool
    @EnvironmentObject private var voice: TerminalVoiceController

    var body: some View {
        Button { voice.activateRename(id, target: target, hints: hints) } label: {
            Text(text)
                .frame(maxWidth: maxWidth)
                .fixedSize(horizontal: maxWidth != nil, vertical: false)
                .padding(.leading, 18)
                .padding(.trailing, target.threadID == nil ? 4 : 18)
                .frame(maxHeight: .infinity)
        }
        .buttonStyle(HeaderNameStyle(shape: HeaderSegment(leadingDivider: leadingDivider)))
        .disabled(!isAvailable || voice.isSubmitting)
        .accessibilityLabel("Rename \(target.subject), \(text)")
        .accessibilityHint("Start voice naming for this \(target.subject)")
    }
}

/// One native ornament keeps the title and window actions together as the scene narrows.
struct ThreadWindowBar: View {
    let id: String
    let title: String
    let codexThreadID: String?
    let width: CGFloat
    let canRename: Bool
    let hints: [String]
    let status: String
    let live: Bool
    let needsApproval: Bool
    let detailsOpen: Bool
    let canShowDetails: Bool
    let toggleDetails: () -> Void
    let branching: Bool
    let branch: (Bool) -> Void
    let openLauncher: () -> Void

    private var compact: Bool { width < 560 }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if let codexThreadID {
                    VoiceNameButton(id: id, text: title, target: .thread(codexThreadID),
                        hints: hints, isAvailable: canRename)
                } else {
                    Text(title).padding(.horizontal, 18)
                }
            }
            .font(.system(size: 26, weight: .bold, design: .rounded))
            .lineLimit(1)

            Divider().frame(height: 26)
            HStack(spacing: 4) {
                if needsApproval {
                    Image(systemName: "bell.badge.fill").foregroundStyle(.orange)
                        .accessibilityLabel("Needs approval")
                } else {
                    Circle().fill(live ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel(status)
                }
                if !compact {
                    Text(needsApproval ? "Needs approval" : status)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(needsApproval ? Color.orange : Color.secondary)
                        .accessibilityHidden(true)
                        .padding(.trailing, 4)
                    Button(action: toggleDetails) {
                        icon("Details", "sidebar.right")
                            .background(.primary.opacity(detailsOpen ? 0.12 : 0), in: Circle())
                    }
                    .disabled(!canShowDetails)
                    .accessibilityValue(detailsOpen ? "Shown" : "Hidden")
                }
                if compact || codexThreadID != nil {
                    Menu {
                        if compact {
                            Text(needsApproval ? "Needs approval" : status)
                            Button(detailsOpen ? "Hide Details" : "Show Details", systemImage: "sidebar.right", action: toggleDetails)
                                .disabled(!canShowDetails)
                        }
                        if codexThreadID != nil {
                            Button("Branch Chat", systemImage: "arrow.branch") { branch(false) }
                                .disabled(branching || !canShowDetails)
                            Button("Branch in New Worktree", systemImage: "folder.badge.plus") { branch(true) }
                                .disabled(branching || !canShowDetails)
                        }
                        if compact { Button("Open Launcher", systemImage: "square.grid.2x2", action: openLauncher) }
                    } label: {
                        icon(compact ? "Thread actions" : "Branch Chat", compact ? "ellipsis" : "arrow.branch")
                    }
                    .disabled(!compact && (branching || !canShowDetails))
                }
                if !compact {
                    Button(action: openLauncher) { icon("Open Launcher", "square.grid.2x2") }
                }
            }
            .fixedSize()
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .buttonStyle(.plain)
        }
        .frame(height: 58)
        .clipShape(AppCorners.surface)
        .contentShape(AppCorners.surface)
        .glassBackgroundEffect(in: AppCorners.surface)
        .frame(maxWidth: min(760, max(260, width - 24)))
    }

    private func icon(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.subheadline.weight(.semibold))
            .frame(width: 48, height: 48)
            .contentShape([.interaction, .hoverEffect], Circle())
            .hoverEffect(.lift)
            .help(title)
    }
}

// Follow the leading separator when highlighting the voice rename button.
nonisolated private struct HeaderSegment: Shape {
    let leadingDivider: Bool
    static let dividerWidth: CGFloat = 20
    static func halfSlant(height: CGFloat) -> CGFloat { min(dividerWidth / 2, height / 8) }

    func path(in rect: CGRect) -> Path {
        let slant = Self.halfSlant(height: rect.height)
        let left = leadingDivider ? slant : 0
        return Path { path in
            path.move(to: CGPoint(x: rect.minX + left, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX - left, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

nonisolated private struct HeaderSlash: Shape {
    func path(in rect: CGRect) -> Path {
        let slant = HeaderSegment.halfSlant(height: rect.height)
        return Path { path in
            path.move(to: CGPoint(x: rect.midX + slant, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX - slant, y: rect.maxY))
        }
    }
}

private struct HeaderNameStyle: ButtonStyle {
    let shape: HeaderSegment
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .overlay {
                shape.fill(.white.opacity(configuration.isPressed ? 0.12 : 0))
                    .allowsHitTesting(false)
            }
            .contentShape([.interaction, .hoverEffect], shape)
            .overlay {
                shape.fill(.white.opacity(0.08))
                    .hoverEffect { effect, isActive, _ in effect.opacity(isActive ? 1 : 0) }
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .hoverEffectGroup()
    }
}
