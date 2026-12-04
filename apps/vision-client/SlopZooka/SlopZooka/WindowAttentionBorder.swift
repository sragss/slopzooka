import SwiftUI

struct WindowAttentionBorder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(.orange, lineWidth: 5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
