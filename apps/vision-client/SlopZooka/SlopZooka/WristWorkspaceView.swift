import RealityKit
import SwiftUI
import QuartzCore

private let wristAccent = Color("AccentHighlight")

/// Only mount controls under a readable, authorized hand anchor. Private
/// anchors are reserved for the direct-touch fallback when access is denied.
@MainActor
private final class WristRig {
    let base = Entity()
    let menu = Entity()
    var hand = Wrist.left
    var placement = WristPlacement.inner
    var follow = WristFollow()
    var subscription: EventSubscription?
    private let fallback = AnchorEntity()
    let renderer = VoiceEffectRenderer()
    private let guideRoot = Entity()
    #if !targetEnvironment(simulator)
    private let left = HandReference(.left)
    private let right = HandReference(.right)
    #endif
    var active = false
    #if targetEnvironment(simulator)
    private var guides: HandGuides?
    #endif

    func start(_ content: RealityViewContent, space: VoiceMagicSpace, voice: TerminalVoiceController, wristEnabled: Bool) {
        base.addChild(menu)
        base.isEnabled = false
        // A second stacked RealityView adds layout depth to room coordinates.
        // All ARKit geometry shares the same unmodified immersive scene.
        content.add(renderer.root)
        #if !targetEnvironment(simulator)
        for anchor in [left.index, left.wrist, right.index, right.wrist] { content.add(anchor) }
        #endif
        content.add(guideRoot)
        if wristEnabled {
            guideRoot.addChild(base)
            content.add(fallback)
        }
        subscription?.cancel()
        subscription = content.subscribe(to: SceneEvents.Update.self) { [weak self, weak space] _ in
            guard let self, let space, self.active else { return }
            #if !targetEnvironment(simulator)
            space.sampleHands(left: self.left, right: self.right, in: self.guideRoot)
            #endif
            if self.renderer.enabled { self.renderer.update(space: space, voice: voice) }
            if wristEnabled { self.update(space) }
        }
    }

    private func update(_ space: VoiceMagicSpace) {
        #if targetEnvironment(simulator)
        if space.showHandGuides && guides == nil {
            let overlay = HandGuides()
            guideRoot.addChild(overlay.root)
            guides = overlay
        } else if !space.showHandGuides, let guides {
            guides.root.removeFromParent()
            self.guides = nil
        }
        guides?.begin()
        var wrist: SIMD3<Float>?
        defer {
            if let guides {
                let controls = base.isEnabled && menu.isEnabled && menu.parent === base
                    ? menu.findEntity(named: "tools")?.position(relativeTo: guideRoot) : nil
                guides.finish(wrist: wrist, controls: controls)
            }
        }
        if let guides {
            let origin = SIMD3<Float>(0.075, 1.50, -0.59)
            guides.fixture(wrist: origin)
            wrist = origin
        }
        #else
        let time = CACurrentMediaTime()
        let sample = menu.isEnabled ? space.wristSample(hand, at: time) : nil
        defer {
            if space.showHandGuides {
                let controls = base.isEnabled && menu.isEnabled && menu.parent === base
                    ? menu.findEntity(named: "tools")?.position(relativeTo: guideRoot) : nil
                space.drawHands(left: left, right: right, selected: hand, controls: controls)
            }
        }
        #endif
        guard menu.isEnabled else {
            if base.isEnabled { base.isEnabled = false; follow = WristFollow() }
            return
        }
        #if targetEnvironment(simulator)
        base.position = [0, 1.45, -0.65]
        base.isEnabled = true
        #else
        // Retain the original permission-free, direct-touch menu when
        // tracking is denied. Never place controls at an invented position.
        if space.needsWristFallback {
            base.isEnabled = false
            follow = WristFollow()
            let left = hand == .left
            let target = AnchoringComponent(.hand(left ? .left : .right, location: .wrist), trackingMode: .continuous)
            if fallback.anchoring != target { fallback.anchoring = target }
            if menu.parent !== fallback { fallback.addChild(menu) }
            menu.position = [left ? -0.035 : 0.035, 0.06, 0]
            menu.orientation = simd_quatf(angle: left ? -.pi / 2 : .pi / 2, axis: [0, 1, 0])
                * simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
            return
        }
        if menu.parent !== base {
            base.addChild(menu)
            menu.position = .zero
            menu.orientation = simd_quatf(real: 1, imag: .zero)
        }
        guard let sample else {
            follow.update(nil, time: time)
            base.isEnabled = follow.pose != nil
            return
        }
        let reference = hand == .left ? left : right
        let parent: Entity = space.nativeHands ? reference.index : guideRoot
        if base.parent !== parent {
            parent.addChild(base)
            follow = WristFollow()
        }
        let local = follow.mounted(sample.pose, hand: hand, placement: placement,
                                   parentFromRoom: sample.frame.guideFromRoom,
                                   parentFromHand: sample.frame.guideFromHand, time: time)
        if let local { base.transform = Transform(matrix: local) }
        base.isEnabled = local != nil
        #endif
    }
}

