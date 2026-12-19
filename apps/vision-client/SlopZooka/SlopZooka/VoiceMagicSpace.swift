import ARKit
import QuartzCore
import RealityKit
import SwiftUI

extension EnvironmentValues {
    @Entry var voiceSpace: VoiceMagicSpace?
}

/// Shared only by the immersive scene and terminal windows. No hand poses are persisted.
@MainActor @Observable
final class VoiceMagicSpace {
    private static let preference = "immersiveVoiceEffect"
    private(set) var effect = VoiceEffect.restored(UserDefaults.standard.string(forKey: preference))

    var particles = VoiceParticleSettings.restored(from: .standard, isDev: CompanionHealthResponse.isDev) {
        didSet { particles.save(to: .standard) }
    }

    func select(_ style: VoiceEffect) {
        effect = style
        UserDefaults.standard.set(style.rawValue, forKey: Self.preference)
    }

    #if TERMINAL_LAB
    var rehearsal: VoiceEffect?
    var previewParticles: VoiceParticleSettings?
    var rendering: VoiceParticleSettings { previewParticles ?? particles }
    @ObservationIgnored var simulatedPinch: ((TimeInterval) -> SIMD3<Float>)?
    @ObservationIgnored var inspectionStart: TimeInterval?
    @ObservationIgnored var flow: (start: TimeInterval, scale: Float, script: MagicRehearsal.Script)?
    var selection: VoiceEffect { rehearsal ?? effect }
    #else
    var selection: VoiceEffect { effect }
    var rendering: VoiceParticleSettings { particles }
    #endif

    #if TERMINAL_LAB
    var showHandGuides = ProcessInfo.processInfo.arguments.contains("--hand-guides")
    #else
    var showHandGuides = CompanionHealthResponse.isDev
    #endif
    @ObservationIgnored var guideOrb: SIMD3<Float>?
    var presented = false
    var trackingNotice: String?
    var solarImpact: SolarImpact?
    @ObservationIgnored weak var landing: VoiceLandingSurface?
    @ObservationIgnored var destination: String?
    let pinch = VoicePinch()
    @ObservationIgnored private var gripEstimate = VoiceGripEstimate()
    @ObservationIgnored private var gripGeneration: UInt64?
    private var provider: HandTrackingProvider?
    @ObservationIgnored private var world: WorldTrackingProvider?
    @ObservationIgnored private(set) var nativeHands = false
    @ObservationIgnored private var leftSample: TrackedHand?
    @ObservationIgnored private var rightSample: TrackedHand?

    func sampleHands(left: HandReference, right: HandReference, in room: Entity) {
        let hands = provider?.state == .running ? provider?.handAnchors(at: CACurrentMediaTime()) : nil
        leftSample = left.sample(hands?.leftHand, in: room, guides: showHandGuides, authorized: nativeHands)
        rightSample = right.sample(hands?.rightHand, in: room, guides: showHandGuides, authorized: nativeHands)
    }

    func drawHands(left: HandReference, right: HandReference, selected: Wrist, controls: SIMD3<Float>?) {
        left.draw(leftSample, orb: pinch.hand == .left ? guideOrb : nil, controls: selected == .left ? controls : nil)
        right.draw(rightSample, orb: pinch.hand == .right ? guideOrb : nil, controls: selected == .right ? controls : nil)
    }

    #if TERMINAL_LAB
    var trackingReady: Bool { provider != nil || trackingNotice != nil }
    #endif
    // A paused provider still owns the current mount. Reparenting during a
    // window transition would move the menu onto the permission-free layout.
    var needsWristFallback: Bool { trackingNotice != nil || (provider != nil && world == nil) }

    func track() async {
        trackingNotice = nil
        #if targetEnvironment(simulator)
        #if TERMINAL_LAB
        trackingNotice = "The simulator moves the pinch for you."
        #else
        trackingNotice = "Simulator uses a fixed pinch point in front of the terminal."
        #endif
        #else
        guard HandTrackingProvider.isSupported else {
            trackingNotice = "Hand tracking is unavailable. You can still dictate."
            return
        }
        let session = ARKitSession()
        let hands = HandTrackingProvider()
        let spatial = SpatialTrackingSession()
        let tracking = WorldTrackingProvider()
        defer {
            session.stop()
            if provider === hands {
                provider = nil
                nativeHands = false
                leftSample = nil
                rightSample = nil
            }
            Task { await spatial.stop() }
            if world === tracking { world = nil }
        }
        do {
            if WorldTrackingProvider.isSupported {
                try await session.run([hands, tracking])
            } else {
                try await session.run([hands])
            }
            try Task.checkCancellation()
            // Request readable hand anchors only after the existing ARKit grant.
            let unavailable = await spatial.run(.init(tracking: [.hand]))
            try Task.checkCancellation()
            nativeHands = unavailable?.anchor.contains(.hand) != true
            AppLog("wrist").info("tracking.session", ["nativeHands": String(nativeHands)])
            provider = hands
            if WorldTrackingProvider.isSupported { world = tracking }
            for await event in session.events {
                if Task.isCancelled { return }
                if case .dataProviderStateChanged(_, .stopped, _) = event, hands.state == .stopped { break }
            }
        } catch {
            if Task.isCancelled { return }
        }
        if !Task.isCancelled {
            trackingNotice = "Check Hand Tracking in Settings → Privacy & Security. Dictation still works."
        }
        #endif
    }

