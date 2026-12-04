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
