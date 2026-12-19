import SwiftUI

/// A distraction-free practice stage. The production
/// controller handles each release, re-grab and delivery through the lab fixture.
struct VoiceShowcase: View {
    let space: VoiceMagicSpace
    @Environment(LabModel.self) private var lab
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var sound = TerminalVoiceSubmitSound()
    private enum Tour: String, CaseIterable {
        case eclipseOrbit = "--eclipse-orbit"
        case eclipseColors = "--eclipse-colors"
        case solarLooks = "--solar-looks"
        case solarFlick = "--solar-flick"
        case solarInertia = "--solar-inertia"
        case solarTrails = "--solar-trails"
        case solarPinch = "--solar-pinch"
        case solarRelease = "--solar-release"
        case solar = "--solar-flares"
        case shapes = "--plasma-shapes"
        case colors = "--plasma-colors"
        case currents = "--volume-flow"
        case plasma = "--plasma-orbit"
        case particles = "--compare-renderers"
        case effects = "--magic-tour"

        static let eclipseScale: Float = ProcessInfo.processInfo.arguments.contains("--actual-size") ? 1 : 2.25

        var recallsStar: Bool { self == .solarPinch || self == .solarRelease }

        var solarPasses: Int {
            if self == .solarFlick { return MagicRehearsal.flickOffsets.count }
            return recallsStar ? MagicRehearsal.releasePoints.count : 1
        }

        func flow(pass: Int = 0) -> (scale: Float, script: MagicRehearsal.Script)? {
            switch self {
            case .eclipseOrbit, .eclipseColors: (Self.eclipseScale, .eclipseOrbit)
            case .solarInertia, .solarFlick: (1, .solarInertia)
            case .solarTrails: (1.48, .solarTrails)
            case .solarPinch: (2.3, .solarPinch(immediate: pass == 1))
            case .solarRelease: (2, .solarRelease)
            case .solar, .solarLooks: (2.8, .solarOrbit)
            case .shapes, .colors: (2.45, .currents)
            case .currents: (1.8, .currents)
            default: nil
            }
        }

        var hold: TimeInterval {
            switch self {
            case .eclipseOrbit, .eclipseColors: MagicRehearsal.eclipseHold
            case .solarFlick: MagicRehearsal.flickHold
            case .solarInertia: MagicRehearsal.inertiaHold
            case .solarTrails: MagicRehearsal.trailHold
            case .solarPinch: MagicRehearsal.pinchHold
            case .solarRelease: MagicRehearsal.releaseHold
            case .solar: MagicRehearsal.solarDuration
            case .solarLooks: 5
            default: flow() == nil ? 3.4 : 7
            }
        }
    }
    private static let launchTour = Tour.allCases.first { ProcessInfo.processInfo.arguments.contains($0.rawValue) }
    static var launchesTour: Bool { launchTour != nil }

    @State private var tour: Tour?
    private var playing: Bool { tour != nil }
    @State private var attemptedTour = false
    @State private var recalling = false
    @State private var inspecting = false

    private var style: VoiceEffect { space.selection }

