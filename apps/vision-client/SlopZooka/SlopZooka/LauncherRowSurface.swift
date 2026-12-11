import SwiftUI

/// Shared surface for launcher rows; actions remain inside the outline.
struct LauncherRowSurface: ViewModifier {
    var interactive = true
    private let shape = RoundedRectangle(cornerRadius: 18)

    func body(content: Content) -> some View {
        let surface = content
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
