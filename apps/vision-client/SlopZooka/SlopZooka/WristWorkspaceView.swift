import RealityKit
import SwiftUI

private let wristAccent = Color("AccentHighlight")

enum Wrist: String, CaseIterable { case left, right }

struct WristWorkspaceView: View {
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var workspace: ImmersiveWorkspaceState
    @Environment(\.voiceSpace) private var space
    @EnvironmentObject private var voice: TerminalVoiceController
    @AppStorage("wristCompact") private var compact = false
    @State private var editingMagic = false
    @AppStorage("immersiveVoiceMagic") private var magic = false
    @AppStorage("wristMenuHand") private var wrist: Wrist = .left

    var body: some View {
        let selecting = editingMagic && magic && space != nil
        let terminalCount = min(windows.terminalSessions.count, 3)
        let dictating = voice.mode == .terminal && (voice.heldTargetID != nil || voice.sendDeadline != nil ||
            voice.captureState == .finishing || voice.isSubmitting)
        RealityView { content in
            let anchor = AnchorEntity()
            let menu = Entity()
            menu.addChild(attachment("tools", view: WristTools(editingMagic: $editingMagic)))
            if let space { menu.addChild(attachment("picker", view: VoiceWristPicker(space: space))) }
            for index in 0..<3 {
                menu.addChild(attachment("terminal-\(index)", view: WristTerminalControl(index: index)))
            }
            anchor.addChild(menu)
            configure(anchor, terminalCount: terminalCount, hidden: dictating, selecting: selecting)
            content.add(anchor)
        } update: { content in
            if let anchor = content.entities.first as? AnchorEntity {
                configure(anchor, terminalCount: terminalCount, hidden: dictating, selecting: selecting)
            }
        }
    }

    private func attachment<V: View>(_ name: String, view: V) -> Entity {
        let entity = Entity()
        entity.name = name
        entity.components.set(ViewAttachmentComponent(rootView: view
            .environmentObject(windows).environmentObject(workspace)
            .environment(\.voiceSpace, space)))
        return entity
    }

    private func configure(_ anchor: AnchorEntity, terminalCount: Int, hidden: Bool, selecting: Bool) {
        guard let menu = anchor.children.first else { return }
        menu.isEnabled = !hidden
        #if targetEnvironment(simulator)
        let anchoring = AnchoringComponent(.head, trackingMode: .once)
        menu.position = [0, -0.15, -0.65]
        #else
        let isLeft = wrist == .left
        let anchoring = AnchoringComponent(.hand(isLeft ? .left : .right, location: .wrist), trackingMode: .continuous)
        // Wrist +Y points out of the hand and +Z toward the thumb. Face outward,
        // top toward the fingers. Keep the controls near the wrist, not down the forearm.
        menu.position = [isLeft ? -0.035 : 0.035, 0.06, 0]
        menu.orientation = simd_quatf(angle: isLeft ? -.pi / 2 : .pi / 2, axis: [0, 1, 0])
            * simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        #endif
        if anchor.anchoring != anchoring { anchor.anchoring = anchoring }
        menu.scale = .init(repeating: 0.6)

        // Separate attachments give the controls real depth and independent hit surfaces.
        // Reposition existing entities so tracking updates never rebuild their SwiftUI state.
        menu.findEntity(named: "tools")?.position = [0, 0, 0.025]
        if let picker = menu.findEntity(named: "picker") {
            picker.isEnabled = selecting
            picker.position = [0, 0.082, 0.022]
        }
        for index in 0..<3 {
            guard let tile = menu.findEntity(named: "terminal-\(index)") else { continue }
            tile.isEnabled = !selecting && !compact && index < terminalCount
            let column = Float(index) - Float(terminalCount - 1) / 2
            tile.position = [column * 0.105, 0.085 + abs(column) * 0.012, 0.02 - abs(column) * 0.018]
            tile.orientation = simd_quatf(angle: -column * 0.22, axis: [0, 1, 0])
        }
    }
}

