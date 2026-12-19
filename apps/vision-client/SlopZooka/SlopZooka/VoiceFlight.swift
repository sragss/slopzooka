import Foundation
import simd

enum VoiceEffect: String, CaseIterable, Sendable {
    case orb = "Orb"
    case comet = "Comet"
    case fireflies = "Fireflies"
    case harp = "Waveform"

    static func restored(_ value: String?) -> Self {
        if value == "Harp" { return .harp }
        return value.flatMap(Self.init(rawValue:)) ?? .orb
    }
}

/// A snapshot of the same pinch and delivery across the renderers.
/// Coordinates are in immersive-space meters. Progress is zero during a hold.
struct VoiceEffectFrame {
    var position: SIMD3<Float>
    let destination: SIMD3<Float>
    let right: SIMD3<Float>
    let time: TimeInterval
    let energy: Float
    let progress: Float
    let held: Bool
    // The marker's local +Z is the front of the terminal, even after a resize or tilt.
    var windowNormal: SIMD3<Float> = [0, 0, 1]
    var plasmaBasis = matrix_identity_float3x3
    var plasmaDistance: Float?
    var handRotation = matrix_identity_float3x3
    var plasmaRotation = matrix_identity_float3x3
    static func eclipseSpin(_ time: Float) -> simd_float3x3 {
        let axis = simd_normalize(SIMD3<Float>(-0.36, 0.85, 0.31))
        return simd_float3x3(simd_quatf(angle: -0.27 * time, axis: axis))
    }
    var plasmaInspection: Float?
    var plasmaScale: Float = 1
    var plasmaTime: Float = 0
    var plasmaPower: Float = 0
    var plasmaWaves = SIMD3<Float>.zero
    // Each column holds normalized age, strength, azimuth and latitude in object space.
    var plasmaFlares = simd_float4x4(diagonal: .zero)
    var plasmaDrift = SIMD3<Float>.zero
    var solarPull: Float = 0
    var solarCoast = false
    /// Travel inherited from the flick in room space, before the terminal pulls it in.
    var solarMomentum = SIMD3<Float>.zero
    var solarThrow: Float { simd_smoothstep(0, 0.085, simd_length(solarMomentum)) }
    // Deflect only across the chord. This keeps its axial coordinate invertible
    // for the gas shader, including when the observer looks down the stream.
    var solarBow: SIMD3<Float> {
        let chord = destination - position
        let length = simd_length(chord)
        guard length > 0.001 else { return .zero }
        let axis = chord / length
        let side = solarMomentum - axis * simd_dot(axis, solarMomentum)
        let decay = 1 - solarPull
        let scale = min(0.77 * decay * sqrt(decay), 0.37 * length / max(0.001, simd_length(side)))
        let bow = side * scale
        // The quadratic control point sits two bow lengths from the midpoint.
        // Keep it on the viewer side too, without changing the bend's direction.
        let inward = -simd_dot(bow, windowNormal)
        guard inward > 0 else { return bow }
        let depth = max(0, simd_dot(position - destination, windowNormal))
        return bow * min(1, depth / (4 * inward))
    }
    // Keep the visible gas in front of the pane, letting its center approach
    // the mouth as the core shrinks. A live pinch always owns its actual pose.
    mutating func clearWindow() {
        guard !held else { return }
        let depth = simd_dot(position - destination, windowNormal)
        let minimum = max(0, plasmaRadius - 0.020)
        position += windowNormal * max(0, minimum - depth)
    }

    var solarTangent: SIMD3<Float> { destination - position + 4 * solarBow }

    /// Follow the last bright material into the mouth as the core empties.
    var solarOutflow: SIMD3<Float> {
        let u = simd_smoothstep(0.62, 0.89, solarPull)
        return (destination - position) * u + solarBow * (4 * u * (1 - u))
    }
    // Visible age, ignition progress, gathering volume scale, core scale inside it.
    var solarBirth: SIMD4<Float> = [0, 1, 1, 1]
    // Direction from the core to the pinch in room space, and tensile strain.
    var solarStretch = SIMD4<Float>.zero
    var solarAxis: SIMD3<Float> { [solarStretch.x, solarStretch.y, solarStretch.z] }
    var solarTrail: SolarTrail? = nil
    var eclipseGrip: EclipseGrip?
    var solarRadius: Float { (0.059 + 0.009 * plasmaPower) * plasmaScale * solarBirth.z }
    var plasmaRadius: Float {
        let radius = solarRadius
        if solarPull > 0 {
            // The field depletes inside its volume before the last core contracts.
            return radius * (1 - 0.94 * simd_smoothstep(0.72, 1, solarPull))
        }
        let arrival = progress * progress * progress * progress
        return radius * (1 - 0.92 * arrival)
    }
}

/// A single hand sample in immersive meters. Keep the light on the hand
/// even while the spring carries the star a little past the pinch.
struct EclipseGrip {
    struct Finger {
        let tip: SIMD3<Float>
        let joint: SIMD3<Float>
        let base: SIMD3<Float>

        var tracked: Bool {
            let a = joint - tip, b = base - joint
            let l = simd_length(a), m = simd_length(b)
            return (0.009...0.055).contains(l) && (0.009...0.07).contains(m)
                && simd_dot(a, b) > -0.55 * l * m
        }
    }

    let thumb: Finger
    let index: Finger

    func parameters(_ frame: VoiceEffectFrame) -> [SIMD4<Float>]? {
        guard frame.held, thumb.tracked, index.tracked,
              simd_distance(thumb.tip, index.tip) < 0.10,
              simd_distance((thumb.tip + index.tip) * 0.5, frame.position) < 0.12 else { return nil }
        // Reuse the exact syllable onsets driving the flares. A fast attack
        // and a longer tail leave a little warmth between adjacent words.
        var pulse: Float = 0
        for i in 0..<3 {
            let age = frame.plasmaWaves[i]
            pulse = max(pulse, simd_smoothstep(0, 0.06, age) * exp(-6 * max(0, age - 0.06)))
        }
        let gain = frame.solarBirth.z * frame.solarBirth.w
        let eye = frame.plasmaBasis.transpose
        func local(_ point: SIMD3<Float>, _ radius: Float = 0) -> SIMD4<Float> {
            SIMD4(eye * (point - frame.position), radius)
        }
        // Estimate pad width from distal bone length, allowing a thin margin
        // for alignment with the system's depth-composited hands.
        let size = min(1.16, max(0.84, (simd_distance(thumb.tip, thumb.joint)
                                       + simd_distance(index.tip, index.joint)) / 0.048))
        return [
            [max(0.16, frame.plasmaDistance ?? 0.45), frame.plasmaPower, pulse, gain],
            local(thumb.tip, 0.011 * size), local(thumb.joint), local(thumb.base),
            local(index.tip, 0.0095 * size), local(index.joint), local(index.base)
        ]
    }
}

