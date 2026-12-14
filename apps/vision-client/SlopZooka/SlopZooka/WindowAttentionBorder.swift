import SwiftUI

struct WindowAttentionBorder: View {
    var color: Color = .orange
    var lineWidth: CGFloat = 5

    var body: some View {
        // Plain windows declare their own container. Threads inherit the system glass.
        ConcentricRectangle(corners: .concentric, isUniform: true)
            .stroke(color, lineWidth: lineWidth)
            .padding(lineWidth / 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
