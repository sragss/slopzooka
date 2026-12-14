import SwiftUI

/// Reuse one shape for the fill, stroke, clipping, hit target and hover.
/// For edges that meet a parent, declare its containerShape and use ConcentricRectangle.
enum AppCorners {
    // Also used on edge-to-edge content where a larger curve would obscure the corners.
    static let surface = RoundedRectangle(cornerRadius: 20, style: .continuous)
    static let compact = RoundedRectangle(cornerRadius: 12, style: .continuous)
    static let panel = RoundedRectangle(cornerRadius: 32, style: .continuous)
}