/// One contact per visible transfer. The same deadline drives the gas and
/// the surface, so a late frame or a resize never restarts the ripple.
struct SolarImpact: Equatable {
    let target: String
    let deadline: Date
    let look: SolarLook
    let eclipsePalette: EclipsePalette

    init?(target: String, deadline: Date?, pull: Float, transferring: Bool,
          look: SolarLook = .classic, eclipsePalette: EclipsePalette = .gold) {
        guard transferring, let deadline, pull >= 0.44, pull < 1 else { return nil }
        self.target = target
        self.deadline = deadline
        self.look = look
        self.eclipsePalette = eclipsePalette
    }

    func pull(at time: Date, duration: TimeInterval) -> Float {
        min(1, max(0, Float(1 - deadline.timeIntervalSince(time) / duration)))
    }
}

/// A little mass on the end of the pinch. Only move the rendered center.
/// VoiceFlight keeps the actual pinch for release, tracking loss and recall.
struct SolarInertia {
    private var last: (position: SIMD3<Float>, time: TimeInterval)?
    private var lag = SIMD3<Float>.zero
    private var velocity = SIMD3<Float>.zero
    private var shear = SIMD3<Float>.zero

    mutating func advance(_ frame: inout VoiceEffectFrame) {
        frame.solarStretch = .zero
        let pinch = frame.position
        let pull = frame.solarPull
        let formed = simd_smoothstep(0.08, 0.65, frame.solarBirth.z * frame.solarBirth.w)
        let weight = formed * (1 - simd_smoothstep(0, 0.05, pull))
        // The full core now moves. Avoid also displacing its interior twice.
        frame.plasmaDrift *= 1 - weight
        guard frame.plasmaInspection == nil, pinch.x.isFinite, pinch.y.isFinite, pinch.z.isFinite,
              pull < 0.05, !(frame.held && pull > 0) else {
            self = SolarInertia()
            return
        }
        let dt = Float(frame.time - (last?.time ?? frame.time))
        let delta = pinch - (last?.position ?? pinch)
        last = (pinch, frame.time)
        guard dt > 0, dt <= 0.15, simd_length(delta) <= max(0.05, 3 * dt) else {
            lag = .zero
            velocity = .zero
            shear = .zero
            return
        }

        // Exact damped spring over one linearly moving hand sample. Subtract
        // the steady lag at this speed to solve the free oscillation. A flick
        // carries the spring with it until the terminal starts drawing it in.
        let speed = frame.held || frame.solarCoast ? delta / dt : .zero
        let decay: Float = 17, frequency: Float = 18
        let stiffness = decay * decay + frequency * frequency
        let steady = speed * (2 * decay / stiffness)
        let x = lag - steady
        let v = speed - velocity
        let envelope = exp(-decay * dt)
        let c = envelope * cos(frequency * dt)
        let s = envelope * sin(frequency * dt) / frequency
        lag = steady + x * c + (v + decay * x) * s
        velocity = speed - v * c + (decay * v + stiffness * x) * s

        // Ignore millimeter-scale tremor. Compress the spring's travel at
        // high speed so the pinch stays inside even a quiet star.
        let distance = simd_length(lag)
        let axis = lag / max(0.001, distance)
        let travel = 0.016 * distance / hypot(0.024, distance)
        let amount = weight * simd_smoothstep(0.001, 0.004, distance)
        // Most displacement belongs to the gas. Limit the dense center to 3 mm.
        frame.position -= axis * (travel * (0.003 / 0.016) * amount)

        // The thin atmosphere keeps flowing as the denser center comes
        // to rest. Filter a vector so reversing passes through zero strain.
        let flow = axis * simd_smoothstep(0.003, 0.016, travel)
        let rate: Float = simd_length_squared(flow) > simd_length_squared(shear) ? 52 : 21
        shear += (flow - shear) * (1 - exp(-rate * dt))
        let magnitude = simd_length(shear)
        if magnitude * weight > 0.005 {
            frame.solarStretch = SIMD4(shear / magnitude, min(1, magnitude * weight))
        }
    }
}

struct SolarTrail {
    /// Twenty evenly spaced offsets from the core, ordered from root to tip.
    let points: [SIMD3<Float>]
    let strength: Float
    let returning: Float
    let impact: Float
}

/// Record distance along the hand's actual path, including bends and reversals.
/// Only movement ages the history. On a pause the tip retraces the same path.
struct SolarWake {
    private struct Knot {
        let position: SIMD3<Float>
        let distance: Float
        let time: TimeInterval
    }

    private var path: [Knot] = []
    private var last: TimeInterval?
    private var moved: TimeInterval = 0
    private var released: TimeInterval?
    private var span: Float = 0
    private var remaining: Float = 0
    private var strength: Float = 0
    private var returnSignal: Float = 0
    private var heat: Float = 0
    private var points = Array(repeating: SIMD3<Float>.zero, count: 20)

