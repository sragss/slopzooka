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
