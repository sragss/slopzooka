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
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let path = workspace.origin == "git" || workspace.origin == "codex" ? workspace.worktreePath : nil
        LauncherRowLabel(title: workspace.name ?? workspace.branchName, detail: detail, path: path,
                         terminalCount: sessionCount, titleTruncation: .middle) {
            RepositoryAvatar(owner: nil, hostID: nil, fallbackIcon: "arrow.branch")
        } accessory: {
            Group {
                if lastKnown {
                    Text("Last known").foregroundStyle(.secondary)
                } else if !workspace.existsOnDisk {
                    Text("Unavailable").foregroundStyle(.orange)
                } else if isBusy {
                    ProgressView().scaleEffect(0.8)
                } else {
                    Text(selectedTool.openTitle)
                }
            }
        }
        .accessibilityHint(lastKnown ? "Reconnect to open this worktree" : "")
    }
}