    mutating func advance(_ frame: inout VoiceEffectFrame) {
        frame.solarTrail = nil
        let now = frame.time
        let dt = now - (last ?? now)
        // A throw carries the existing strands around the bend. Once the star
        // drains, keep tracing the outflow so the last strands run into the
        // terminal even after the source has faded.
        let throwing = !frame.held && frame.solarThrow > 0
        let root = throwing ? frame.solarOutflow : .zero
        let position = frame.position + root
        let recording = frame.held || frame.solarCoast || throwing
        // A recall is driven by flight, not by a sweep of the fingers.
        if frame.solarPull >= (throwing ? 1 : 0.05) || (frame.held && frame.solarPull > 0) ||
            !simd_length_squared(position).isFinite {
            path.removeAll(keepingCapacity: true)
            return
        }
        last = now
        let step = simd_distance(position, path.last?.position ?? position)
        if path.isEmpty || dt < 0 || dt > 0.15 || step > max(0.05, Float(dt) * 3) {
            path.removeAll(keepingCapacity: true)
            if recording { path.append(Knot(position: position, distance: 0, time: 0)) }
            moved = now
            released = nil
            span = 0
            remaining = 0
            strength = 0
            returnSignal = 0
            heat = 0
            return
        }

        if recording {
            released = nil
            // Anchor by distance, not instantaneous speed. Even a small tremor
            // travels far if every frame is counted at headset refresh rates.
            if step >= (throwing ? 0.003 : 0.007) {
                let previous = path.last!
                let head = Knot(position: position, distance: previous.distance + step,
                                time: previous.time + min(0.07, now - moved))
                path.append(head)
                // A resumed gesture can extend the visible tail, never restore
                // a piece already swallowed. Trim by both length and moving time.
                let cutoff = head.time - (throwing ? 0.86 : 0.45)
                let start = max(previous.distance - remaining, head.distance - 0.205)
                while path.count > 2 && (path[1].time <= cutoff || path[1].distance <= start) {
                    path.removeFirst()
                }
                let a = path[0], b = path[1]
                let fraction = Float(max(0, cutoff - a.time) / max(0.0001, b.time - a.time))
                span = head.distance - max(start, a.distance + fraction * (b.distance - a.distance))
                strength = max(strength * exp(-9 * Float(dt)), simd_smoothstep(0.014, 0.12, span))
                moved = now
            }
        } else if released == nil {
            released = now - 2 * Double(frame.solarPull)
        }

        let rest = min(1, max(0, Float(now - moved - 0.055) / 0.62))
        let finish = min(1, Float(now - (released ?? now)) / 0.095)
        let returning = rest + (1 - rest) * finish
        remaining = span * (1 - returning * returning)
        guard remaining > 0.0001, strength > 0 else {
            if returning >= 1 { strength = 0 }
            returnSignal = 0
            heat = 0
            return
        }
        // A second sweep picks up the shortened path immediately. Let its
        // twist and heat relax over a few frames instead of snapping back.
        let relax = Float(dt) / 0.15
        returnSignal = max(returning, returnSignal - relax)
        let impact = simd_smoothstep(0.68, 0.9, returning) * (1 - simd_smoothstep(0.9, 1, returning))
        heat = returnSignal > returning ? max(0, heat - relax) : strength * impact
        strength = min(strength, 1 - simd_smoothstep(0.8, 1, returning))

        // Include the short segment from the latest anchor to the live hand,
        // then walk the polyline once from the hand, spacing by arc length.
        let head = path.last!
        let extra = simd_distance(position, head.position)
        let drain = throwing ? simd_smoothstep(0.74, 1, frame.solarPull) : 0
        let length = min(0.205, span + extra) * (1 - returning * returning) * (1 - drain)
        points[0] = root
        var index = path.count - 1
        for i in 1..<points.count {
            let offset = length * Float(i) / Float(points.count - 1)
            if offset < extra {
                points[i] = root + (head.position - position) * (offset / extra)
                continue
            }
            let distance = head.distance - (offset - extra)
            while index > 1 && path[index - 1].distance > distance { index -= 1 }
            let a = path[index - 1], b = path[index]
            let t = (distance - a.distance) / (b.distance - a.distance)
            points[i] = a.position + t * (b.position - a.position) - frame.position
        }
        if !frame.held {
            let fromPane = frame.position - frame.destination
            for i in points.indices {
                let depth = simd_dot(fromPane + points[i], frame.windowNormal)
                points[i] -= frame.windowNormal * min(0, depth)
            }
        }
        let carry = throwing ? 1 + (frame.solarThrow - 1) * simd_smoothstep(0, 0.16, frame.solarPull) : 1
        frame.solarTrail = SolarTrail(points: points, strength: strength * carry, returning: returnSignal, impact: heat)
    }
}

/// A pinch starts one ember. Tracking pauses and recalls keep its original
/// timeline even if the shorter-lived plasma simulation has to restart.
struct SolarGather {
    private var pinch: TimeInterval?
    private var ignition: Float?
    private var release: Float?
    private var formed = false

    mutating func advance(_ frame: inout VoiceEffectFrame) {
        let start = pinch ?? frame.time
        if pinch == nil {
            pinch = start
            formed = !frame.held // Never introduce an ember in the middle of a flight.
        }
        let age = Float(max(0, frame.time - start))
        frame.solarBirth = [age, 1, 1, 1]
        guard !formed else { return }

        // Listen to the live meter, including soft speech already present on
        // the first frame. A rising edge would miss a sustained first vowel.
        if ignition == nil, release == nil, frame.held, frame.energy > 0.1 { ignition = age }
        let onset = ignition ?? age
        let duration = 1.08 - 0.2 * simd_smoothstep(0, 0.72, onset)
        var progress = min(1, (age - onset) / duration)
        // Finish within the first 12% of the two-second send. Latch this
        // acceleration even if the user immediately catches the star again.
        if release == nil, !frame.held { release = age - 2 * frame.solarPull }
        if let release {
            let u = min(1, (age - release) / 0.24)
            progress += (1 - progress) * u * u * (2 - u)
        }
        if progress >= 1 || frame.solarPull >= 0.12 { formed = true; return }

        let ember = 0.05 + simd_smoothstep(0, 1, age) * (0.27 + 0.015 * sin(4 * (age - 1)))
        let volume = 1 + 0.82 * (1 - simd_smoothstep(0, 1, progress))
        let overshoot = 0.045 * (1 - simd_smoothstep(0.74, 1, progress))
        let core = ember + (1 + overshoot - ember) * simd_smoothstep(0, 0.8, progress)
        frame.solarBirth = [age, progress, volume, core / volume]
    }
}

/// Each arc keeps its slot for its entire flight. Four launches at least
/// 360 ms apart leave room for the first arc to expire before reusing it.
private struct PlasmaFlares {
    private var launches = SIMD4<Double>(repeating: -.infinity)
    private var arcs = simd_float4x4(diagonal: .zero)
    private var next = 0
    private var azimuth: Float = 0.65
    private var quietArmed = true
    private var strongSince: TimeInterval?

    mutating func advance(_ frame: inout VoiceEffectFrame, onset: Bool, attack: Float) {
        let time = frame.time
        let gap = time - launches[(next + 3) % 4]
        let voiced = frame.held && frame.energy > 0.1
        // Catch softer attacks below the wave threshold. A sustained vowel
        // gets a slower accent only while the live meter stays strong.
        if attack < 0.018 { quietArmed = true }
        let whisper = voiced && quietArmed && attack > 0.038 && frame.energy < 0.34
        if onset || whisper { quietArmed = false }
        strongSince = voiced && frame.energy >= 0.55 ? (strongSince ?? time) : nil
        let accent = gap >= 1.1 && time - (strongSince ?? time) >= 0.12
        if voiced && gap >= 0.36 && (onset || whisper || accent) {
            launches[next] = time
            arcs[next] = SIMD4(0, 0, azimuth, 0.28 * sin(2 * azimuth))
            azimuth = (azimuth + 2.4).truncatingRemainder(dividingBy: 2 * .pi)
            next = (next + 1) % 4
        }

        for i in 0..<4 {
            let elapsed = time - launches[i]
            let age = Float(elapsed / 1.44)
            guard age < 1 else { arcs[i] = .zero; continue }
            arcs[i].x = age
            if voiced && elapsed < 0.12 {
                arcs[i].y = max(arcs[i].y, sqrt(min(1, frame.energy)))
            }
        }
        frame.plasmaFlares = arcs
    }
}