    private var canChoose: Bool { !playing && voice.targetID == nil }
    private var canHold: Bool { !playing && !reduceMotion && lab.session.acceptsControls }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 640
            ZStack {
                Color(red: 0.02, green: 0.028, blue: 0.055)
                RadialGradient(colors: [style.tint.opacity(0.19), .clear], center: .bottom,
                               startRadius: 0, endRadius: geometry.size.height * 0.86)
                if canHold {
                    Color.clear
                        .contentShape(AppCorners.surface)
                        .modifier(VoicePinchHold(id: LabModel.terminalID, mode: .terminal, voice: voice))
                        .accessibilityLabel("Pinch and hold to practice with simulated speech")
                }
                if ProcessInfo.processInfo.arguments.contains("--wrist-picker") {
                    VoiceWristPicker(space: space).zIndex(5)
                }
                VStack(spacing: compact ? 8 : 18) {
                    Text(heading)
                        .font(.caption.bold()).tracking(3)
                        .foregroundStyle(style.tint)
                        .allowsHitTesting(false)
                    HStack(spacing: 8) {
                        ForEach(MagicRehearsal.order, id: \.self) { item in
                            Button { if canChoose { space.select(item) } } label: {
                                Label(item.rawValue, systemImage: item.symbol)
                                    .font(.headline)
                                    .foregroundStyle(item == style ? item.tint : Color.white.opacity(0.75))
                                    .padding(.horizontal, compact ? 0 : 8)
                                    .frame(minHeight: 48)
                            }
                            .tint(item == style ? item.tint.opacity(0.36) : .clear)
                            .accessibilityAddTraits(item == style ? .isSelected : [])
                            .allowsHitTesting(canChoose)
                        }
                    }
                    Text(hint)
                        .font(compact ? .callout : .title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .allowsHitTesting(false)
                    Spacer()
                }
                .padding(.top, compact ? 20 : 52)
                VStack {
                    Spacer()
                    Image(systemName: "terminal.fill")
                        .font(.title2)
                        .foregroundStyle(style.tint)
                        .frame(width: 62, height: 62)
                        .background(style.tint.opacity(0.09), in: Circle())
                        .overlay(Circle().strokeBorder(style.tint.opacity(0.44)))
                        .overlay {
                            if let end = voice.sendDeadline {
                                TimelineView(.animation(minimumInterval: 1 / 30)) { clock in
                                    let fraction = end.timeIntervalSince(clock.date) / TerminalVoiceController.sendDelay
                                    Circle().trim(from: 0, to: min(1, max(0, 1 - fraction)))
                                        .stroke(style.tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                }
                            }
                        }
                        .accessibilityHidden(true)
                }
                .padding(.bottom, WindowVoiceControlLayout.edgeInset + WindowVoiceControlLayout.hitSize / 2 - 31)
                .allowsHitTesting(false)
                VStack {
                    Spacer()
                    HStack {
                        if playing {
                            Button("Stop tour", systemImage: "stop.fill", action: stop)
                        } else if voice.targetID == LabModel.terminalID {
                            Button("Clear", systemImage: "xmark", action: stop)
                        } else {
                            Button("Play all", systemImage: "play.fill") { tour = .effects }
                                .disabled(!canHold || !space.trackingReady || !canChoose)
                            Button { tour = .particles } label: {
                                if compact { Image(systemName: "square.split.2x1") }
                                else { Label("Compare", systemImage: "square.split.2x1") }
                            }
                                .accessibilityLabel("Compare particle renderers")
                                .help("Compare particle renderers")
                                .disabled(!canHold || !space.trackingReady || !canChoose)
                        }
                        Spacer()
                        if canChoose {
                            Menu {
                                VoiceParticlePickers(space: space)
                                    .pickerStyle(.menu)
                                Divider()
                                Group {
                                    Button("Watch Eclipse orbit", systemImage: "rotate.3d") { tour = .eclipseOrbit }
                                    Button("Compare Eclipse colors", systemImage: "swatchpalette") { tour = .eclipseColors }
                                    Button("Compare solar looks", systemImage: "sun.max.circle") { tour = .solarLooks }
                                    Menu("Solar Star tours", systemImage: "sun.max") {
                                        Button("Watch solar pinch", systemImage: "sunrise") { tour = .solarPinch }
                                        Button("Watch solar flares", systemImage: "sun.max") { tour = .solar }
                                        Button("Watch solar trails", systemImage: "wind") { tour = .solarTrails }
                                        Button("Watch solar inertia", systemImage: "arrow.left.and.right") { tour = .solarInertia }
                                        Button("Watch solar flick", systemImage: "arrow.up.right") { tour = .solarFlick }
                                        Button("Watch solar release", systemImage: "sun.max.fill") { tour = .solarRelease }
                                    }
                                }
                                .disabled(!canHold || !space.trackingReady)
                                Divider()
                                Group {
                                    Button("Watch currents", systemImage: "water.waves") { tour = .currents }
                                    Button("Compare shapes", systemImage: "square.on.circle") { tour = .shapes }
                                    Button("Compare colors", systemImage: "paintpalette") { tour = .colors }
                                    Button("Inspect Plasma", systemImage: "rotate.3d") { tour = .plasma }
                                }
                                .disabled(!canHold || !space.trackingReady)
                            } label: {
                                Label(space.particles.renderer.rawValue, systemImage: "sparkles")
                            }
                            .accessibilityHint("Choose a particle renderer")
                        } else if playing {
                            Text(currentLabel)
                                .font(.title.bold()).foregroundStyle(style.tint)
                                .padding(.trailing, 16)
                        }
                    }
                }
                .padding(.horizontal, 32)
                .padding(.bottom, compact ? 24 : 56)
            }
        }
        .clipShape(AppCorners.surface)
        .onChange(of: voice.lastSubmission) { _, receipt in
            guard let receipt, receipt.targetID == LabModel.terminalID else { return }
            sound.play(commandID: receipt.commandID, cue: style.cue)
        }
        .task(id: space.trackingReady) {
            guard space.trackingReady, !attemptedTour, !reduceMotion else { return }
            attemptedTour = true
            if !ProcessInfo.processInfo.arguments.contains("--wrist-picker") { tour = Self.launchTour }
        }
        .task(id: tour) {
            if let tour { await runTour(tour) }
        }
        .onChange(of: reduceMotion) { _, value in if value { stop() } }
        .onChange(of: phase) { _, value in if value == .background { stop() } }
        .onDisappear { stop() }
    }

