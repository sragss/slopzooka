import SwiftUI

/// Shared surface for launcher rows; actions remain inside the outline.
struct LauncherRowSurface: ViewModifier {
    var interactive = true
    private let shape = AppCorners.surface

    func body(content: Content) -> some View {
        let surface = content
            #if LAUNCHER_LAB
            .labLauncherBounds("row")
            #endif
            .containerShape(shape)
            .background(.white.opacity(0.05), in: shape)
            .overlay {
                shape.strokeBorder(.white.opacity(0.12), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape([.interaction, .hoverEffect], shape)
        if interactive {
            surface.hoverEffect(.highlight)
        } else {
            surface
        }
    }
}

extension View {
    /// A row with a trailing menu shares the leading corners with the surrounding row.
    func launcherRowAction() -> some View {
        let shape = ConcentricRectangle(uniformLeadingCorners: .concentric,
                                         uniformTrailingCorners: .fixed(AppCorners.compact.cornerSize.width))
        return contentShape([.interaction, .hoverEffect], shape)
            .hoverEffect(.highlight)
    }
}

struct LauncherRowMenu<Actions: View>: View {
    let title: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        Menu(content: actions) {
            Image(systemName: "ellipsis")
                .accessibilityHidden(true)
                .frame(width: 44, height: 44)
                .background {
                    Circle().fill(.white.opacity(0.14))
                        .hoverEffect { effect, isActive, _ in effect.opacity(isActive ? 1 : 0) }
                        .allowsHitTesting(false)
                }
                .contentShape([.interaction, .hoverEffect], Circle())
                .hoverEffectGroup()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .padding(.trailing, 8)
    }
}

/// The primary target owns the entire label. Sibling controls keep their own hover regions.
struct LauncherRow<Label: View, Actions: View>: View {
    var enabled = true
    let open: () -> Void
    @ViewBuilder let label: () -> Label
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                if Actions.self == EmptyView.self {
                    label().contentShape([.interaction, .hoverEffect], AppCorners.surface)
                        .hoverEffect(.highlight)
                } else {
                    label().launcherRowAction()
                }
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            actions()
        }
        .modifier(LauncherRowSurface(interactive: false))
    }
}

struct LauncherRowLabel<Icon: View, Accessory: View>: View {
    let title: String
    let detail: String
    var path: String?
    var warning = false
    var locked = false
    var focused = false
    var terminalCount = 0
    var titleTruncation: Text.TruncationMode = .tail
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            icon()
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(titleTruncation)
                    if locked {
                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("Private repo")
                    }
                }
                HStack(spacing: 6) {
                    if focused { Circle().fill(.green).frame(width: 6, height: 6) }
                    Text(detail).lineLimit(warning ? 2 : 1).truncationMode(.middle)
                        .foregroundStyle(warning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    if terminalCount > 0 {
                        Label(terminalCount.formatted(), systemImage: "terminal")
                            .fixedSize()
                            .accessibilityLabel(terminalCount == 1 ? "1 terminal" : "\(terminalCount) terminals")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let path {
                    Text(path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory().font(.footnote.weight(.semibold)).fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct LauncherHeading: View {
    let title: String
    let count: Int
    var collapsed: Bool?

    var body: some View {
        HStack(spacing: 8) {
            if let collapsed {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.footnote).frame(width: 16).accessibilityHidden(true)
            }
            Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
            Text(count, format: .number).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: collapsed == nil ? 32 : 44, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct LauncherNotice: View {
    let message: String
    var failure = false

    var body: some View {
        HStack(spacing: 10) {
            Text(message).font(.footnote)
                .foregroundStyle(failure ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
    }
}

/// Match the real row geometry without offering fake targets or announcing sample content.
struct LauncherLoadingRows: View {
    let section: ContentView.LauncherSection
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if section == .threads || section == .worktrees || section == .running {
                Capsule().fill(.quaternary).frame(width: 94, height: 13)
                    .padding(.leading, 12)
                    .frame(height: section == .worktrees ? 44 : 32)
            }
            ForEach(0..<5, id: \.self) { index in
                LauncherRowLabel(title: index.isMultiple(of: 2) ? "Loading the next item" : "Loading item",
                                 detail: "Additional information",
                                 path: section == .worktrees ? "Location on your Mac" : nil) {
                    Circle().fill(.quaternary).frame(width: 40, height: 40)
                } accessory: {}
                .redacted(reason: .placeholder)
                .modifier(LauncherRowSurface(interactive: false))
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading \(section.title)")
        #if LAUNCHER_LAB
        .labLauncherBounds("loading")
        #endif
    }
}