/// Advance the gas and its corona together. A tracking pause starts a fresh
/// hold, while the lab can stop time and inspect the same frozen structure.
struct PlasmaClock {
    private var last: TimeInterval?
    private var phase: Float = 0
    private var power: Float = 0
    private var baseline: Float = 0
    private var armed = true
    private var onsets = SIMD3<Double>(repeating: -.infinity)
    private var flares = PlasmaFlares()
    private var trailingPosition = SIMD3<Float>.zero

    mutating func advance(_ frame: inout VoiceEffectFrame) {
        let elapsed = Float(frame.time - (last ?? frame.time))
        if last == nil || elapsed > 0.2 || elapsed < 0 {
            self = PlasmaClock()
            power = frame.energy
            baseline = power
            trailingPosition = frame.position
        }
        let dt = last == nil ? 0 : min(0.1, max(0, elapsed))
        last = frame.time
        frame.plasmaWaves = .zero
        frame.plasmaDrift = .zero
        power += (frame.energy - power) * (1 - exp(-14 * dt))
        if let inspection = frame.plasmaInspection {
            // Ease into the fixed exposure before freezing for the turn.
            phase = inspection
            let blend = min(1, max(0, (inspection - 3.5) * 2))
            power = power * (1 - blend) + 0.6 * blend
            baseline = power
            onsets = SIMD3(repeating: -.infinity)
            flares = PlasmaFlares()
            frame.plasmaFlares = simd_float4x4(diagonal: .zero)
            trailingPosition = frame.position
        } else {
            // Integrate speed. Changing the meter must never rewind the field.
            phase += dt * (0.88 + 0.64 * power + 1.25 * frame.progress)
            baseline += (power - baseline) * (1 - exp(-3.5 * dt))
            let attack = power - baseline
            if attack < 0.035 { armed = true }
            let onset = frame.held && armed && attack > 0.105 && frame.time - onsets.x > 0.28
            if onset {
                onsets = [frame.time, onsets.x, onsets.y]
                armed = false
            }
            flares.advance(&frame, onset: onset, attack: attack)
            // Keep only onset times. Successive syllables can cross the orb
            // together, long after the live level has dropped to silence.
            for i in 0..<3 {
                let age = (frame.time - onsets[i]) / 0.82
                frame.plasmaWaves[i] = age >= 0 && age < 1 ? Float(age) : 0
            }

            // The center stays pinned. The fluid inside lags a quick flick,
            // then catches up with a frame-rate independent decay.
            trailingPosition += (frame.position - trailingPosition) * (1 - exp(-12 * dt))
            let lag = (frame.position - trailingPosition) / 0.06
            frame.plasmaDrift = lag * (0.26 / sqrt(1 + simd_length_squared(lag)))
        }
        frame.plasmaTime = phase
        frame.plasmaPower = power
    }
}

/// Each tile is a physical slab through the orb. Plasma uses a denser grid at
/// the center. Texture coordinates stay evenly spaced across those smaller cells.
enum PlasmaAtlas: CaseIterable {
    case standard, stellar, transfer

    private var tile: (width: Int, height: Int) {
        switch self {
        case .standard: (192, 192)
        case .stellar: (256, 256)
        case .transfer: (160, 320)
        }
    }
    var columns: Int { 8 }
    var rows: Int { self == .stellar ? 6 : 4 }
    var count: Int { columns * rows }
    var width: Int { tile.width * columns }
    var height: Int { tile.height * rows }
    var divisions: Int { self == .stellar ? 8 : 1 }
    var verticesPerSlice: Int { (divisions + 1) * (divisions + 1) }

    // Match stellarPosition in VoicePlasma.metal. Half the texels span the
    // central 35% of the diameter, with gentler sampling toward the edge.
    private static let knots: [Float] = [-1, -0.62, -0.35, -0.16, 0, 0.16, 0.35, 0.62, 1]

    func vertex(slice: Int, x: Int, y: Int) -> (position: SIMD3<Float>, uv: SIMD2<Float>) {
        let z = (Float(slice) + 0.5) / Float(count) - 0.5
        let xy: SIMD2<Float>
        let sample: SIMD2<Float>
        switch self {
        case .standard:
            let nearest = max(0, abs(z) - 0.5 / Float(count))
            let radius = min(0.5, sqrt(0.25 - nearest * nearest) + 2 / Float(tile.width))
            xy = [x == 0 ? -radius : radius, y == 0 ? -radius : radius]
            sample = xy + 0.5
        case .transfer:
            // A path can cross the full tile even at the front and back.
            sample = [Float(x), Float(y)]
            xy = sample - 0.5
        case .stellar:
            xy = SIMD2(Self.knots[x], Self.knots[y]) * 0.5
            sample = SIMD2(Float(x), Float(y)) / Float(divisions)
        }
        let origin = SIMD2<Float>(Float(slice % columns), Float(slice / columns))
        let uv = (origin + sample) / SIMD2<Float>(Float(columns), Float(rows))
        // RealityKit UVs start at the bottom. Flip the entire atlas to keep
        // the Metal row ordering as well as the local Y direction.
        return (SIMD3(xy, z), [uv.x, 1 - uv.y])
    }

    /// Cull empty cells of the stellar sphere. Draw all layers from far to near.
    var indices: [UInt16] {
        var result = [UInt16]()
        let side = divisions + 1
        for slice in 0..<count {
            for y in 0..<divisions {
                for x in 0..<divisions {
                    if self == .stellar {
                        let dx = min(abs(Self.knots[x]), abs(Self.knots[x + 1]))
                        let dy = min(abs(Self.knots[y]), abs(Self.knots[y + 1]))
                        let dz = Float(max(0, abs(2 * slice + 1 - count) - 1)) / Float(count)
                        if dx*dx + dy*dy + dz*dz >= 1 { continue }
                    }
                    let base = slice * verticesPerSlice + y * side + x
                    for offset in [0, 1, side, side, 1, side + 1] {
                        result.append(UInt16(base + offset))
                    }
                }
            }
        }
        return result
    }
}

/// The sampling planes follow the observer, independently of the gas.
/// Transporting the previous right vector avoids a pole flip above the hand.
struct PlasmaViewpoint {
    private(set) var basis = matrix_identity_float3x3
    private(set) var distance: Float?