struct WristWorkspaceView: View {
    #if !TERMINAL_LAB
    @EnvironmentObject private var windows: WindowGateway
    @EnvironmentObject private var workspace: ImmersiveWorkspaceState
    #endif
    @Environment(\.voiceSpace) private var space
    @EnvironmentObject private var voice: TerminalVoiceController
    @AppStorage("wristCompact") private var compact = false
    @State private var editingMagic = false
    @State private var rig = WristRig()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if TERMINAL_LAB
    private let magic = true
    private let wristEnabled = ProcessInfo.processInfo.arguments.contains("--wrist-picker")
    #else
    private let wristEnabled = true
    @AppStorage("immersiveVoiceMagic") private var magic = false
    #endif
    @AppStorage("wristMenuHand") private var wrist: Wrist = .left
    @AppStorage("wristPlacement") private var placement: WristPlacement = .inner

    var body: some View {
        #if TERMINAL_LAB
        let terminalCount = 3
        let selecting = editingMagic
        #else
        let terminalCount = min(windows.terminalSessions.count, 3)
        let selecting = editingMagic && magic
        #endif
        let dictating = voice.mode == .terminal && (voice.heldTargetID != nil || voice.sendDeadline != nil ||
            voice.captureState == .finishing || voice.isSubmitting)
        if let space {
            RealityView { content in
                rig.start(content, space: space, voice: voice, wristEnabled: wristEnabled)
                guard wristEnabled else { return }
                let menu = rig.menu
                for child in Array(menu.children) { child.removeFromParent() }
                menu.addChild(attachment("tools", view: WristTools(editingMagic: $editingMagic)))
                menu.addChild(attachment("picker", view: VoiceWristPicker(space: space, presented: $editingMagic)))
                for index in 0..<3 {
                    menu.addChild(attachment("terminal-\(index)", view: WristTerminalControl(index: index)))
                }
            } update: { _ in
                configure(terminalCount: terminalCount, hidden: dictating, selecting: selecting)
            }
            .onChange(of: dictating) { _, active in if active { editingMagic = false } }
            .onAppear { rig.active = true; configureEffects(space) }
            .onChange(of: magic) { _, enabled in
                if !enabled { editingMagic = false }
                configureEffects(space)
            }
            .onChange(of: reduceMotion) { _, _ in configureEffects(space) }
            .onChange(of: space.rendering) { _, _ in rig.renderer.warmUp(space) }
            .onChange(of: space.selection) { _, _ in rig.renderer.warmUp(space) }
            .onDisappear {
                // A restored RealityView may reappear without rerunning make.
                rig.active = false
                rig.follow = WristFollow()
                rig.base.isEnabled = false
                configureEffects(space)
            }
        }
    }

    private func configureEffects(_ space: VoiceMagicSpace) {
        space.presented = magic && rig.active
        if space.presented && !reduceMotion {
            rig.renderer.enabled = true
            rig.renderer.warmUp(space)
        } else {
            rig.renderer.stop()
            space.solarImpact = nil
            space.guideOrb = nil
            if !space.presented { space.pinch.hand = nil }
        }
    }

    private func attachment<V: View>(_ name: String, view: V) -> Entity {
        let entity = Entity()
        entity.name = name
        #if TERMINAL_LAB
        let root = view
        #else
        let root = view.environmentObject(windows).environmentObject(workspace)
        #endif
        entity.components.set(ViewAttachmentComponent(rootView: root
            .environment(\.voiceSpace, space)))
        return entity
    }

    private func configure(terminalCount: Int, hidden: Bool, selecting: Bool) {
        let menu = rig.menu
        if rig.hand != wrist || rig.placement != placement { rig.follow = WristFollow() }
        rig.hand = wrist
        rig.placement = placement
        menu.isEnabled = !hidden
        menu.scale = .init(repeating: 0.74)
        menu.findEntity(named: "tools")?.position = [0, 0, 0.008]
        if let picker = menu.findEntity(named: "picker") {
            picker.isEnabled = selecting
            picker.position = [0, 0.135, 0.004]
        }
        for index in 0..<3 {
            guard let tile = menu.findEntity(named: "terminal-\(index)") else { continue }
            tile.isEnabled = !selecting && !compact && index < terminalCount
            let column = Float(index) - Float(terminalCount - 1) / 2
            tile.position = [column * 0.112, 0.095 + abs(column) * 0.006, 0.006 - abs(column) * 0.012]
            tile.orientation = simd_quatf(angle: -column * 0.15, axis: [0, 1, 0])
        }
    }
}