    func wristSample(_ hand: Wrist, at time: TimeInterval) -> (pose: WristPose, frame: TrackedHand)? {
        guard let provider, provider.state == .running,
              let device = world?.queryDeviceAnchor(atTimestamp: time), device.trackingState == .tracked else { return nil }
        guard let sample = hand == .left ? leftSample : rightSample else { return nil }
        let matrix = sample.transform
        let skeleton = sample.skeleton
        func point(_ name: HandSkeleton.JointName) -> SIMD3<Float> {
            (matrix * skeleton.joint(name).anchorFromJointTransform.columns.3).xyz
        }
        let wrist = matrix.columns.3.xyz
        let elbow = point(.forearmArm)
        let forearm = simd_distance(elbow, wrist) > 0.025 ? elbow : 2 * wrist - point(.middleFingerKnuckle)
        let pose = WristPose(wrist: wrist, forearm: forearm, index: point(.indexFingerKnuckle),
                            little: point(.littleFingerKnuckle), viewer: device.originFromAnchorTransform.columns.3.xyz)
        return (pose, sample)
    }

    func directionToViewer(from point: SIMD3<Float>) -> SIMD3<Float>? {
        #if targetEnvironment(simulator)
        return nil
        #else
        guard let world, world.state == .running,
              let device = world.queryDeviceAnchor(atTimestamp: CACurrentMediaTime()),
              device.trackingState == .tracked else { return nil }
        return device.originFromAnchorTransform.columns.3.xyz - point
        #endif
    }

    func turnGrip(_ turn: inout VoiceGripTurn, held: Bool, time: TimeInterval) {
        let sample = pinch.hand.flatMap { $0 == .left ? leftSample : rightSample }
        var fingers: simd_quatf?
        if let skeleton = sample?.skeleton {
            let index = skeleton.joint(.indexFingerIntermediateTip)
            let thumb = skeleton.joint(.thumbIntermediateTip)
            if index.isTracked && thumb.isTracked {
                fingers = VoiceGripTurn.fingers(index: index.anchorFromJointTransform.columns.3.xyz,
                                                thumb: thumb.anchorFromJointTransform.columns.3.xyz)
            }
        }
        turn.update(hand: sample.map { simd_quatf($0.transform) }, fingers: fingers, held: held, time: time)
    }

    func fingertips(relativeTo terminal: float4x4, eclipse: Bool) -> (position: SIMD3<Float>, grip: EclipseGrip?)? {
        #if TERMINAL_LAB
        if let point = simulatedPinch?(ProcessInfo.processInfo.systemUptime) {
            return ((terminal * SIMD4<Float>(point, 1)).xyz, nil)
        }
        #endif
        #if targetEnvironment(simulator)
        #if TERMINAL_LAB
        let elapsed = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 3.4)
        return ((terminal * SIMD4<Float>(MagicRehearsal.point(at: elapsed), 1)).xyz, nil)
        #else
        return ((terminal * SIMD4<Float>(0.16, 0.10, 0.20, 1)).xyz, nil)
        #endif
        #else
        guard let hand = pinch.hand, let provider, provider.state == .running else { return nil }
        guard let sample = hand == .left ? leftSample : rightSample else { return nil }
        func local(_ name: HandSkeleton.JointName) -> SIMD3<Float>? {
            let joint = sample.skeleton.joint(name)
            guard joint.isTracked else { return nil }
            return joint.anchorFromJointTransform.columns.3.xyz
        }
        func worldPoint(_ position: SIMD3<Float>) -> SIMD3<Float> {
            (sample.transform * SIMD4(position, 1)).xyz
        }
        func point(_ name: HandSkeleton.JointName) -> SIMD3<Float>? { local(name).map(worldPoint) }
        let indexTip = local(.indexFingerTip), thumbTip = local(.thumbTip)
        if gripGeneration != pinch.generation {
            gripGeneration = pinch.generation
            gripEstimate = VoiceGripEstimate()
        }
        guard let estimate = gripEstimate.resolve(index: indexTip, thumb: thumbTip,
            indexJoint: local(.indexFingerIntermediateTip) ?? local(.indexFingerIntermediateBase),
            thumbJoint: local(.thumbIntermediateTip) ?? local(.thumbIntermediateBase),
            at: CACurrentMediaTime()) else { return nil }
        let midpoint = worldPoint(estimate)
        guard let index = indexTip.map(worldPoint), let thumb = thumbTip.map(worldPoint) else { return (midpoint, nil) }
        // Never stall the gesture for a missing knuckle. Only the light
        // needs the bend of the two fingers.
        guard eclipse, let ip = point(.thumbIntermediateTip), let thumbBase = point(.thumbIntermediateBase),
              let dip = point(.indexFingerIntermediateTip), let pip = point(.indexFingerIntermediateBase)
        else { return (midpoint, nil) }
        return (midpoint, EclipseGrip(thumb: .init(tip: thumb, joint: ip, base: thumbBase),
                                      index: .init(tip: index, joint: dip, base: pip)))
        #endif
    }
}