    mutating func face(_ toViewer: SIMD3<Float>?) {
        guard let toViewer else { return }
        let distanceSquared = simd_length_squared(toViewer)
        guard distanceSquared.isFinite, distanceSquared > 0.0001 else { return }
        distance = sqrt(distanceSquared)
        let front = simd_normalize(toViewer)
        var up = simd_cross(front, basis.columns.0)
        if simd_length_squared(up) < 0.0001 {
            up = simd_cross(front, basis.columns.1)
        }
        up = simd_normalize(up)
        basis = float3x3(columns: (simd_cross(up, front), up, front))
    }
}

/// All distances are in immersive-space meters. Only the voice controller can
/// start the countdown. Tracking loss must never be interpreted as release.
struct VoiceFlight {
    private(set) var position: SIMD3<Float>?
    private(set) var solarPull: Float = 0
    private(set) var solarCoast = false
    private(set) var solarMomentum = SIMD3<Float>.zero
    private var velocity = SIMD3<Float>.zero
    private var launch: (time: TimeInterval, reach: SIMD3<Float>, duration: Float, strength: Float)?
    private var recallUntil: TimeInterval = 0
    private var resumeSampling: TimeInterval = 0
    private var rewind: (time: TimeInterval, pull: Float, momentum: SIMD3<Float>)?
    private var origin: SIMD3<Float>?
    private var lastTime: TimeInterval?
    private var lastSeen: TimeInterval?
    private var lastPinch: SIMD3<Float>?

    mutating func follow(_ pinch: SIMD3<Float>?, at time: TimeInterval) {
        if origin != nil {
            recallUntil = time + 0.2
            resumeSampling = recallUntil
        }
        origin = nil
        launch = nil
        solarCoast = false
        guard let pinch else {
            // A display tick can fall between two hand samples. Keep the
            // last measurement until it ages out, including on lift.
            if time - (lastSeen ?? 0) > 0.15 { self = VoiceFlight() }
            return
        }
        if let rewind {
            let remaining = 1 - simd_smoothstep(0, 0.2, Float(time - rewind.time))
            solarPull = rewind.pull * remaining
            solarMomentum = rewind.pull > 0 ? rewind.momentum * remaining : .zero
            if solarPull == 0 { self.rewind = nil }
        }
        let dt = max(0, time - (lastTime ?? time))
        if let position, dt < 0.2 {
            // Filter small joint noise at rest. During deliberate motion, follow
            // the new pose within one display tick. Only recall needs a long chase.
            let error = simd_distance(position, pinch)
            let moving = simd_smoothstep(0.001, 0.009, error)
            let rate: Float = time < recallUntil ? (error > 0.12 ? 16 : 44) : 58 + 180 * moving
            let follow = time < recallUntil ? 1 - exp(-rate * Float(dt)) : 1 - (1 - moving) * exp(-rate * Float(dt))
            let next = simd_mix(position, pinch, SIMD3(repeating: follow))
            self.position = next
            // Measure a short run of consistent motion. A reacquired joint
            // or the automatic flight back to a re-grab is not a throw.
            if error >= 0.12 ||
               simd_distance(pinch, lastPinch ?? pinch) > max(0.05, 3 * Float(dt)) {
                resumeSampling = max(resumeSampling, time + 0.12)
            }
            if time >= resumeSampling, dt > 0, dt < 0.12 {
                velocity += ((next - position) / Float(dt) - velocity) * (1 - exp(-34 * Float(dt)))
            } else {
                velocity = .zero
            }
        } else {
            position = pinch
            velocity = .zero
        }
        lastTime = time
        lastSeen = time
        lastPinch = pinch
    }

    mutating func fly(to target: SIMD3<Float>, progress: Float, at time: TimeInterval, solar: Bool = false) {
        if origin == nil {
            origin = position
            if solar, let position, let lastSeen, time - lastSeen < 0.12 {
                let speed = simd_length(velocity)
                let strength = simd_smoothstep(0.13, 0.48, speed)
                let reach = min(0.18, 0.17 * speed, 0.47 * simd_distance(position, target))
                if strength > 0, reach > 0.001 {
                    launch = (lastSeen, velocity * (reach / speed), reach / min(speed, 1.5), strength)
                }
            }
        }
        guard let origin else { return }
        let t = min(1, max(0, progress))
        solarPull = solar ? t : 0
        solarMomentum = .zero
        // Let the stream lead. Blend a late acceleration with a softer arrival
        // while keeping the core clear of the marker until the last frames.
        var eased = solar ? 0.5 * (t * t * t * t + simd_smoothstep(0, 1, t * t * t)) : t * (0.55 + 0.45 * t)
        var drift = SIMD3<Float>.zero
        if solar, let launch {
            // Use time since lift for the tangent even while speech is
            // finalizing. Only the send deadline can complete the approach.
            let age = Float(max(0, time - launch.time))
            let run = age / hypot(age, launch.duration)
            let bend = max(0, age - 0.055)
            let gravity = 0.22 * bend * bend / (bend * bend + 0.25)
            let approach = gravity + (1 - gravity) * t * t * (2 - t)
            eased += launch.strength * (approach - eased)
            // Carry lateral speed into the turn. The escaping gas bends
            // farther out along this same direction while the core falls.
            solarMomentum = launch.reach * launch.strength
            drift = solarMomentum * min(1, run * (1 - eased) * (1 + 1.5 * eased))
            let capture = simd_smoothstep(0.17, 0.48, max(age, 2 * t))
            solarPull *= 1 - launch.strength * (1 - capture)
        }
        solarCoast = launch != nil && solarPull == 0 && solar
        rewind = solar ? (time, solarPull, solarMomentum) : nil
        let distance = simd_distance(origin, target)
        let height = solar ? min(0.024, distance * 0.06) : min(0.14, distance * 0.2)
        let arc = SIMD3<Float>(0, 4 * height * eased * (1 - eased), 0)
        position = solar && t == 1 ? target : origin + drift + (target - origin) * eased + arc
        lastTime = time
    }
}

/// Each renderer receives the same gesture, speech envelope and send deadline.
enum VoiceRenderer: String, CaseIterable, Sendable {
    case classic = "Classic"
    case flow = "Flow"
    case filaments = "Filaments"
    case plasma = "Plasma"
    case aurora = "Aurora"
    case ink = "Ink"

    // Order matches the style selector in slzVoicePlasma.
    static let volumes: [Self] = [.plasma, .aurora, .ink]
}

enum PlasmaShape: String, CaseIterable, Sendable {
    case star = "Star"
    case vortex = "Vortex"
    case bloom = "Bloom"
}

