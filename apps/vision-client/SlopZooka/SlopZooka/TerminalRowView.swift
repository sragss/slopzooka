import SwiftUI

struct TerminalRowView: View {
    let session: TerminalSessionState

    var body: some View {
        LauncherRowLabel(title: session.payload.displayTitle, detail: status, focused: session.isFocused) {
            RepositoryAvatar(owner: nil, hostID: nil, fallbackIcon: "terminal")
        } accessory: {}
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Open terminal, \(session.payload.displayTitle)")
        .accessibilityValue(status)
    }

    private var status: String {
        switch session.loadState {
        case .ended:
            return "Session ended"
        case .failed:
            return session.isPresented ? "Connection needs attention" : "Reopen to reconnect"
        case .disconnected:
            return "Mac companion disconnected"
        case .loading:
            return session.isPresented ? "Connecting…" : "Reopen to connect"
        case .idle, .loaded:
            if session.isFocused { return "Receiving input" }
            return session.isPresented ? "Window open" : "Running in the background"
        }
    }
}