    private var heading: String {
        switch tour {
        case .eclipseOrbit: "PLASMA   /   ECLIPSE ORBIT"
        case .eclipseColors: "PLASMA   /   ECLIPSE COLORS"
        case .solarLooks: "PLASMA   /   SOLAR LOOKS"
        case .solarFlick: "PLASMA   /   SOLAR FLICK"
        case .solarInertia: "PLASMA   /   SOLAR INERTIA"
        case .solarTrails: "PLASMA   /   SOLAR TRAILS"
        case .solarPinch: "PLASMA   /   SOLAR PINCH"
        case .solarRelease: "PLASMA   /   SOLAR RELEASE"
        case .solar: "PLASMA   /   SOLAR FLARES"
        case .shapes: "PLASMA   /   SHAPES"
        case .colors: "\(space.rendering.shape.rawValue.uppercased())   /   COLORS"
        case .plasma: "PLASMA   /   \(space.rendering.palette.rawValue.uppercased())"
        case .currents: "VOICE MAGIC   /   CURRENTS"
        case .particles: "VOICE MAGIC   /   PARTICLE STUDY"
        default: "VOICE MAGIC   /   PRACTICE"
        }
    }

    private var currentLabel: String {
        switch tour {
        case .eclipseOrbit: Tour.eclipseScale == 1 ? "Actual size" : "2.25×"
        case .eclipseColors: space.rendering.eclipsePalette.rawValue
        case .solarLooks, .solar, .solarRelease, .solarPinch, .solarTrails, .solarInertia, .solarFlick:
            space.rendering.solarLook.rawValue
        case .shapes, .plasma: space.rendering.shape.rawValue
        case .colors: space.rendering.palette.rawValue
        default: space.rendering.renderer.rawValue
        }
    }

    private var hint: String {
        if reduceMotion { return "Reduce Motion is on. The flight effects are paused." }
        if !space.trackingReady { return "Waiting for hand tracking…" }
        if recalling && tour?.recallsStar == true { return "Caught! The star is reforming." }
        if tour == .solarRelease { return "The first star lands. The second returns mid-flight." }
        if tour?.flow() != nil {
            if tour == .eclipseOrbit { return "Follow Eclipse into the terminal · \(currentLabel) · Simulated speech" }
            if voice.sendDeadline != nil { return "Sending \(currentLabel) to the terminal…" }
            if tour == .eclipseColors { return "Compare the same orbit and flick with simulated speech." }
            if tour == .solarPinch { return "Watch the wisps gather into a star as speech begins." }
            if tour == .solarTrails { return "Watch the wisps curl back into the star when it stops." }
            if tour == .solarInertia { return "Actual size · Simulated speech" }
            if tour == .solarFlick { return "Still · Up and right · Left and away" }
            if tour == .solarLooks { return "Compare the same five seconds of motion and simulated speech." }
            if tour == .solar { return "Watch the star flare with each burst of simulated speech." }
            return "Each preview uses the same seven seconds of simulated speech."
        }
        if recalling { return "Caught it! Keep drawing, then release again." }
        if voice.sendDeadline != nil { return "Pinch and hold again before it lands to call it back." }
        if inspecting { return "Time is frozen. Follow the same wisps around the core." }
        if tour == .plasma { return "Plasma up close · Simulated speech" }
        if tour == .particles { return "Watch the same gesture with each particle renderer." }
        if playing { return style.instruction }
        #if !targetEnvironment(simulator)
        if let notice = space.trackingNotice { return notice }
        #endif
        if voice.targetID != nil { return style.instruction }
        return "Pinch and hold anywhere below. Move your hand, then release. Speech is simulated."
    }

    private func stop() {
        tour = nil
        if voice.targetID == LabModel.terminalID { lab.stopVoice() }
        recalling = false
        space.simulatedPinch = nil
        space.rehearsal = nil
        space.previewParticles = nil
        space.inspectionStart = nil
        space.flow = nil
        inspecting = false
    }