private struct WristTools: View {
    @Binding var editingMagic: Bool
    @Environment(\.voiceSpace) private var space
    @AppStorage("immersiveVoiceMagic") private var magic = false
    @EnvironmentObject private var windows: WindowGateway
    @AppStorage("wristCompact") private var compact = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: { windows.openLauncher(from: .wrist) }) {
                Label("Launcher", systemImage: "square.grid.2x2.fill")
                    .font(.headline).padding(.horizontal, 16).frame(height: 64)
            }
            .buttonStyle(WristControlStyle(shape: Capsule()))
            if magic, let space {
                Button { editingMagic.toggle() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: space.effect.symbol)
                            .font(.title3).foregroundStyle(space.effect.tint)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(space.effect.rawValue).font(.headline)
                            Text(space.particles.renderer.rawValue).font(.caption).foregroundStyle(.secondary)
                        }
                        Image(systemName: editingMagic ? "chevron.down" : "chevron.up")
                            .font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).frame(minWidth: 182, minHeight: 64)
                    .background(space.effect.tint.opacity(editingMagic ? 0.18 : 0.06), in: AppCorners.surface)
                }
                .buttonStyle(WristControlStyle(shape: AppCorners.surface))
                .accessibilityLabel("Voice Magic, \(space.effect.rawValue), \(space.particles.renderer.rawValue)")
                .accessibilityHint(editingMagic ? "Close picker" : "Choose effect and particles")
            }
            if !windows.terminalSessions.isEmpty {
                Button {
                    if editingMagic { editingMagic = false; compact = false }
                    else { compact.toggle() }
                } label: {
                    Label(compact || editingMagic ? "Show recent terminals" : "Hide recent terminals",
                          systemImage: compact || editingMagic ? "chevron.up" : "chevron.down")
                        .labelStyle(.iconOnly).frame(width: 64, height: 64)
                }
                .buttonStyle(WristControlStyle(shape: Circle()))
            }
            ImmersiveWorkspaceControl(exitOnly: true)
                .labelStyle(.iconOnly).controlSize(.large).buttonStyle(.bordered)
                .help("Exit immersive mode")
        }
    }
}

private struct WristTerminalControl: View {
    let index: Int
    @EnvironmentObject private var windows: WindowGateway
    @State private var error: String?

    var body: some View {
        if let session = windows.terminalSessions.dropFirst(index).first {
            VStack(spacing: 8) {
                Button {
                    do { try windows.open(id: session.id); error = nil }
                    catch { self.error = error.localizedDescription }
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "terminal.fill").font(.title3)
                                .foregroundStyle(session.isFocused ? .green : wristAccent)
                            Spacer()
                            Image(systemName: "arrow.up.right").font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(session.payload.headerTitle)
                            .font(.caption.weight(.medium)).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(session.payload.workspaceName ?? session.payload.projectName ?? "Terminal")
                            .lineLimit(1).truncationMode(.middle)
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(14).frame(width: 132, height: 132, alignment: .topLeading)
                    .background(wristAccent.opacity(session.isFocused ? 0.13 : 0.04),
                        in: AppCorners.surface)
                }
                .buttonStyle(WristControlStyle(shape: AppCorners.surface))
                .accessibilityLabel("Open terminal, \(session.payload.displayTitle)")
                .accessibilityValue(session.isFocused ? "Active" : "")
                if let error {
                    Text(error).font(.caption2).foregroundStyle(.orange).frame(width: 160)
                }
            }
            .onChange(of: session.id) { _, _ in error = nil }
        }
    }
}

/// One shape owns the glass, hit target, and gaze feedback, including rounded corners.
private struct WristControlStyle<S: InsettableShape>: ButtonStyle {
    let shape: S

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape([.interaction, .hoverEffect], shape)
            .glassBackgroundEffect(in: shape)
            .overlay {
                shape.fill(wristAccent.opacity(0.12))
                    .overlay { shape.strokeBorder(wristAccent.opacity(0.9), lineWidth: 2) }
                    .hoverEffect { effect, isActive, _ in
                        effect.opacity(isActive ? 1 : 0)
                    }
                    .allowsHitTesting(false)
            }
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .hoverEffect { effect, isActive, _ in
                effect.scaleEffect(isActive ? 1.035 : 1)
            }
            .hoverEffectGroup()
    }
}
