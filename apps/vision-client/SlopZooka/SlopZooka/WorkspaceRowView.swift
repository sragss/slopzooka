import SwiftUI

struct WorkspaceRowView: View {
    let workspace: WorkspaceSummary
    let selectedTool: LaunchTarget
    let isBusy: Bool
    let sessionCount: Int
    var lastKnown = false

    private var detail: String {
        var parts = [workspace.originTitle]
        if workspace.name != nil { parts.append(workspace.branchName) }
        if sessionCount > 0 { parts.append(sessionCount == 1 ? "1 terminal" : "\(sessionCount) terminals") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(workspace.name ?? workspace.branchName)
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let path = workspace.worktreePath, workspace.origin == "git" || workspace.origin == "codex" {
                    Text(path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            Group {
                if lastKnown {
                    Text("Last known").foregroundStyle(.secondary)
                } else if !workspace.existsOnDisk {
                    Text("Unavailable").foregroundStyle(.orange)
                } else if isBusy {
                    ProgressView().scaleEffect(0.8)
                } else {
                    Text(selectedTool.openTitle)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.quaternary, in: Capsule())
                }
            }
            .font(.footnote.weight(.semibold))
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .contentShape([.interaction, .hoverEffect], RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        .accessibilityHint(lastKnown ? "Reconnect to open this worktree" : "")
    }
}