enum PlasmaPalette: String, CaseIterable, Sendable {
    case automatic = "Automatic"
    case solar = "Solar"
    case glacier = "Glacier"
    case orchid = "Orchid"
    case jade = "Jade"
}

enum SolarLook: String, CaseIterable, Sendable {
    case classic = "Classic"
    case photosphere = "Photosphere"
    case eclipse = "Eclipse"
    case magnetar = "Magnetar"

    // Keep the shader selection independent of menu order.
    var shaderIndex: Float {
        switch self {
        case .classic: 0
        case .photosphere: 1
        case .eclipse: 2
        case .magnetar: 3
        }
    }
}

/// The shader shades the gas in linear light. These sRGB colors drive the
/// small pool lights, the terminal receipt and the translucent fingertip ramp.
enum EclipsePalette: String, CaseIterable, Sendable {
    case gold = "Gold"
    case tide = "Tide"
    case bloodMoon = "Blood Moon"
    case opal = "Opal"

    var shaderIndex: Float {
        switch self {
        case .gold: 0
        case .tide: 1
        case .bloodMoon: 2
        case .opal: 3
        }
    }

    var colors: (shadow: SIMD3<Float>, rim: SIMD3<Float>, glow: SIMD3<Float>) {
        switch self {
        case .gold: ([255, 86, 38], [255, 191, 97], [255, 240, 196])
        case .tide: ([38, 108, 255], [49, 239, 216], [189, 255, 242])
        case .bloodMoon: ([239, 20, 65], [255, 100, 42], [255, 212, 155])
        case .opal: ([117, 65, 255], [236, 136, 255], [194, 248, 255])
        }
    }

    var fingertipRamp: [UInt8] {
        let (shadow, rim, _) = colors
        var bytes = [UInt8]()
        bytes.reserveCapacity(256 * 4)
        for i in 0..<256 {
            let heat = Float(i) / 255
            let rgb = shadow + (rim - shadow) * heat
            bytes += [UInt8(rgb.x), UInt8(rgb.y), UInt8(rgb.z), UInt8(112 * heat)]
        }
        return bytes
    }
}

/// One value per hold. Rehearsals can preview a copy without changing saved choices.
struct VoiceParticleSettings: Equatable, Sendable {
    var renderer: VoiceRenderer = .flow
    var shape: PlasmaShape = .star
    var palette: PlasmaPalette = .automatic
    var solarLook: SolarLook = .classic
    var eclipsePalette: EclipsePalette = .gold
    var isSolarStar: Bool { renderer == .plasma && shape == .star && palette == .solar }
    var activeSolarLook: SolarLook? { isSolarStar ? solarLook : nil }

    private static let rendererKey = "immersiveVoiceRenderer"
    private static let shapeKey = "immersiveVoicePlasmaShape"
    private static let paletteKey = "immersiveVoicePlasmaPalette"
    private static let solarLookKey = "immersiveVoiceSolarLook"
    private static let eclipsePaletteKey = "immersiveVoiceEclipsePalette"

    static func restored(from defaults: UserDefaults, isDev: Bool = false) -> Self {
        // Only offer Opal on a fresh Dev install. Older installs may have saved just the renderer.
        if isDev, [rendererKey, shapeKey, paletteKey, solarLookKey, eclipsePaletteKey]
            .allSatisfy({ defaults.object(forKey: $0) == nil }) {
            return Self(renderer: .plasma, palette: .solar, solarLook: .eclipse, eclipsePalette: .opal)
        }
        return Self(
            renderer: defaults.string(forKey: rendererKey).flatMap(VoiceRenderer.init(rawValue:)) ?? .flow,
            shape: defaults.string(forKey: shapeKey).flatMap(PlasmaShape.init(rawValue:)) ?? .star,
            palette: defaults.string(forKey: paletteKey).flatMap(PlasmaPalette.init(rawValue:)) ?? .automatic,
            solarLook: defaults.string(forKey: solarLookKey).flatMap(SolarLook.init(rawValue:)) ?? .classic,
            eclipsePalette: defaults.string(forKey: eclipsePaletteKey).flatMap(EclipsePalette.init(rawValue:)) ?? .gold
        )
    }

    func save(to defaults: UserDefaults) {
        defaults.set(renderer.rawValue, forKey: Self.rendererKey)
        defaults.set(shape.rawValue, forKey: Self.shapeKey)
        defaults.set(palette.rawValue, forKey: Self.paletteKey)
        defaults.set(solarLook.rawValue, forKey: Self.solarLookKey)
        defaults.set(eclipsePalette.rawValue, forKey: Self.eclipsePaletteKey)
    }
}

/// Cascading low-pass filters carry position and syllables along the wake.
/// Samples are in meters and meter amplitude. No audio or recognized text.
struct VoiceWake {
    private(set) var samples = Array(repeating: SIMD4<Float>.zero, count: 16)
    private var last: TimeInterval?
    private(set) var phase: Float = 0

    mutating func reset() {
        last = nil
        phase = 0
        for i in samples.indices { samples[i] = .zero }
    }

    mutating func advance(_ frame: VoiceEffectFrame) {
        let now = SIMD4(frame.position, min(1, max(0, frame.energy)))
        let elapsed = Float(frame.time - (last ?? frame.time))
        if last == nil || elapsed > 0.2 || elapsed < 0 {
            for i in samples.indices { samples[i] = now }
        }
        last = frame.time
        let dt = min(0.1, max(0, elapsed))
        let meter = samples[0].w + (now.w - samples[0].w) * (1 - exp(-dt * 17))
        phase += dt * (1.1 + 1.35 * meter + 1.8 * frame.progress)
        samples[0] = SIMD4(frame.position, meter)
        let lag = 0.032 / (0.032 + dt)
        for i in 1..<samples.count {
            let delta = samples[i] - samples[i - 1]
            let distance = simd_length(SIMD3(delta.x, delta.y, delta.z))
            let scale = min(lag, 0.024 / max(distance, 0.00001))
            samples[i] = samples[i - 1] + delta * SIMD4(scale, scale, scale, lag)
        }
    }
}

/// Short history of normalized mic energy, with no samples of recorded audio.
/// Distance along the beam represents time, independent of the display rate.
struct VoiceWaveHistory {
    static let count = 56
    static let duration: TimeInterval = 0.66
    private static let step = duration / Double(count - 1)
    private var history = Array(repeating: Float.zero, count: count)
    private var head = 0
    private var tick: TimeInterval?
    private var previous: TimeInterval?
    private var fraction: Float = 0
    private(set) var level: Float = 0