private struct WristTools: View {
    @Binding var editingMagic: Bool
    @Environment(\.voiceSpace) private var space
    @AppStorage("wristCompact") private var compact = false
    #if TERMINAL_LAB
    private let magic = true
    @State private var opened = false
    #else
    @AppStorage("immersiveVoiceMagic") private var magic = false
    @EnvironmentObject private var windows: WindowGateway
    #endif

    var body: some View {
        HStack(spacing: 12) {
            Button {
                #if TERMINAL_LAB
                opened.toggle()
                #else
                windows.openLauncher(from: .wrist)
                #endif
            } label: {
                #if TERMINAL_LAB
                Label(opened ? "Opened" : "Launcher", systemImage: opened ? "checkmark" : "square.grid.2x2.fill")
                    .font(.headline).frame(width: 148, height: 76)
                #else
                Label("Launcher", systemImage: "square.grid.2x2.fill")
                    .font(.headline).frame(width: 148, height: 76)
                #endif
            }
            .buttonStyle(WristPressStyle(shape: Capsule(), control: "launcher"))
            .glassBackgroundEffect(in: Capsule())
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
                    .padding(.horizontal, 16).frame(width: 198, height: 76)
                    .background(space.effect.tint.opacity(editingMagic ? 0.18 : 0.06), in: AppCorners.surface)
                }
                .buttonStyle(WristPressStyle(shape: AppCorners.surface, control: "picker"))
                .glassBackgroundEffect(in: AppCorners.surface)
                .accessibilityLabel("Voice Magic, \(space.effect.rawValue), \(space.particles.renderer.rawValue)")
                .accessibilityHint(editingMagic ? "Close picker" : "Choose effect and particles")
            }
            #if TERMINAL_LAB
            let hasTerminals = true
            #else
            let hasTerminals = !windows.terminalSessions.isEmpty
            #endif
            if hasTerminals {
                Button {
                    if editingMagic { editingMagic = false; compact = false }
                    else { compact.toggle() }
                } label: {
                    Label(compact || editingMagic ? "Show recent terminals" : "Hide recent terminals",
                          systemImage: compact || editingMagic ? "chevron.up" : "chevron.down")
                        .labelStyle(.iconOnly).frame(width: 76, height: 76)
                }
                .buttonStyle(WristPressStyle(shape: Circle(), control: "recents"))
                .glassBackgroundEffect(in: Circle())
            }
            #if TERMINAL_LAB
            Image(systemName: "arrow.uturn.backward").frame(width: 64, height: 64).glassBackgroundEffect(in: Circle()).accessibilityHidden(true)
            #else
            ImmersiveWorkspaceControl(exitOnly: true)
                .labelStyle(.iconOnly).controlSize(.large).buttonStyle(.bordered)
                .help("Exit immersive mode")
            #endif
        }
    }
}

private struct WristTerminalControl: View {
    let index: Int
    #if TERMINAL_LAB
    @State private var opened = false
    #else
    @EnvironmentObject private var windows: WindowGateway
    @State private var error: String?
    #endif

    var body: some View {
        #if TERMINAL_LAB
        tile(title: opened ? "Opened" : ["Orb motion", "App shell", "Simulator"][index],
             detail: "Terminal \(index + 1)", focused: index == 0) { opened.toggle() }
        #else
        if let session = windows.terminalSessions.dropFirst(index).first {
            VStack(spacing: 8) {
                tile(title: session.payload.headerTitle,
                     detail: session.payload.workspaceName ?? session.payload.projectName ?? "Terminal",
                     focused: session.isFocused) {
                    do { try windows.open(id: session.id); error = nil }
                    catch { self.error = error.localizedDescription }
                }
                .accessibilityLabel("Open terminal, \(session.payload.displayTitle)")
                .accessibilityValue(session.isFocused ? "Active" : "")
                if let error { Text(error).font(.caption2).foregroundStyle(.orange).frame(width: 160) }
            }
            .onChange(of: session.id) { _, _ in error = nil }
        }
        #endif
    }

    private func tile(title: String, detail: String, focused: Bool, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "terminal.fill").font(.title3)
                        .foregroundStyle(focused ? .green : wristAccent).accessibilityHidden(true)
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Text(title).font(.headline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Text(detail).lineLimit(1).truncationMode(.middle).font(.caption2).foregroundStyle(.secondary)
            }
            .padding(14).frame(width: 140, height: 128, alignment: .topLeading)
            .background(wristAccent.opacity(focused ? 0.13 : 0.04), in: AppCorners.surface)
        }
        .buttonStyle(WristPressStyle(shape: AppCorners.surface, control: "terminal"))
        .glassBackgroundEffect(in: AppCorners.surface)
    }
}