struct VoiceParticlePickers: View {
    @Bindable var space: VoiceMagicSpace

    var body: some View {
        Picker("Particles", selection: $space.particles.renderer) {
            ForEach(VoiceRenderer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        if space.particles.renderer == .plasma {
            Picker("Shape", selection: $space.particles.shape) {
                ForEach(PlasmaShape.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Color", selection: $space.particles.palette) {
                ForEach(PlasmaPalette.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if space.particles.isSolarStar {
                Picker("Solar look", selection: $space.particles.solarLook) {
                    ForEach(SolarLook.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if space.particles.solarLook == .eclipse {
                    Picker("Eclipse color", selection: $space.particles.eclipsePalette) {
                        ForEach(EclipsePalette.allCases, id: \.self) { palette in
                            Label(palette.rawValue, systemImage: "circle.fill")
                                .foregroundStyle(Color(sRGBBytes: palette.colors.rim))
                                .tag(palette)
                        }
                    }
                }
            }
        }
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { [x, y, z] }
}

struct SpatialVoiceTarget: ViewModifier {
    let id: String
    @Environment(\.voiceSpace) private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var voice: TerminalVoiceController

    func body(content: Content) -> some View {
        content
            .environment(\.voicePinch, space?.pinch)
            .environment(\.voiceCue, space?.presented == true ? space?.selection.cue ?? "terminal-voice-submit" : "terminal-voice-submit")
            .overlay(alignment: space?.selection == .harp ? .center : .bottom) {
                if let space, space.presented, !reduceMotion {
                    if voice.mode == .terminal, voice.targetID == id {
                        VoiceLanding(space: space, id: id)
                    }
                    VoiceArrival(id: id, style: space.selection, solarLook: space.rendering.activeSolarLook,
                                 eclipsePalette: space.rendering.eclipsePalette)
                }
            }
    }
}

private extension Color {
    init(sRGBBytes rgb: SIMD3<Float>) {
        self.init(red: Double(rgb.x) / 255, green: Double(rgb.y) / 255, blue: Double(rgb.z) / 255)
    }
}

private extension SolarLook {
    func receiptColors(_ palette: EclipsePalette) -> (glow: Color, rim: Color) {
        switch self {
        case .classic, .photosphere: (.yellow, .orange)
        case .eclipse: (Color(sRGBBytes: palette.colors.glow), Color(sRGBBytes: palette.colors.rim))
        case .magnetar: (Color(red: 0.74, green: 0.94, blue: 1), Color(red: 0.24, green: 0.56, blue: 1))
        }
    }
}

/// Animate a successful receipt at the same point as the 3D marker. A countdown
/// that gets recalled, cancelled, or rejected never produces an arrival.
struct VoiceArrival: View {
    let id: String
    let style: VoiceEffect
    var solarLook: SolarLook?
    var eclipsePalette: EclipsePalette = .gold
    @EnvironmentObject private var voice: TerminalVoiceController
    @State private var impact: Date?
    @State private var landed = VoiceEffect.orb
    @State private var landedSolar: (glow: Color, rim: Color)?

    var body: some View {
        let inset = WindowVoiceControlLayout.edgeInset + WindowVoiceControlLayout.hitSize / 2
        ZStack {
            if let impact {
                TimelineView(.animation(minimumInterval: 1 / 60)) { clock in
                    let t = min(1, max(0, clock.date.timeIntervalSince(impact) / 0.62))
                    Canvas { context, size in
                        context.translateBy(x: size.width / 2, y: size.height / 2)
                        context.opacity = 1 - t * t
                        let reach = 1 - pow(1 - t, 3)
                        let tint = landed.tint
                        if let colors = landedSolar {
                            // The last knot of plasma becomes a wave of light
                            // across the terminal only once it accepts the draft.
                            let radius = 13 + 64 * reach
                            let glow = Gradient(colors: [
                                .white.opacity(0.82), colors.glow.opacity(0.56),
                                colors.rim.opacity(0.19), .clear
                            ])
                            let disk = CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)
                            context.fill(Path(ellipseIn: disk), with: .radialGradient(
                                glow, center: .zero, startRadius: 0, endRadius: radius))
                            context.stroke(Path(ellipseIn: disk), with: .color(colors.rim.opacity(0.72)), lineWidth: 2 - t)
                            for i in 0..<26 {
                                let angle = Double(i) * 2.4 + 0.68 * reach
                                let r = radius * (0.63 + Double(i * 13 % 23) / 45)
                                let dot = (1 - t) * CGFloat(1 + i % 3)
                                let rect = CGRect(x: cos(angle) * r - dot, y: sin(angle) * r - dot,
                                                  width: dot * 2, height: dot * 2)
                                context.fill(Path(ellipseIn: rect), with: .color(i.isMultiple(of: 3) ? .white : colors.glow))
                            }
                        } else if landed == .orb || landed == .harp {
                            let count = landed == .orb ? 2 : 3
                            for i in 0..<count {
                                let r = (18 + 54 * reach) * (1 - Double(i) * 0.22)
                                let w = landed == .orb ? r : r * 1.6
                                let h = landed == .orb ? r : r * 0.44
                                let rect = CGRect(x: -w, y: -h, width: 2 * w, height: 2 * h)
                                context.stroke(Path(ellipseIn: rect), with: .color(tint), lineWidth: 2.5 - t * 2)
                            }
                        } else {
                            for i in 0..<24 {
                                let angle = Double(i) * 2.4 + (landed == .comet ? t * 1.7 : 0)
                                let radius = 14 + reach * Double(30 + i * 17 % 32)
                                let dot = CGFloat(2 + i % 3) * (1 - t * 0.7)
                                let x = cos(angle) * radius
                                let y = sin(angle) * radius
                                let rect = CGRect(x: x - dot, y: y - dot, width: dot * 2, height: dot * 2)
                                context.fill(Path(ellipseIn: rect), with: .color(i.isMultiple(of: 4) ? .white : tint))
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 240, height: inset * 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: voice.lastSubmission) { _, receipt in
            guard receipt?.targetID == id else { return }
            landed = style
            landedSolar = solarLook?.receiptColors(eclipsePalette)
            impact = Date()
        }
        .task(id: impact) {
            guard impact != nil else { return }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            impact = nil
        }
    }
}

/// Only the window owns this surface. Its origin is the landing point, and
/// all distances are in the marker's local RealityKit space.
@MainActor
final class VoiceLandingSurface {
    let marker = Entity()
}

/// The marker lives in the actual terminal window so moving or resizing it
/// retargets an ongoing flight without estimating window placement.
private struct VoiceLanding: View {
    let space: VoiceMagicSpace
    let id: String
    @EnvironmentObject private var voice: TerminalVoiceController
    @State private var surface = VoiceLandingSurface()

    var body: some View {
        GeometryReader { geometry in
            let inset = WindowVoiceControlLayout.edgeInset + WindowVoiceControlLayout.hitSize / 2
            let landingY = space.selection == .harp ? geometry.size.height / 2 : geometry.size.height - inset
            let center = Point3D(x: geometry.size.width / 2, y: landingY, z: 0)
            RealityView { content in
                content.add(surface.marker)
            } update: { content in
                surface.marker.position = content.convert(center, from: .local, to: .scene)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .frame(depth: 0)
            .clipShape(AppCorners.surface)
            .overlay {
                if let impact = space.solarImpact, impact.target == id, impact.deadline == voice.sendDeadline {
                    // Draw in the exact same local coordinates as the marker.
                    // Only this overlay ticks. The terminal contents stay live.
                    TimelineView(.animation) { clock in
                        let pull = impact.pull(at: clock.date, duration: TerminalVoiceController.sendDelay)
                        AppCorners.surface.fill(.white)
                            .colorEffect(ShaderLibrary.slzSolarImpact(
                                .float2(geometry.size), .float2(Float(center.x), Float(center.y)),
                                .float(Float(AppCorners.surface.cornerSize.width)), .float(pull),
                                .float(impact.look.shaderIndex), .float(impact.eclipsePalette.shaderIndex)))
                    }
                    .transition(.identity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            space.landing = surface
            space.destination = id
        }
        .onDisappear {
            if space.landing === surface {
                space.landing = nil
                space.destination = nil
                space.solarImpact = nil
            }
        }
    }
}

@MainActor
final class VoiceEffectRenderer {
    let root = Entity()
    var enabled = false
    private var flight = VoiceFlight()
    private var gripTurn = VoiceGripTurn()
    private var viewpoint = PlasmaViewpoint()
    private var plasmaClock = PlasmaClock()
    private var gather = SolarGather()
    private var inertia = SolarInertia()
    private var wake = SolarWake()
    private var target: String?
    private var style: VoiceEffect?
    private var settings: VoiceParticleSettings?
    private var layers: [any VoiceEffectRendering] = []
    private var eclipseAudio: VoiceSolarAudio?

    // Prepare the chosen mesh, atlas and pipeline before the next mic hold.
    func warmUp(_ space: VoiceMagicSpace) {
        guard enabled, target == nil else { return }
        root.isEnabled = false
        prepare(space.selection, settings: space.rendering)
    }

    private func prepare(_ selection: VoiceEffect, settings: VoiceParticleSettings) {
        guard selection != style || settings != self.settings else { return }
        for layer in layers { layer.root.removeFromParent() }
        layers.removeAll(keepingCapacity: true)
        style = selection
        self.settings = settings
        let requested = settings.renderer
        let particles: (any VoiceEffectRendering)? = switch requested {
        case .classic: nil
        case .flow: VoiceFlow(style: selection)
        case .plasma, .aurora, .ink:
            VoicePlasma(style: selection, settings: settings)
        case .filaments: VoiceFilaments(style: selection)
        }
        if requested != .classic && particles == nil {
            AppLog("voice-magic").warn("renderer.fallback", ["renderer": requested.rawValue])
        }
        // Preserve the physical gesture (waveform, ribbon or flock) while
        // swapping the light at the fingertips. Classic doubles as fallback.
        switch selection {
        case .orb: break
        case .comet: layers.append(VoiceComet(drawHead: particles == nil))
        case .fireflies: layers.append(VoiceFireflies(drawLeader: particles == nil))
        case .harp: layers.append(VoiceResonance(drawPick: particles == nil))
        }
        if let particles { layers.append(particles) }
        if settings.activeSolarLook == .eclipse, particles is VoicePlasma, eclipseAudio == nil {
            eclipseAudio = VoiceSolarAudio(root: root)
        }
        if layers.isEmpty { layers.append(VoiceGlow()) }
        for layer in layers { root.addChild(layer.root) }
    }

    func stop() {
        enabled = false
        reset()
    }

    private func reset() {
        eclipseAudio?.stop()
        root.isEnabled = false
        for layer in layers { layer.reset() }
        flight = VoiceFlight()
        gripTurn = VoiceGripTurn()
        viewpoint = PlasmaViewpoint()
        plasmaClock = PlasmaClock()
        gather = SolarGather()
        inertia = SolarInertia()
        wake = SolarWake()
        target = nil
    }

    func update(space: VoiceMagicSpace, voice: TerminalVoiceController) {
        // Publish once at contact and clear on every exit, including recall,
        // tracking loss and cancellation. Only lastSubmission signals success.
        space.guideOrb = nil
        var contact: SolarImpact?
        defer {
            if space.solarImpact != contact { space.solarImpact = contact }
        }
        guard enabled, let id = voice.targetID, voice.mode == .terminal,
              voice.heldTargetID == id || voice.sendDeadline != nil || voice.isSubmitting || voice.captureState == .finishing,
              id == space.destination, let surface = space.landing,
              let transform = surface.marker.transformMatrix(relativeTo: .immersiveSpace) else {
            if target != nil { reset() }
            return
        }
        if target != id {
            reset()
            prepare(space.selection, settings: space.rendering)
            target = id
        }
        let time = ProcessInfo.processInfo.systemUptime
        let held = voice.heldTargetID == id
        space.turnGrip(&gripTurn, held: held, time: time)
        let normal = simd_normalize(transform.columns.2.xyz)
        // The last 35 mm belong to the window's ripple. Leave room for the
        // thickness of the stream and the raised terminal controls.
        let destination = transform.columns.3.xyz + normal * 0.035
        let look = settings?.activeSolarLook
        let solar = look != nil
        var grip: EclipseGrip?
        var progress: Float = 0
        if let deadline = voice.sendDeadline {
            progress = min(1, max(0, Float(1 - deadline.timeIntervalSinceNow / TerminalVoiceController.sendDelay)))
            flight.fly(to: destination, progress: progress, at: time, solar: solar)
        } else if voice.isSubmitting {
            progress = 1
            flight.fly(to: destination, progress: 1, at: time, solar: solar)
        } else if held {
            let sample = space.fingertips(relativeTo: transform, eclipse: look == .eclipse)
            flight.follow(sample?.position, at: time)
            grip = sample?.grip
        } else if solar {
            // Continue immediately on lift, including the recognition gap.
            flight.fly(to: destination, progress: 0, at: time, solar: true)
        }
        guard let position = flight.position else {
            eclipseAudio?.stop()
            inertia = SolarInertia()
            wake = SolarWake()
            if root.isEnabled {
                for layer in layers { layer.reset() }
                root.isEnabled = false
            }
            return
        }
        var energy: Float
        if !held { energy = 0.35 }
        else if style == .harp { energy = VoiceWaveHistory.level(voice.audioMeter.levels) }
        else { energy = Float(voice.audioMeter.displayLevels(at: time).last ?? 0) }
        #if TERMINAL_LAB
        if let flow = space.flow {
            let elapsed = time - flow.start
            switch flow.script {
            case .eclipseOrbit: if held { energy = MagicRehearsal.eclipseLevel(at: elapsed) }
            case .solarOrbit: energy = MagicRehearsal.solarLevel(at: elapsed)
            case .solarPinch(let immediate):
                if held { energy = MagicRehearsal.pinchLevel(at: elapsed, immediate: immediate) }
            case .solarTrails: if held { energy = MagicRehearsal.trailLevel(at: elapsed) }
            case .solarInertia: if held { energy = MagicRehearsal.inertiaLevel(at: elapsed) }
            case .solarRelease: if held { energy = MagicRehearsal.releaseLevel(at: elapsed) }
            case .currents: if held { energy = MagicRehearsal.volumeLevel(at: elapsed) }
            }
        }
        #endif
        root.isEnabled = true
        var frame = VoiceEffectFrame(position: position, destination: destination,
            right: simd_normalize(transform.columns.0.xyz), time: time, energy: energy, progress: progress, held: held)
        frame.windowNormal = normal
        frame.handRotation = float3x3(gripTurn.rotation)
        if let renderer = settings?.renderer, VoiceRenderer.volumes.contains(renderer) {
            frame.solarPull = flight.solarPull
            frame.solarCoast = flight.solarCoast
            frame.solarMomentum = flight.solarMomentum
            #if TERMINAL_LAB
            // Keep the frozen inspection and quiet-flare reference on the
            // mature star. The pinch rehearsal exercises the full sequence.
            let forming = solar && space.inspectionStart == nil && space.flow?.script != .solarOrbit
            let spin = forming && look == .eclipse && space.flow?.script != .eclipseOrbit
            if let start = space.inspectionStart {
                frame.inspectPlasma(elapsed: time - start)
            } else if let flow = space.flow {
                // Follow the star's rewind as the recalled core reforms.
                let shrink = solar ? frame.solarPull : progress
                frame.plasmaScale = flow.scale - shrink * (flow.scale - 1)
                if flow.script == .solarOrbit {
                    frame.plasmaRotation = MagicRehearsal.solarRotation(at: time - flow.start)
                } else if flow.script == .eclipseOrbit {
                    let t = time - flow.start
                    frame.plasmaRotation = MagicRehearsal.eclipseCamera(at: t).transpose * MagicRehearsal.eclipseSpin(at: t)
                }
            }
            #else
            let forming = solar
            let spin = look == .eclipse
            #endif
            plasmaClock.advance(&frame)
            if spin { frame.plasmaRotation = VoiceEffectFrame.eclipseSpin(frame.plasmaTime) }
            frame.plasmaRotation = frame.handRotation * frame.plasmaRotation
            if forming { gather.advance(&frame) }
            if solar { inertia.advance(&frame) }
            frame.clearWindow()
            if solar { wake.advance(&frame) }
            viewpoint.face(space.directionToViewer(from: frame.position))
            frame.plasmaBasis = viewpoint.basis
            frame.plasmaDistance = viewpoint.distance
        } else {
            frame.clearWindow()
        }
        if look == .eclipse {
            frame.eclipseGrip = grip
            eclipseAudio?.update(frame)
        }
        if held && space.showHandGuides { space.guideOrb = frame.position }
        for layer in layers { layer.update(frame) }
        if let look, !held, let plasma = layers.last as? VoicePlasma {
            contact = SolarImpact(target: id, deadline: voice.sendDeadline,
                                  pull: plasma.renderedPull, transferring: plasma.transferring,
                                  look: look, eclipsePalette: plasma.eclipsePalette)
        }
    }
}

@MainActor
private protocol VoiceEffectRendering: AnyObject {
    var root: Entity { get }
    func update(_ frame: VoiceEffectFrame)
    func reset()
}

extension VoiceFlow: VoiceEffectRendering {}
extension VoicePlasma: VoiceEffectRendering {}
extension VoiceFilaments: VoiceEffectRendering {}
extension VoiceComet: VoiceEffectRendering {}
extension VoiceFireflies: VoiceEffectRendering {}
extension VoiceResonance: VoiceEffectRendering {}

/// Three tapering sparks give a perfectly round classic core a readable roll.
@MainActor
func addGripSparks(to core: Entity, radius: Float) {
    let material = UnlitMaterial(color: .white, applyPostProcessToneMap: false)
    let sphere = MeshResource.generateSphere(radius: radius * 0.13)
    for i in 0..<3 {
        let spark = ModelEntity(mesh: sphere, materials: [material])
        let angle = 0.7 + Float(i) * 0.26
        spark.position = SIMD3(cos(angle), sin(angle), 0.32 - Float(i) * 0.21) * radius * 1.45
        spark.scale = .init(repeating: 1 - 0.24 * Float(i))
        core.addChild(spark)
    }
}

@MainActor
private final class VoiceGlow: VoiceEffectRendering {
    let root = Entity()
    private let trail = Entity()

    init() {
        let material = UnlitMaterial(color: .white, applyPostProcessToneMap: false)
        let core = ModelEntity(mesh: .generateSphere(radius: 0.008), materials: [material])
        root.addChild(core)
        addGripSparks(to: root, radius: 0.014)
        for (radius, opacity) in [(0.014, 0.52), (0.021, 0.24), (0.03, 0.10)] {
            var glow = UnlitMaterial(color: .cyan)
            glow.blending = .transparent(opacity: .init(floatLiteral: Float(opacity)))
            root.addChild(ModelEntity(mesh: .generateSphere(radius: Float(radius)), materials: [glow]))
        }
        root.components.set(VoiceParticles.cloud())
        root.addChild(trail)
    }

    func reset() {
        trail.components.remove(ParticleEmitterComponent.self)
    }

    func update(_ frame: VoiceEffectFrame) {
        root.position = frame.position
        root.orientation = simd_quatf(frame.handRotation)
        root.scale = SIMD3(repeating: 0.68 + 0.5 * frame.energy)
        if frame.progress > 0 && frame.progress < 1 {
            if !trail.components.has(ParticleEmitterComponent.self) {
                var stream = VoiceParticles.cloud()
                stream.emitterShape = .point
                stream.particlesInheritTransform = false
                stream.mainEmitter.attractionStrength = 0
                stream.mainEmitter.vortexStrength = 0
                stream.mainEmitter.lifeSpan = 0.32
                stream.mainEmitter.sizeMultiplierAtEndOfLifespan = 0
                stream.mainEmitter.opacityCurve = .linearFadeOut
                trail.components.set(stream)
            }
        } else if trail.components.has(ParticleEmitterComponent.self) {
            trail.components.remove(ParticleEmitterComponent.self)
        }
    }
}

enum VoiceParticles {
    static func cloud() -> ParticleEmitterComponent {
        var cloud = ParticleEmitterComponent()
        cloud.emitterShape = .sphere
        cloud.emitterShapeSize = SIMD3(repeating: 0.045)
        cloud.birthLocation = .surface
        cloud.simulationState = .play
        cloud.isEmitting = true
        cloud.speed = 0
        cloud.particlesInheritTransform = true
        cloud.mainEmitter.birthRate = 135
        cloud.mainEmitter.lifeSpan = 0.85
        cloud.mainEmitter.size = 0.0035
        cloud.mainEmitter.sizeVariation = 0.001
        cloud.mainEmitter.attractionStrength = 0.12
        cloud.mainEmitter.vortexDirection = [0, 0.4, 1]
        cloud.mainEmitter.vortexStrength = 0.05
        cloud.mainEmitter.blendMode = .additive
        cloud.mainEmitter.opacityCurve = .gradualFadeInOut
        cloud.mainEmitter.color = .evolving(start: .single(.systemIndigo), end: .single(.cyan))
        return cloud
    }
}

extension VoiceEffect {
    var cue: String {
        switch self {
        case .orb: "terminal-voice-submit"
        case .comet: "voice-comet"
        case .fireflies: "voice-fireflies"
        case .harp: "voice-harp"
        }
    }

    var symbol: String {
        switch self {
        case .orb: "circle.circle.fill"
        case .comet: "sparkles"
        case .fireflies: "fireworks"
        case .harp: "waveform"
        }
    }

    var tint: Color {
        switch self {
        case .orb: .cyan
        case .comet: Color(red: 0.94, green: 0.53, blue: 1)
        case .fireflies: Color(red: 1, green: 0.78, blue: 0.34)
        case .harp: Color(red: 0.83, green: 0.78, blue: 1)
        }
    }

    var instruction: String {
        switch self {
        case .orb: "Hold still and watch the light breathe with each word."
        case .comet: "Draw a loop, then release to reel in the ribbon."
        case .fireflies: "Sweep sideways, then pause to let the swarm catch up."
        case .harp: "Move your hand to bend three strings. Speak to send pulses along them."
        }
    }
}

/// Retain the input that began on the button even if the wrist moves before
/// release. A cancelled event never selects anything. Only log control names
/// and phases, never a pose, pointer location, hand identity or gaze.
struct WristPressStyle<S: InsettableShape>: PrimitiveButtonStyle {
    let shape: S
    let control: String

    func makeBody(configuration: Configuration) -> some View {
        Press(configuration: configuration, shape: shape, control: control)
    }

    private struct Press: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let shape: S
        let control: String
        @Environment(\.isEnabled) private var enabled
        @State private var owner: SpatialEventCollection.Event.ID?
        @GestureState private var tracking = false

        var body: some View {
            configuration.label
                .contentShape([.interaction, .hoverEffect], shape)
                .overlay { shape.fill(.white.opacity(owner == nil ? 0 : 0.20)).allowsHitTesting(false) }
                .hoverEffect(.highlight)
                .gesture(SpatialEventGesture()
                    .updating($tracking) { _, state, _ in state = true }
                    .onChanged { events in
                        if owner == nil, let event = events.first(where: { $0.phase == .active }) {
                            owner = event.id
                            AppLog("wrist").info("press.began", ["control": control,
                                "input": event.kind == .indirectPinch ? "indirect" : "other"])
                        }
                        finish(events)
                    }
                    .onEnded { events in
                        finish(events)
                        cancel()
                    })
                .onChange(of: tracking) { _, active in if !active { cancel() } }
                .onDisappear { cancel() }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { if enabled { configuration.trigger() } }
        }

        private func finish(_ events: SpatialEventCollection) {
            guard let owner, let event = events.first(where: { $0.id == owner }) else { return }
            switch event.phase {
            case .ended:
                self.owner = nil
                if enabled {
                    AppLog("wrist").info("press.activated", ["control": control])
                    configuration.trigger()
                }
            case .cancelled: cancel()
            default: break
            }
        }

        private func cancel() {
            guard owner != nil else { return }
            self.owner = nil
            AppLog("wrist").info("press.cancelled", ["control": control])
        }
    }
}

struct VoiceWristPicker: View {
    let space: VoiceMagicSpace
    @Binding var presented: Bool
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label("Voice Magic", systemImage: "waveform").font(.headline)
                Spacer()
                Button("Done") { presented = false }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(.horizontal, 12)
            VoiceDial(title: "Effect", value: space.effect, symbol: space.effect.symbol,
                      tint: space.effect.tint, select: space.select)
            Divider().padding(.horizontal, 18)
            VoiceDial(title: "Particles", value: space.particles.renderer, symbol: space.particles.renderer.symbol,
                      tint: .white) { space.particles.renderer = $0 }
        }
        .padding(12)
        .frame(width: 430)
        .background(LinearGradient(colors: [space.effect.tint.opacity(0.13), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: AppCorners.panel)
        .glassBackgroundEffect(in: AppCorners.panel)
    }
}

private extension VoiceRenderer {
    var symbol: String {
        switch self {
        case .classic: "circle.dotted"
        case .flow: "wind"
        case .filaments: "scribble.variable"
        case .plasma: "sun.max.fill"
        case .aurora: "water.waves"
        case .ink: "drop.fill"
        }
    }
}

private struct VoiceDial<Option: CaseIterable & RawRepresentable & Hashable>: View where Option.RawValue == String {
    let title: String
    let value: Option
    let symbol: String
    let tint: Color
    let select: (Option) -> Void
    @State private var forward = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let options = Array(Option.allCases)
        let index = options.firstIndex(of: value) ?? 0
        HStack(spacing: 10) {
            arrow(-1, options, index)
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold)).foregroundStyle(tint)
                    .frame(width: 48, height: 48)
                    .background(tint.opacity(0.12), in: Circle())
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        HStack(spacing: 3) {
                            ForEach(options.indices, id: \.self) { i in
                                Capsule().fill(i == index ? tint : .white.opacity(0.25))
                                    .frame(width: i == index ? 11 : 4, height: 4)
                            }
                        }
                    }
                    Text(value.rawValue).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.72)
                        .id(value)
                        .transition(reduceMotion ? .opacity : .push(from: forward ? .bottom : .top))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .clipped()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value.rawValue)
            arrow(1, options, index)
        }
        .frame(height: 76)
    }

    private func arrow(_ step: Int, _ options: [Option], _ index: Int) -> some View {
        let next = options[(index + step + options.count) % options.count]
        return Button {
            forward = step > 0
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) { select(next) }
        } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .font(.headline.bold()).frame(width: 72, height: 72)
                .background(.white.opacity(0.09), in: Circle())
                .contentShape([.interaction, .hoverEffect], Circle())
        }
        .buttonStyle(WristPressStyle(shape: Circle(), control: title + (step < 0 ? ".previous" : ".next")))
        .accessibilityLabel("\(step < 0 ? "Previous" : "Next") \(title), \(next.rawValue)")
    }
}