    static func level(_ levels: [Double]) -> Float {
        guard let peak = levels.max() else { return 0 }
        let mean = levels.reduce(0, +) / Double(levels.count)
        // Preserve the leading consonant even when it falls between display ticks.
        return min(1, max(0, Float(0.65 * peak + 0.35 * mean) - 0.055) * 1.28)
    }

    mutating func advance(at time: TimeInterval, energy: Float) {
        let dt = time - (previous ?? time)
        if dt < 0 || dt > 0.15 { self = VoiceWaveHistory() }
        let start = previous ?? time
        previous = time
        let next = max(min(1, max(0, energy)), level * exp(-Float(time - start) * 32))
        if tick == nil { history[head] = next }
        var cursor = tick ?? time
        while cursor + Self.step <= time {
            cursor += Self.step
            head = (head + 1) % Self.count
            let t = Float((cursor - start) / max(0.000001, time - start))
            history[head] = level + (next - level) * t
        }
        tick = cursor
        fraction = Float((time - cursor) / Self.step)
        level = next
    }

    func amplitude(_ index: Int) -> Float {
        if index == 0 { return level }
        let i = (head + Self.count - index) % Self.count
        return history[i] + (history[(i + 1) % Self.count] - history[i]) * fraction
    }
}

/// Pinch offsets live in the rotating hand's coordinates, never in the room.
/// Only carry them through this hold. Occlusion is common with the palm down.
struct VoiceGripEstimate {
    private var local: SIMD3<Float>?
    private var lastSeen: TimeInterval?
    private var indexOffset: SIMD3<Float>?
    private var thumbOffset: SIMD3<Float>?

    mutating func resolve(index: SIMD3<Float>?, thumb: SIMD3<Float>?,
                          indexJoint: SIMD3<Float>?, thumbJoint: SIMD3<Float>?,
                          at time: TimeInterval) -> SIMD3<Float>? {
        if let lastSeen, time - lastSeen > 0.25 { self = Self() }
        lastSeen = time
        if let index, let thumb, simd_distance(index, thumb) < 0.055 {
            let midpoint = (index + thumb) / 2
            local = midpoint
            indexOffset = indexJoint.map { midpoint - $0 }
            thumbOffset = thumbJoint.map { midpoint - $0 }
            return midpoint
        }
        if let index, let thumb, let local {
            return simd_distance(index, local) < simd_distance(thumb, local) ? index : thumb
        }
        if let tip = index ?? thumb {
            if local == nil { local = tip }
            return tip
        }
        let a = indexJoint.map { $0 + (indexOffset ?? .zero) }
        let b = thumbJoint.map { $0 + (thumbOffset ?? .zero) }
        if let a, let b { return (a + b) / 2 }
        return a ?? b ?? local
    }
}

/// A damped transverse mode shared by three strings. The endpoints stay
/// pinned. Only the interior inherits momentum and rings on a sudden stop.
struct VoiceStrings {
    private var previous: (time: Double, position: SIMD3<Float>, held: Bool)?
    private var velocity = SIMD3<Float>.zero
    private(set) var bend = SIMD3<Float>.zero
    private(set) var phase: Float = 0
    private(set) var pluck: Float = 0
    private(set) var wave = VoiceWaveHistory()

    mutating func advance(_ frame: VoiceEffectFrame) {
        let elapsed = frame.time - (previous?.time ?? frame.time)
        if elapsed > 0.15 || elapsed < 0 { self = Self() }
        wave.advance(at: frame.time, energy: frame.held ? frame.energy : 0)
        defer { previous = (frame.time, frame.position, frame.held) }
        guard let previous else { return }
        let dt = Float(elapsed)
        let delta = frame.position - previous.position
        let span = frame.destination - frame.position
        let axis = span / max(0.001, simd_length(span))
        let impulse = delta - axis * simd_dot(delta, axis)
        let x = bend - impulse * 0.83
        let decay = exp(-8 * dt)
        let c = cos(17 * dt), s = sin(17 * dt)
        let quadrature = (velocity + x * 8) / 17
        bend = (x * c + quadrature * s) * decay
        velocity = (quadrature * c - x * s) * (17 * decay) - bend * 8
        bend *= min(1, 0.068 / max(0.0001, simd_length(bend)))
        velocity *= min(1, 1.4 / max(0.0001, simd_length(velocity)))
        pluck = previous.held && !frame.held ? 1 : pluck * exp(-dt * 4.5)
        phase += dt * (0.83 + wave.level * 0.65 + pluck * 2)
    }

    func point(_ frame: VoiceEffectFrame, lane: Float, index: Int, open: Float) -> SIMD3<Float> {
        let t = Float(index) / Float(VoiceWaveHistory.count - 1)
        if index == 0 { return frame.position }
        if index == VoiceWaveHistory.count - 1 { return frame.destination }
        let envelope = sin(.pi * t) * open
        let level = wave.amplitude(index)
        let angle = 2 * Float.pi * (phase - t * 1.35 + lane * 0.28)
        let up = simd_cross(frame.windowNormal, frame.right)
        let across = lane * (0.026 + 0.014 * level) + 0.006 * cos(angle)
        let lift = -0.012 + 0.014 * lane + (0.004 + 0.020 * level + 0.024 * pluck) * sin(angle)
        let depth = 0.016 * lane * sin(angle * 0.5 + t * .pi)
        let offset = bend * (1 + 0.23 * lane) + frame.right * across + up * lift + frame.windowNormal * depth
        let p = frame.position + (frame.destination - frame.position) * t + offset * envelope
        let floor = min(0, simd_dot(frame.position - frame.destination, frame.windowNormal))
        return p + frame.windowNormal * max(0, floor - simd_dot(p - frame.destination, frame.windowNormal))
    }
}

/// Measure twist from the grip at pickup. The two pads coincide in a
/// pinch, so use the middle joints to define the plane of the fingers.
struct VoiceGripTurn {
    private var reference: simd_quatf?
    private var fingerStart: simd_quatf?
    private var local = simd_quatf(real: 1, imag: .zero)
    private var previous: TimeInterval?
    private(set) var rotation = simd_quatf(real: 1, imag: .zero)

    static func fingers(index: SIMD3<Float>, thumb: SIMD3<Float>) -> simd_quatf? {
        let forward = (index + thumb) * 0.5
        let normal = simd_cross(index - thumb, forward)
        guard simd_length(forward) > 0.025, simd_length(normal) > 0.0006 else { return nil }
        let y = simd_normalize(forward)
        let z = simd_normalize(normal)
        return simd_quatf(float3x3(columns: (simd_cross(y, z), y, z)))
    }