    private func runTour(_ mode: Tour) async {
        guard voice.targetID == nil else { tour = nil; return }
        defer { if !Task.isCancelled { stop() } }
        do {
            let saved = space.particles
            func preview(_ renderer: VoiceRenderer) -> (VoiceEffect, VoiceParticleSettings) {
                var copy = saved
                copy.renderer = renderer
                return (.orb, copy)
            }
            func solar(_ look: SolarLook, color: EclipsePalette? = nil) -> (VoiceEffect, VoiceParticleSettings) {
                (.orb, .init(renderer: .plasma, shape: .star, palette: .solar, solarLook: look,
                             eclipsePalette: color ?? saved.eclipsePalette))
            }
            let steps: [(VoiceEffect, VoiceParticleSettings)] = switch mode {
            case .eclipseOrbit: [solar(.eclipse)]
            case .eclipseColors: EclipsePalette.allCases.map { solar(.eclipse, color: $0) }
            case .solarLooks: SolarLook.allCases.map { solar($0) }
            case .solar, .solarRelease, .solarPinch, .solarTrails, .solarInertia, .solarFlick:
                Array(repeating: solar(saved.solarLook), count: mode.solarPasses)
            case .particles: VoiceRenderer.allCases.map(preview)
            case .effects: MagicRehearsal.order.map { ($0, saved) }
            case .plasma: [preview(.plasma)]
            case .currents: VoiceRenderer.volumes.map(preview)
            case .shapes:
                PlasmaShape.allCases.map { (.orb, .init(renderer: .plasma, shape: $0)) }
            case .colors:
                PlasmaPalette.allCases.filter { $0 != .automatic }.map {
                    var copy = saved
                    copy.renderer = .plasma
                    copy.palette = $0
                    return (.orb, copy)
                }
            }
            for (index, step) in steps.enumerated() {
                let (item, particles) = step
                guard playing, voice.targetID == nil, lab.session.acceptsControls else { return }
                space.rehearsal = item
                space.previewParticles = particles
                try await Task.sleep(for: .milliseconds(index == 0 ? 850 : 240))
                guard playing, voice.targetID == nil, lab.session.acceptsControls else { return }
                let start = ProcessInfo.processInfo.systemUptime
                space.inspectionStart = mode == .plasma ? start : nil
                let flow = mode.flow(pass: index)
                space.flow = flow.map { (start: start, scale: $0.scale, script: $0.script) }
                space.simulatedPinch = { time in
                    if flow?.script == .eclipseOrbit { return MagicRehearsal.eclipsePoint(at: time - start) }
                    if mode == .solarFlick { return MagicRehearsal.flickPoint(at: time - start, pass: index) }
                    if mode == .solarInertia { return MagicRehearsal.inertiaPoint(at: time - start) }
                    if mode == .solarTrails { return MagicRehearsal.trailPoint(at: time - start) }
                    if mode == .solarRelease { return MagicRehearsal.releasePoints[index] }
                    if mode == .plasma || flow != nil { return [0, 0.235, 0.24] }
                    let seconds = time - start
                    return mode == .particles ? MagicRehearsal.comparisonPoint(at: seconds)
                        : MagicRehearsal.point(at: seconds, style: item)
                }
                let previous = voice.lastSubmission
                lab.stageVoice(.partial, text: "Guide the light home")
                if mode == .plasma {
                    try await Task.sleep(for: .seconds(4))
                    inspecting = true
                    try await Task.sleep(for: .seconds(9))
                    inspecting = false
                }
                try await Task.sleep(for: .seconds(mode.hold))
                guard voice.heldTargetID == LabModel.terminalID else { return }
                voice.endTerminalHold(LabModel.terminalID)
                if item == .comet || (mode.recallsStar && index == 1) {
                    // The fixture finishes recognition for 150 ms before the two-second flight.
                    try await Task.sleep(for: .seconds(1.15))
                    guard voice.sendDeadline != nil else { return }
                    recalling = true
                    voice.beginTerminalHold(LabModel.terminalID)
                    try await Task.sleep(for: .seconds(mode.recallsStar ? MagicRehearsal.reformHold : 2.25))
                    guard voice.heldTargetID == LabModel.terminalID else { return }
                    recalling = false
                    voice.endTerminalHold(LabModel.terminalID)
                }
                try await Task.sleep(for: .seconds(2.95))
                guard voice.lastSubmission != previous, voice.targetID == nil else { return }
            }
        } catch { return }
    }
}
