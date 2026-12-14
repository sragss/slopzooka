import CoreGraphics

enum WindowVoiceControlLayout {
    static let hitSize: CGFloat = 120
    static let edgeInset: CGFloat = 20
    static let threadMicClearance = Int(hitSize + edgeInset) + 4

    // Move the card only as far as needed to clear both circular targets.
    // Reserve their space even during a fade so the draft never jumps.
    static func draft(in width: CGFloat, hasWindowMic: Bool) -> (leading: CGFloat, width: CGFloat) {
        let minimumLeading: CGFloat = hasWindowMic ? 12 : edgeInset
        let trailingLimit = max(0, width - edgeInset - (hasWindowMic ? hitSize + 8 : 0))
        let cardWidth = min(520, max(0, trailingLimit - minimumLeading))
        let centered = (width - cardWidth) / 2
        return (min(centered, trailingLimit - cardWidth), cardWidth)
    }
}