    mutating func update(hand: simd_quatf?, fingers: simd_quatf?, held: Bool, time: TimeInterval) {
        guard held else { reference = nil; previous = nil; return }
        guard let hand else { return }
        let dt = Float(min(0.05, max(0, time - (previous ?? time))))
        previous = time
        if reference == nil {
            local = simd_quatf(real: 1, imag: .zero)
            fingerStart = fingers
            reference = hand.inverse * rotation
        } else if let fingers {
            // A late first finger sample establishes neutral without a snap.
            if let fingerStart {
                let delta = fingers * fingerStart.inverse
                if abs(simd_dot(local.vector, delta.vector)) > 0.55 {
                    local = simd_slerp(local, delta, 1 - exp(-dt * 24))
                }
            } else {
                fingerStart = fingers
            }
        }
        guard let reference else { return }
        rotation = simd_normalize(simd_slerp(rotation, hand * local * reference, 1 - exp(-dt * 42)))
    }
}

enum Wrist: String, CaseIterable { case left, right }
enum WristPlacement: String, CaseIterable { case inner = "Inner", outer = "Outer", floating = "Float" }

/// Keep joint articulation in the native fingertip's frame. Only the native
/// anchor supplies the hand's position, even if ARKit's translation changes.
struct HandFrame {
    let indexFromHand: float4x4
    let alignedRoomFromHand: float4x4

    init(roomFromIndex: float4x4, roomFromHand: float4x4, tip: SIMD3<Float>) {
        let rotation = simd_quatf(roomFromIndex).inverse * simd_quatf(roomFromHand)
        var local = float4x4(rotation)
        local.columns.3 = SIMD4(-rotation.act(tip), 1)
        indexFromHand = local
        alignedRoomFromHand = roomFromIndex * local
    }
}

/// The wrist is a hinge. Use the forearm for reach and the knuckle line
/// for roll. Finger flexion should never pitch the buttons into the arm.
struct WristPose {
    var wrist: SIMD3<Float>
    var forearm: SIMD3<Float>
    var index: SIMD3<Float>
    var little: SIMD3<Float>
    var viewer: SIMD3<Float>

    func mount(hand: Wrist, placement: WristPlacement, visible: Bool) -> simd_float4x4? {
        let sight = viewer - wrist
        let distance = simd_length(sight)
        guard distance > 0.19, distance < 1.1, sight.y < (visible ? 0.58 : 0.50),
              simd_distance(wrist, forearm) > 0.025 else { return nil }
        let axis = simd_normalize(wrist - forearm)
        let across = hand == .left ? index - little : little - index
        let cross = simd_cross(across, axis)
        guard simd_length(cross) > 0.012 else { return nil }
        let outward = simd_normalize(cross) * (placement == .outer ? 1 : Float(-1))
        let view = sight / distance
        guard simd_dot(outward, view) > (visible ? 0.06 : 0.28) else { return nil }

        var center = wrist - axis * 0.056 + outward * 0.055
        if placement == .floating {
            center = wrist + SIMD3<Float>(0, 0.115, 0) + view * 0.025
        }
        // Keep labels level even when the arm crosses the body.
        let front = simd_normalize(viewer - center)
        let horizontal = simd_cross(SIMD3<Float>(0, 1, 0), front)
        guard simd_length(horizontal) > 0.15 else { return nil }
        let right = simd_normalize(horizontal)
        let up = simd_cross(front, right)
        return simd_float4x4(columns: (SIMD4(right, 0), SIMD4(up, 0), SIMD4(front, 0), SIMD4(center, 1)))
    }
}

/// Hysteresis keeps a still target still. Brief occlusions hold its last
/// position. Hide on sustained loss and reacquire directly without flying in.
struct WristFollow {
    private(set) var pose: simd_float4x4?
    private var lastSeen: TimeInterval = 0
    private var lastTime: TimeInterval = 0
    private var following = false
    private var steadyWrist: SIMD3<Float>?

    /// Smooth only the mounting offset and facing. Never filter a world
    /// translation across a window presentation or a change of tracking origin.
    mutating func mounted(_ sample: WristPose, hand: Wrist, placement: WristPlacement,
                          parentFromRoom: float4x4, parentFromHand: float4x4,
                          time: TimeInterval) -> float4x4? {
        // Reject tiny joint vibrations, especially when a second hand
        // occludes the wrist. Never carry a room-origin jump into the anchor.
        let dt = Float(max(0, time - lastTime))
        let gap = simd_distance(steadyWrist ?? sample.wrist, sample.wrist)
        let wrist: SIMD3<Float>
        if let steadyWrist, dt < 0.1, gap < 0.020 {
            let speed = 12 + 88 * simd_smoothstep(0.002, 0.015, gap)
            let residual = (steadyWrist - sample.wrist) * exp(-dt * speed)
            wrist = sample.wrist + residual * min(1, 0.005 / max(gap, 0.00001))
        } else {
            wrist = sample.wrist
        }
        steadyWrist = wrist
        var offset = sample.mount(hand: hand, placement: placement, visible: pose != nil)
        if var next = offset {
            next.columns.3 -= SIMD4(sample.wrist, 0)
            offset = next
        }
        update(offset, time: time)
        guard let pose else { return nil }
        var basis = parentFromRoom
        // Only the same local wrist point used by the skeleton supplies position.
        basis.columns.3 = parentFromHand.columns.3
        var result = basis * pose
        result.columns.3 += basis * SIMD4(wrist - sample.wrist, 0)
        return result
    }

    mutating func update(_ sample: simd_float4x4?, time: TimeInterval) {
        defer { lastTime = time }
        guard let sample else {
            if time - lastSeen > 0.16 { pose = nil; steadyWrist = nil; following = false }
            return
        }
        lastSeen = time
        guard let prior = pose, time - lastTime < 0.2 else { pose = sample; return }
        let delta = simd_distance(prior.columns.3, sample.columns.3)
        if delta > 0.18 { pose = sample; following = false; return }
        if delta > 0.011 { following = true }
        if delta < 0.002 { following = false }
        let dt = Float(max(0, time - lastTime))
        let t = 1 - exp(-dt * (16 + 8 * simd_smoothstep(0.003, 0.030, delta)))
        let a = simd_quatf(prior), b = simd_quatf(sample)
        let angle = 2 * acos(min(1, abs(simd_dot(a.vector, b.vector))))
        let turn = 1 - exp(-dt * (10 + 24 * simd_smoothstep(0.03, 0.25, angle)))
        var result = simd_float4x4(simd_slerp(a, b, turn))
        result.columns.3 = following ? prior.columns.3 + (sample.columns.3 - prior.columns.3) * t : prior.columns.3
        pose = result
    }
}
