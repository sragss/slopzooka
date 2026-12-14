import SwiftUI

struct RepoRowView: View {
    let repo: RecentRepoSummary
    let hostID: String?
    let isBusy: Bool
    let selectedTool: LaunchTarget

    var body: some View {
        HStack(spacing: 12) {
            RepositoryAvatar(owner: repo.avatarOwner, hostID: hostID)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(repo.nameWithOwner)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if repo.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .accessibilityLabel("Private repo")
                            .foregroundStyle(.secondary)
                    }
                }

                Text(repo.defaultBranch ?? "Repo")
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.6), in: Capsule())
            }

            Spacer()

            if isBusy {
                ProgressView().scaleEffect(0.8)
            } else {
                Label("New Worktree", systemImage: "plus")
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape([.interaction, .hoverEffect], AppCorners.surface)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Creates a new worktree and opens \(selectedTool.title)")
    }
}
