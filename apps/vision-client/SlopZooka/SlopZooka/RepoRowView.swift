import SwiftUI

struct RepoRowView: View {
    let repo: RecentRepoSummary
    let hostID: String?
    let isBusy: Bool
    let selectedTool: LaunchTarget

    var body: some View {
        LauncherRowLabel(title: repo.nameWithOwner, detail: repo.defaultBranch ?? "Repo", locked: repo.isPrivate, titleTruncation: .middle) {
            RepositoryAvatar(owner: repo.avatarOwner, hostID: hostID)
        } accessory: {
            if isBusy {
                ProgressView().scaleEffect(0.8)
            } else {
                Label("New Worktree", systemImage: "plus")
            }
        }
        .accessibilityHint("Creates a new worktree and opens \(selectedTool.title)")
    }
}
