import CoreGraphics
import Foundation
import simd

@main
struct LabModelChecks {
    static func checkWaveformAndLanding() {
        precondition(VoiceEffect.restored("Harp") == .harp && VoiceEffect.restored("Waveform") == .harp)
        precondition(VoiceWaveHistory.level([]) == 0)
        precondition(VoiceWaveHistory.level([0, 1, 0, 0, 0]) > 0.8)
        for fps in [60, 90, 120] {
            var wave = VoiceWaveHistory()
            for i in 0...fps * 2 {
                let time = Double(i) / Double(fps)
                let speaking = (0.05...0.15).contains(time)
                wave.advance(at: time, energy: speaking ? 1 : 0)
                if speaking { precondition(wave.amplitude(0) == 1) }
                if (0.41...0.45).contains(time) {
                    precondition(wave.amplitude(0) < 0.01 && wave.amplitude(28) > 0.95)
                }
                if (0.74...0.78).contains(time) { precondition(wave.amplitude(55) > 0.95) }
                if time > 1.15 { precondition((0..<VoiceWaveHistory.count).allSatisfy { wave.amplitude($0) < 0.001 }) }
            }
            wave.advance(at: 2.01, energy: 1)
            wave.advance(at: 2.4, energy: 0)
            precondition((0..<VoiceWaveHistory.count).allSatisfy { wave.amplitude($0) == 0 })
        }
        let normal = simd_normalize(SIMD3<Float>(0.45, 0.2, 0.87))
        let hand = SIMD3<Float>(0.12, 0.1, -0.4)
        var frame = VoiceEffectFrame(position: hand, destination: .zero, right: [1, 0, 0],
                                     time: 0, energy: 1, progress: 0, held: true)
        frame.windowNormal = normal
        frame.clearWindow()
        precondition(frame.position == hand)
        frame = VoiceEffectFrame(position: hand, destination: .zero, right: [1, 0, 0],
                                 time: 0, energy: 1, progress: 0, held: false)
        frame.windowNormal = normal
        frame.solarMomentum = -normal
        frame.clearWindow()
        precondition(simd_dot(frame.position, normal) >= max(0, frame.plasmaRadius - 0.020) - 0.00001)
        for i in 0...100 {
            let u = Float(i) / 100
            let point = frame.position * (1 - u) + frame.solarBow * (4 * u * (1 - u))
            precondition(simd_dot(point, normal) >= -0.00001)
        }
    }

    static func checkStringsAndGrip() {
        var grip = VoiceGripEstimate()
        let index = SIMD3<Float>(0.1, 0.023, 0.034)
        let thumb = index - SIMD3<Float>(0, 0.012, 0)
        let a = index - SIMD3<Float>(0.017, 0, 0)
        let b = thumb - SIMD3<Float>(0.023, 0, 0)
        let midpoint = (index + thumb) / 2
        precondition(grip.resolve(index: index, thumb: thumb, indexJoint: a, thumbJoint: b, at: 0) == midpoint)
        precondition(grip.resolve(index: index, thumb: nil, indexJoint: a, thumbJoint: b, at: 0.02) == index)
        let inferred = grip.resolve(index: nil, thumb: nil, indexJoint: a, thumbJoint: b, at: 0.04)!
        precondition(simd_distance(inferred, midpoint) < 0.00001)
        precondition(grip.resolve(index: nil, thumb: nil, indexJoint: nil, thumbJoint: nil, at: 0.06) == midpoint)
        precondition(grip.resolve(index: nil, thumb: nil, indexJoint: nil, thumbJoint: nil, at: 1) == nil)

        for fps in [60, 90, 120] {
            var motion = VoiceStrings()
            var swungBack = false
            for i in 0...fps {
                let time = Double(i) / Double(fps)
                let x = Float(min(time, 0.2))
                let frame = VoiceEffectFrame(position: [x, 0, 0.5], destination: .zero, right: [1, 0, 0],
                                             time: time, energy: 0.75, progress: 0, held: i < fps)
                motion.advance(frame)
                if i == fps / 5 { precondition(motion.bend.x < -0.01) }
                if time > 0.2 && motion.bend.x > 0.002 { swungBack = true }
                for lane: Float in [-1, 0, 1] {
                    precondition(motion.point(frame, lane: lane, index: 0, open: 1) == frame.position)
                    precondition(motion.point(frame, lane: lane, index: VoiceWaveHistory.count - 1, open: 1) == frame.destination)
                }
                precondition(simd_length(motion.bend) <= 0.0681)
            }
            precondition(swungBack && simd_length(motion.bend) < 0.001 && motion.pluck == 1)
        }
    }

    static func checkHandFrame() {
        var index = float4x4(simd_quatf(angle: 1.37, axis: simd_normalize([1, -2, 3])))
        index.columns.3 = [0.15, 1.2, -0.44, 1]
        var hand = float4x4(simd_quatf(angle: -0.74, axis: simd_normalize([-3, 4, 2])))
        let tip = SIMD3<Float>(0.025, 0.14, -0.012)
        let localTip = SIMD4(tip, 1)
        let frame = HandFrame(roomFromIndex: index, roomFromHand: hand, tip: tip)
        precondition(simd_distance(frame.indexFromHand * localTip, [0, 0, 0, 1]) < 0.00001)
        precondition(simd_distance(frame.alignedRoomFromHand * localTip, index.columns.3) < 0.00001)
        // Changing only the raw hand translation must not move any joint.
        hand.columns.3 = [0.0762, 1.08, -0.51, 1]
        let shifted = HandFrame(roomFromIndex: index, roomFromHand: hand, tip: tip)
        for column in 0..<4 {
            precondition(simd_distance(shifted.indexFromHand[column], frame.indexFromHand[column]) < 0.00001)
            precondition(simd_distance(shifted.alignedRoomFromHand[column], frame.alignedRoomFromHand[column]) < 0.00001)
            if column < 3 {
                precondition(simd_distance(shifted.alignedRoomFromHand[column], hand[column]) < 0.00001)
            }
        }
        let centered = HandFrame(roomFromIndex: index, roomFromHand: hand, tip: .zero)
        precondition(simd_distance(centered.alignedRoomFromHand.columns.3, index.columns.3) < 0.00001)
    }

    static func checkGripRotation() {
        let identity = simd_quatf(real: 1, imag: .zero)
        let start = simd_quatf(angle: 0.63, axis: [1, 0, 0])
        let roll = simd_quatf(angle: 1.1, axis: [0, 0, 1])
        let grip = VoiceGripTurn.fingers(index: [0.018, 0.09, 0], thumb: [-0.018, 0.09, 0])!
        precondition(VoiceGripTurn.fingers(index: .zero, thumb: .zero) == nil)
        for fps in [60, 90, 120] {
            var turn = VoiceGripTurn()
            turn.update(hand: start, fingers: grip, held: true, time: 0)
            precondition(turn.rotation.angle < 0.001)
            for i in 1...fps {
                turn.update(hand: roll * start, fingers: nil, held: true, time: Double(i) / Double(fps))
            }
            precondition(abs(simd_dot(turn.rotation.vector, roll.vector)) > 0.9999)
            let end = turn.rotation
            turn.update(hand: nil, fingers: nil, held: false, time: 1.1)
            turn.update(hand: identity, fingers: grip, held: true, time: 1.2)
            precondition(abs(simd_dot(turn.rotation.vector, end.vector)) > 0.9999)
            for i in 1...fps {
                turn.update(hand: identity, fingers: roll * grip, held: true, time: 1.2 + Double(i) / Double(fps))
            }
            precondition(abs(simd_dot(turn.rotation.vector, (roll * end).vector)) > 0.9999)
        }
    }

    static func checkWrist() {
        checkGripRotation()
        checkHandFrame()
        for hand in [Wrist.left, .right] {
            let sign: Float = hand == .left ? -1 : 1
            var pose = WristPose(wrist: [0, 0, -0.48], forearm: [0, -0.18, -0.48],
                                 index: [0.033 * sign, 0.08, -0.48], little: [-0.033 * sign, 0.08, -0.48],
                                 viewer: .zero)
            let inner = pose.mount(hand: hand, placement: .inner, visible: false)!
            precondition(inner.columns.3.y < 0 && inner.columns.3.z > pose.wrist.z)
            // Re-presenting Launcher can change room coordinates. A fixed
            // hand and panel must retain their exact anchor-local relationship.
            var mounted = WristFollow()
            var parentFromHand = matrix_identity_float4x4
            parentFromHand.columns.3 = [0.04, -0.13, 0.02, 1]
            var parentFromRoom = float4x4(simd_quatf(angle: 0.6, axis: [0, 0, 1]))
            let initial = mounted.mounted(pose, hand: hand, placement: .inner,
                                          parentFromRoom: parentFromRoom, parentFromHand: parentFromHand, time: 0)!
            var vibration = mounted
            var wobble = pose
            wobble.wrist.x += 0.002
            var noisyHand = parentFromHand
            noisyHand.columns.3 += parentFromRoom * SIMD4<Float>(0.002, 0, 0, 0)
            let damped = vibration.mounted(wobble, hand: hand, placement: .inner,
                                           parentFromRoom: parentFromRoom, parentFromHand: noisyHand, time: 0.011)!
            precondition(simd_distance(initial.columns.3, damped.columns.3) < 0.0006)
            let shift = SIMD3<Float>(0.0762 * sign, 0.02, 0.05)
            var shifted = pose
            shifted.viewer += shift
            shifted.wrist += shift
            shifted.forearm += shift
            shifted.index += shift
            shifted.little += shift
            parentFromRoom.columns.3 -= SIMD4(shift, 0)
            let after = mounted.mounted(shifted, hand: hand, placement: .inner,
                                        parentFromRoom: parentFromRoom, parentFromHand: parentFromHand, time: 0.011)!
            for column in 0..<4 { precondition(simd_distance(initial[column], after[column]) < 0.00001) }
            precondition(abs(simd_distance(initial.columns.3, parentFromHand.columns.3) - 0.07849) < 0.0001)
            precondition(pose.mount(hand: hand, placement: .outer, visible: false) == nil)
            precondition(pose.mount(hand: hand, placement: .floating, visible: false)!.columns.3.y > 0)
            pose.index.z -= 0.055
            pose.little.z -= 0.055
            let flexed = pose.mount(hand: hand, placement: .inner, visible: true)!
            precondition(simd_distance(inner.columns.3, flexed.columns.3) < 0.0001)
            pose.index.x *= -1
            pose.little.x *= -1
            precondition(pose.mount(hand: hand, placement: .outer, visible: false) != nil)
            precondition(pose.mount(hand: hand, placement: .inner, visible: true) == nil)
            pose.wrist.y = -0.68
            precondition(pose.mount(hand: hand, placement: .outer, visible: true) == nil)
            for fps in [60, 90, 120] {
                var follow = WristFollow()
                let dt = 1 / Double(fps)
                follow.update(inner, time: 0)
                var moved = inner
                moved.columns.3.x += 0.009
                follow.update(moved, time: dt)
                precondition(follow.pose!.columns.3 == inner.columns.3)
                // A 3-inch wrist movement during a button press must start
                // following immediately and settle without a jump on release.
                moved.columns.3.x = inner.columns.3.x + 0.0762 * sign
                var gap = simd_distance(inner.columns.3, moved.columns.3)
                for frame in 2...(fps / 5) {
                    follow.update(moved, time: dt * Double(frame))
                    let next = simd_distance(follow.pose!.columns.3, moved.columns.3)
                    precondition(next <= gap && (gap < 0.004 || next < gap))
                    precondition(next > gap * 0.6)
                    gap = next
                }
                precondition(gap < 0.004)
                follow.update(nil, time: 0.25)
                precondition(follow.pose != nil)
                follow.update(nil, time: 0.4)
                precondition(follow.pose == nil)
                follow.update(inner, time: 0.4 + dt)
                precondition(follow.pose!.columns.3 == inner.columns.3)
            }
        }
    }

    static func checkFlight() {
        checkWrist()
        checkStringsAndGrip()
        checkWaveformAndLanding()
        var flight = VoiceFlight()
        let pinch = SIMD3<Float>(0, 1, -0.4)
        let terminal = SIMD3<Float>(0, 1, -1.4)
        flight.follow(pinch, at: 0)
        flight.follow(nil, at: 0.05)
        precondition(flight.position == pinch)
        flight.fly(to: terminal, progress: 0.5, at: 1)
        guard let midway = flight.position else { preconditionFailure() }
        precondition(midway.y > 1 && midway.z < pinch.z && midway.z > terminal.z)
        precondition(flight.solarPull == 0 && abs(midway.z - (pinch.z - 0.3875)) < 0.00001)
        flight.follow(pinch, at: 1.016)
        guard let recalled = flight.position else { preconditionFailure() }
        precondition(recalled.z > midway.z && recalled.z < pinch.z)
        flight.fly(to: terminal, progress: 0, at: 1.02)
        precondition(flight.position == recalled)
        let moved = terminal + [0.2, 0, 0]
        flight.fly(to: moved, progress: 1.1, at: 3)
        precondition(flight.position == moved)
        flight.follow(nil, at: 4)
        flight.fly(to: terminal, progress: 1, at: 5)
        precondition(flight.position == nil)
        checkSolarImpact()
        checkEclipseOrbit()
        checkEclipseGrip()
        for fps in [60, 90] {
            checkSolarFlight(fps)
            checkSolarFlick(fps, axis: SIMD3<Float>(2, -1, 2) / 3)
            checkSolarFlick(fps, axis: [0, 0, -1])
        }
    }

    private static func checkEclipseGrip() {
        let pinch = SIMD3<Float>(0.18, 1, -0.4)
        let thumb = EclipseGrip.Finger(tip: pinch + [0, -0.008, 0], joint: pinch + [0.014, -0.028, 0.01],
                                       base: pinch + [0.045, -0.037, 0.02])
        let index = EclipseGrip.Finger(tip: pinch + [0, 0.008, 0], joint: pinch + [0.011, 0.028, -0.007],
                                       base: pinch + [0.033, 0.037, -0.014])
        let grip = EclipseGrip(thumb: thumb, index: index)
        func sample(_ held: Bool) -> VoiceEffectFrame {
            var frame = VoiceEffectFrame(position: pinch + [0.013, 0, 0], destination: .zero, right: [1, 0, 0],
                                         time: 3, energy: 0.5, progress: 0, held: held)
            frame.plasmaBasis = simd_float3x3(simd_quatf(angle: 1.1, axis: [0, 1, 0]))
            return frame
        }
        var frame = sample(true)
        let quiet = grip.parameters(frame)!
        for (i, point) in [thumb.tip, thumb.joint, thumb.base, index.tip, index.joint, index.base].enumerated() {
            let v = quiet[i + 1]
            let world = frame.position + frame.plasmaBasis * SIMD3(v.x, v.y, v.z)
            precondition(simd_distance(world, point) < 0.00001, "Finger light followed the spring off the hand")
        }
        frame.plasmaWaves = [0.06, 0, 0]
        precondition(quiet[0].z == 0 && grip.parameters(frame)![0].z > 0.99)
        frame.plasmaWaves = [0.68, 0, 0]
        precondition(grip.parameters(frame)![0].z < 0.03)
        precondition(grip.parameters(sample(false)) == nil, "Finger light continued after release")
        for invalid in [thumb.joint, thumb.tip, SIMD3<Float>(repeating: .nan)] {
            let broken = EclipseGrip.Finger(tip: thumb.tip, joint: thumb.joint, base: invalid)
            precondition(EclipseGrip(thumb: broken, index: index).parameters(frame) == nil)
        }
        frame.position.x += 0.3
        precondition(grip.parameters(frame) == nil, "Light drew a disconnected hand on recall")
    }

    private static func checkEclipseOrbit() {
        let end = MagicRehearsal.eclipseHold
        let front = SIMD3<Float>(0, 0, 1)
        let back = MagicRehearsal.eclipseCamera(at: 5.10).columns.2
        precondition(simd_distance(back, -front) < 0.001)
        precondition(simd_distance(MagicRehearsal.eclipseCamera(at: end).columns.2, front) < 0.001)
        precondition(simd_distance(MagicRehearsal.eclipseSpin(at: end).columns.2, front) > 1.5,
                     "The turning star returned with the camera")
        for rate in [60, 90, 120] {
            let step = 1 / Double(rate)
            var previous = MagicRehearsal.eclipsePoint(at: 0)
            var camera = front
            var flight = VoiceFlight()
            for tick in 0...Int(end * Double(rate)) {
                let t = Double(tick) * step
                let point = MagicRehearsal.eclipsePoint(at: t)
                let view = MagicRehearsal.eclipseCamera(at: t).columns.2
                precondition(simd_distance(view, camera) < 1.3 / Float(rate))
                precondition(point.z > 0 && simd_distance(point, previous) < 0.9 / Float(rate))
                flight.follow(point, at: t)
                previous = point
                camera = view
            }
            flight.fly(to: .zero, progress: 0, at: end + step, solar: true)
            precondition(flight.solarCoast && flight.solarMomentum.y > 0, "Eclipse lost the flick")
        }
    }

    private static func checkSolarImpact() {
        let deadline = Date(timeIntervalSinceReferenceDate: 100)
        precondition(SolarImpact(target: "A", deadline: nil, pull: 0.6, transferring: true) == nil)
        precondition(SolarImpact(target: "A", deadline: deadline, pull: 0.6, transferring: false) == nil)
        for pull: Float in [0.439, 1, 1.1] {
            precondition(SolarImpact(target: "A", deadline: deadline, pull: pull, transferring: true) == nil)
        }
        let contact = SolarImpact(target: "A", deadline: deadline, pull: 0.44, transferring: true)!
        precondition(contact.target == "A" && contact.deadline == deadline && contact.look == .classic)
        precondition(contact == SolarImpact(target: "A", deadline: deadline, pull: 0.999, transferring: true))
        for look in SolarLook.allCases {
            let impact = SolarImpact(target: "A", deadline: deadline, pull: 0.5, transferring: true, look: look)!
            precondition(impact.look == look && (impact == contact) == (look == .classic))
        }
        for color in EclipsePalette.allCases {
            let impact = SolarImpact(target: "A", deadline: deadline, pull: 0.5, transferring: true,
                                     look: .eclipse, eclipsePalette: color)!
            precondition(impact.eclipsePalette == color, "Terminal impact lost its Eclipse color")
        }
        precondition(contact.pull(at: deadline.addingTimeInterval(-3), duration: 2) == 0)
        precondition(contact.pull(at: deadline.addingTimeInterval(-0.5), duration: 2) == 0.75)
        precondition(contact.pull(at: deadline.addingTimeInterval(0.1), duration: 2) == 1)
    }

    private static func checkSolarFlight(_ fps: Int) {
        let pinch = SIMD3<Float>(0, 1, -0.4)
        let target = pinch + [0, 0, -1]
        var flight = VoiceFlight()
        flight.follow(pinch, at: 0)
        var previous = pinch
        var previousScale: Float = 1
        // Move the terminal during the same two-second countdown.
        for tick in 0...2 * fps {
            let time = Double(tick) / Double(fps)
            let t = Float(time / 2)
            let marker = target + [0.2 * t, 0, 0]
            flight.fly(to: marker, progress: t, at: time, solar: true)
            guard let p = flight.position else { preconditionFailure() }
            precondition(flight.solarPull == t && p.z <= previous.z && p.z >= target.z)
            precondition(simd_distance(p, previous) < 2 / Float(fps) && abs(p.y - pinch.y) < 0.025)
            if tick == fps { precondition(simd_distance(p, pinch) < 0.1, "Core left ahead of the stream") }
            if t > 0.8 { precondition(p.x > 0.05, "Lost the moving terminal") }
            if t == 1 { precondition(p == marker) }
            previous = p

            var frame = VoiceEffectFrame(position: p, destination: marker, right: [1, 0, 0],
                                         time: time, energy: 0.5, progress: t, held: false)
            frame.plasmaScale = 2
            frame.plasmaPower = 0.5
            let base: Float = 2 * (0.059 + 0.009 * 0.5)
            precondition(abs(frame.plasmaRadius / base - (1 - 0.92 * t*t*t*t)) < 0.00001)
            frame.solarPull = flight.solarPull
            frame.solarMomentum = flight.solarMomentum
            precondition(frame.solarMomentum == .zero && frame.solarBow == .zero)
            let scale = frame.plasmaRadius / base
            precondition(scale <= previousScale && scale > 0)
            if t <= 0.72 { precondition(scale == 1) }
            if t == 1 { precondition(abs(scale - 0.06) < 0.00001) }
            previousScale = scale
        }

        // Re-grab a contracting core. Its pose and remaining pull both rewind.
        flight = VoiceFlight()
        flight.follow(pinch, at: 0)
        flight.fly(to: target, progress: 0.9, at: 1.8, solar: true)
        for tick in 0...fps / 5 {
            let before = flight.position!
            let pull = flight.solarPull
            flight.follow(pinch, at: 1.8 + Double(tick) / Double(fps))
            precondition(simd_distance(flight.position!, pinch) <= simd_distance(before, pinch))
            precondition(flight.solarPull <= pull && pull - flight.solarPull < 0.12)
            if tick == 0 { precondition(flight.position == before && flight.solarPull == 0.9) }
            if tick == fps / 10 { precondition(abs(flight.solarPull - 0.45) < 0.0001) }
        }
        precondition(flight.solarPull == 0)
        let nearby = flight.position! + SIMD3<Float>(0, 0, -0.001)
        flight.fly(to: nearby, progress: 0.75, at: 3.5, solar: true)
        precondition(simd_distance(flight.position!, nearby) < 0.001, "Short flight overshot the marker")
        flight.fly(to: nearby, progress: 1.01, at: 4, solar: true)
        precondition(flight.position == nearby && flight.solarPull == 1)
        flight.follow(nil, at: 4.2)
        precondition(flight.position == nil && flight.solarPull == 0)
    }

    private static func checkSolarFlick(_ fps: Int, axis: SIMD3<Float>) {
        let dt = 1 / Double(fps)
        let toward = simd_normalize(SIMD3<Float>(1, 0, -1))
        let pinch = SIMD3<Float>(0, 1, -0.4)
        var target = pinch + toward * 0.5
        var flight = VoiceFlight()
        var inertia = SolarInertia()
        var wake = SolarWake()
        func render(_ time: Double, progress: Float? = nil) -> VoiceEffectFrame {
            var frame = VoiceEffectFrame(position: flight.position!, destination: target, right: [1, 0, 0],
                                         time: 1 + time, energy: 0, progress: progress ?? 0, held: progress == nil)
            frame.solarPull = flight.solarPull
            frame.solarCoast = flight.solarCoast
            frame.solarMomentum = flight.solarMomentum
            inertia.advance(&frame)
            frame.clearWindow()
            wake.advance(&frame)
            if !frame.held, let trail = frame.solarTrail {
                precondition(trail.points.allSatisfy { frame.position.z + $0.z >= target.z - 0.00001 })
            }
            return frame
        }
        for tick in (-fps / 5)...0 {
            let time = Double(tick) * dt
            flight.follow(pinch + axis * Float(time), at: 1 + time)
            _ = render(time)
        }
        let moving = flight
        let origin = flight.position!
        target = origin + toward * 0.5
        // Replay the same lift with immediate, typical and delayed speech completion.
        let release = (flight, inertia, wake)
        for delay in [0, 0.15, 0.45] {
            (flight, inertia, wake) = release
            var previous = origin
            let deadline = Date(timeIntervalSinceReferenceDate: 1 + delay + 2)
            let contact = SolarImpact(target: "A", deadline: deadline, pull: 0.44, transferring: true)!
            for tick in 1...Int(ceil((2 + delay) * Double(fps))) {
                let time = Double(tick) * dt
                let progress = Float(max(0, time - delay) / 2)
                flight.fly(to: target, progress: progress, at: 1 + time, solar: true)
                let frame = render(time, progress: progress)
                if progress >= 0.44 {
                    let now = Date(timeIntervalSinceReferenceDate: frame.time)
                    precondition(abs(contact.pull(at: now, duration: 2) - frame.solarPull) < 0.00001)
                }
                let delta = flight.position! - origin
                precondition(simd_distance(flight.position!, previous) < 2 * Float(dt))
                if tick == fps / 10 {
                    precondition(frame.solarCoast && flight.solarPull == 0)
                    precondition(simd_dot(delta, axis) > 0.05 && simd_dot(simd_normalize(delta), axis) > 0.95)
                    precondition(frame.solarStretch.w > 0 && (frame.solarTrail?.strength ?? 0) > 0)
                }
                if tick == fps / 4 { precondition((0.11...0.17).contains(simd_length(delta))) }
                if tick == fps / 2 { precondition(simd_dot(delta, toward) > 0.005, "Missed the turn") }
                if frame.solarPull >= 0.05 { precondition(!frame.solarCoast) }
                if (0.1...0.86).contains(frame.solarPull) {
                    guard let trail = frame.solarTrail else { preconditionFailure("Flick lost its tail") }
                    precondition(trail.strength > 0.05 && simd_distance(trail.points[0], trail.points[19]) > 0.02)
                    precondition(simd_distance(trail.points[0], frame.solarOutflow) < 0.0001)
                    if frame.solarPull > 0.83 {
                        precondition(simd_dot(trail.points[0], target - frame.position) > 0, "Tail stayed on the core")
                    }
                    let bow = frame.solarBow
                    precondition(abs(simd_dot(bow, simd_normalize(target - frame.position))) < 0.00001)
                    precondition(simd_dot(bow, axis) > 0, "Stream bent against the flick")
                }
                if tick == Int((delay + 1.7) * Double(fps)) {
                    // Recall late in the transfer, then resume the uninterrupted replay.
                    let sending = (flight, inertia, wake)
                    for step in 1...(fps / 5 + 1) {
                        let recalled = time + Double(step) * dt
                        flight.follow(pinch, at: 1 + recalled)
                        precondition(render(recalled).solarTrail == nil, "Recall drew a second trail")
                    }
                    precondition(flight.solarMomentum == .zero && flight.solarPull == 0)
                    (flight, inertia, wake) = sending
                }
                if progress >= 1 { precondition(frame.solarTrail == nil && frame.solarBow == .zero) }
                previous = flight.position!
            }
            precondition(flight.position == target, "Coast delayed delivery")
        }

        flight = moving
        let nearby = origin + toward * 0.005
        for tick in 1...(2 * fps) {
            let time = Double(tick) * dt
            flight.fly(to: nearby, progress: Float(time / 2), at: 1 + time, solar: true)
            precondition(simd_distance(flight.position!, origin) < 0.01, "Short flick overshot")
        }
        precondition(flight.position == nearby)

        // Tracking can sample at half the display rate, including the
        // frame immediately before release. Preserve the recent motion.
        flight = VoiceFlight()
        for tick in (-fps / 5)...0 {
            let time = Double(tick) * dt
            flight.follow(tick.isMultiple(of: 2) ? pinch + axis * Float(time) : nil, at: 1 + time)
        }
        flight.follow(nil, at: 1 + dt)
        flight.fly(to: target, progress: 0, at: 1 + 2 * dt, solar: true)
        precondition(flight.solarCoast && simd_dot(flight.position! - pinch, axis) > -0.025)

        // Slow lifts, stale tracking, and a rapid re-grab supply no throw.
        func checkStill(_ time: Double) {
            let lifted = flight.position!
            flight.fly(to: target, progress: 0, at: time, solar: true)
            flight.fly(to: target, progress: 0, at: time + 0.1, solar: true)
            precondition(!flight.solarCoast && flight.solarMomentum == .zero && flight.position == lifted)
            var still = VoiceFlight()
            still.follow(lifted, at: time)
            still.fly(to: target, progress: 0.5, at: time + 1.1, solar: true)
            flight.fly(to: target, progress: 0.5, at: time + 1.1, solar: true)
            precondition(flight.position == still.position && flight.solarPull == 0.5)
        }
        flight = VoiceFlight()
        for tick in (-fps / 5)...0 {
            flight.follow(pinch + axis * Float(Double(tick) * dt * 0.06), at: 1 + Double(tick) * dt)
        }
        checkStill(1 + dt)
        flight = moving
        flight.follow(nil, at: 1.13)
        checkStill(1.13 + dt)
        // After tracking jumps, the pose filter catches up to a stationary hand.
        for jump: Float in [0.10, 0.22] {
            flight = moving
            let hand = pinch + toward * jump
            for tick in 1...(fps / 10) { flight.follow(hand, at: 1 + Double(tick) * dt) }
            checkStill(1.1 + dt)
        }
        flight = moving
        flight.fly(to: target, progress: 0.8, at: 1.6, solar: true)
        for tick in 1...4 { flight.follow(pinch, at: 1.6 + Double(tick) * dt) }
        checkStill(1.6 + 5 * dt)
    }

    static func checkRehearsal() {
        precondition(Set(MagicRehearsal.order) == Set(VoiceEffect.allCases))
        precondition(MagicRehearsal.order.count == VoiceEffect.allCases.count)
        for style in MagicRehearsal.order {
            checkPath(style)
        }
        for fps in [24, 60, 90, 120] { checkWake(fps) }
        checkParticleSettings()
        checkPlasmaAtlas()
        checkPlasmaViewpoint()
        for fps in [24, 60, 90, 120] { checkCurrents(fps) }
        for fps in [60, 90] {
            checkPlasmaInspection(fps)
            checkFlares(fps)
            checkSolarGather(fps)
            checkSolarInertia(fps)
            checkSolarWake(fps)
        }
    }

    private static func checkSolarInertia(_ fps: Int) {
        var inertia = SolarInertia()
        let axis = simd_normalize(SIMD3<Float>(2, -1, 3))
        let dt = 1 / Double(fps)
        func sample(_ tick: Int, _ tip: SIMD3<Float>, held: Bool = true, pull: Float = 0,
                    inspect: Bool = false) -> (lag: Float, stretch: Float) {
            var frame = VoiceEffectFrame(position: tip, destination: .zero, right: [1, 0, 0],
                                         time: Double(tick) * dt, energy: 0, progress: held ? 0 : pull, held: held)
            frame.plasmaBasis = simd_float3x3(simd_quatf(angle: .pi / 2, axis: [0, 1, 0]))
            frame.plasmaInspection = inspect ? 1 : nil
            frame.solarPull = pull
            inertia.advance(&frame)
            let s = frame.solarStretch
            precondition((0...1).contains(s.w) && simd_distance(frame.position, tip) < 0.0031)
            if s.w > 0.05 {
                let direction = SIMD3(s.x, s.y, s.z)
                precondition(abs(simd_length(direction) - 1) < 0.001)
                precondition(abs(simd_dot(direction, axis)) > 0.97, "Stretch left the room-space motion axis")
            }
            return (simd_dot(tip - frame.position, axis), s.w)
        }

        // Measure added lag relative to the already filtered fingertip at 1 m/s.
        var flight = VoiceFlight()
        let stop = 3 * fps / 10
        var pose: (lag: Float, stretch: Float) = (0, 0)
        for tick in 0...stop {
            let time = Double(tick) * dt
            flight.follow(axis * Float(time), at: time)
            pose = sample(tick, flight.position!)
        }
        precondition((0.001...0.0031).contains(pose.lag) && pose.stretch > 0.1)
        let tip = flight.position!
        precondition(simd_distance(tip, axis * Float(Double(stop) * dt)) < 0.0013)
        let moving = inertia
        for tick in (stop + 1)...(2 * stop) {
            let previous = pose
            pose = sample(tick, tip)
            precondition(pose.lag > -0.006 && abs(pose.lag - previous.lag) < 0.45 * Float(dt), "Abrupt stop")
        }
        precondition(abs(pose.lag) < 0.001 && pose.stretch < 0.05)
        for tick in (2 * stop + 1)...fps {
            let jitter: Float = tick.isMultiple(of: 2) ? 0.0002 : -0.0002
            let still = sample(tick, tip + axis * jitter)
            precondition(abs(still.lag) < 0.001 && still.stretch < 0.05, "Jitter excited the star")
        }

        inertia = moving
        precondition(sample(fps, tip) == (0, 0), "Tracking gap retained momentum")
        inertia = moving
        precondition(sample(stop + 1, tip + axis) == (0, 0), "Tracking jump stretched the star")
        // Lift during the flick. Carry the offset through the first frame,
        // then hand the round core to the terminal stream within 100 ms.
        inertia = moving
        for i in 1...(fps / 10) {
            let pull = Float(Double(i) * dt / 2)
            let send = sample(stop + i, tip, held: false, pull: pull)
            if i == 1 { precondition(send.lag > 0.001 && send.stretch > 0.1) }
            if i == fps / 10 { precondition(send == (0, 0)) }
        }
        for (held, pull, inspect): (Bool, Float, Bool) in [
            (false, 0, false), (false, 0.4, false), (true, 0.025, false), (true, 0, true),
        ] {
            inertia = SolarInertia()
            for tick in 0...stop {
                let position = axis * Float(Double(tick) * dt)
                precondition(sample(tick, position, held: held, pull: pull, inspect: inspect) == (0, 0))
            }
        }
    }

    private static func checkSolarWake(_ fps: Int) {
        var wake = SolarWake()
        let dt = 1 / Double(fps)
        func sample(_ tick: Int, _ position: SIMD3<Float>, held: Bool = true, pull: Float = 0) -> SolarTrail? {
            var frame = VoiceEffectFrame(position: position, destination: .zero, right: [1, 0, 0],
                                         time: Double(tick) * dt, energy: 0, progress: held ? 0 : pull, held: held)
            frame.solarPull = pull
            frame.solarBirth = [0.1, 0, 1.82, 0.05]
            wake.advance(&frame)
            guard let trail = frame.solarTrail else { return nil }
            precondition(trail.points.count == 20 && trail.points.first == .zero)
            precondition((0...1).contains(trail.strength) && (0...1).contains(trail.returning))
            precondition((0...1).contains(trail.impact))
            for i in 1..<20 {
                precondition(simd_distance(trail.points[i], trail.points[i - 1]) <= 0.2051 / 19)
            }
            return trail
        }
        for tick in 0...fps {
            let tremor = SIMD3<Float>(repeating: tick.isMultiple(of: 2) ? -0.002 : 0.002)
            precondition(sample(tick, tremor) == nil, "Hand jitter accumulated into a trail")
        }

        func sweep(_ speed: Float) -> SolarTrail {
            wake = SolarWake()
            for tick in 0..<fps { _ = sample(tick, [speed * Float(Double(tick) * dt), 0, 0]) }
            return sample(fps, [speed, 0, 0])!
        }
        let slow = sweep(0.3)
        for i in slow.points.indices {
            let expected = -0.3 * 0.45 * Float(i) / 19
            precondition(abs(slow.points[i].x - expected) < 0.007, "Wake lost its sliding 450 ms path")
        }
        let fast = sweep(0.5)
        precondition(abs(fast.points[19].x + 0.205) < 0.001 && fast.strength > 0.95)
        var previous = fast
        var peak: Float = 0
        for tick in 1...fps {
            let elapsed = Double(tick) * dt
            guard let trail = sample(fps + tick, [0.5, 0, 0]) else {
                precondition(elapsed > 0.63, "Return disappeared too early")
                continue
            }
            precondition(elapsed < 0.7 && trail.returning >= previous.returning)
            precondition(trail.points[19].x >= previous.points[19].x, "Tail stretched while returning")
            if elapsed < 0.46 { precondition(trail.strength > 0.9 && trail.impact == 0) }
            if elapsed <= 0.03 { precondition(trail.returning == 0) }
            peak = max(peak, trail.impact)
            previous = trail
        }
        precondition(peak > 0.65 && abs(previous.points[19].x) < 0.015)

        // A bend must retain the earlier leg, even during a sudden reversal.
        _ = sweep(0.5)
        for i in 1..<fps / 5 { _ = sample(fps + i, [0.5, Float(Double(i) * dt * 0.5), 0]) }
        let turn = fps + fps / 5
        let corner = sample(turn, [0.5, 0.1, 0])!
        precondition(abs(corner.points[8].x) < 0.005 && corner.points[19].x < -0.09)
        for i in 1...fps / 10 {
            let trail = sample(turn + i, [0.5, 0.1 - Float(Double(i) * dt * 0.5), 0])!
            precondition(trail.strength > 0.9 && trail.returning == 0)
            if i == fps / 10 { precondition(trail.points.contains { $0.y > 0.04 }) }
        }
        precondition(sample(turn + fps / 10 + 1, [1, 0, 0]) == nil, "Tracking jump drew a streak")
        _ = sweep(0.5)
        precondition(sample(2 * fps, [0.51, 0, 0]) == nil, "Tracking gap retained a wake")

        // Resume mid-impact. Swallowed path stays gone, twist and heat ease off.
        _ = sweep(0.5)
        let resume = fps + 3 * fps / 5
        for tick in (fps + 1)...resume { previous = sample(tick, [0.5, 0, 0])! }
        precondition(previous.returning > 0.8 && previous.impact > 0.6)
        for i in 1...fps / 5 {
            let trail = sample(resume + i, [0.5 + Float(Double(i) * dt), 0, 0])!
            precondition(trail.returning <= previous.returning && previous.returning - trail.returning < 0.12)
            precondition(trail.impact <= previous.impact && previous.impact - trail.impact < 0.12)
            precondition(previous.points[19].x - trail.points[19].x < 0.02)
            previous = trail
        }
        precondition(previous.returning == 0 && previous.impact == 0)
        wake = SolarWake()
        precondition(sample(resume + fps / 5 + 1, [0.71, 0, 0]) == nil, "Reset kept a ghost trail")

        // Finishing can start before the countdown has a nonzero pull.
        _ = sweep(0.5)
        _ = sample(fps + 1, [0.5, 0, 0], held: false)
        precondition(sample(fps + 2, [0.5, 0, 0], held: false)!.returning > 0)
        _ = sweep(0.5)
        for i in 1...fps / 10 {
            let pull = Float(Double(i) * dt / 2)
            let trail = sample(fps + i, [0.5, 0, 0], held: false, pull: pull)
            if i == 1 { precondition((trail?.returning ?? 0) > 0) }
            if i == fps / 10 { precondition(trail == nil, "Wake overlapped the send") }
        }
        precondition(sample(fps + fps / 10 + 1, [0.48, 0, 0], pull: 0.025) == nil)
        precondition(sample(fps + fps / 10 + 2, [0.46, 0, 0]) == nil, "Recall left a false motion trail")
    }

    private static func checkSolarGather(_ fps: Int) {
        var gather = SolarGather()
        var clock = PlasmaClock()
        func sample(_ seconds: Double, _ level: Float, held: Bool = true, pull: Float = 0) -> SIMD4<Float> {
            var frame = VoiceEffectFrame(position: .zero, destination: .zero, right: [1, 0, 0],
                                         time: 500 + seconds, energy: level, progress: held ? 0 : pull, held: held)
            frame.solarPull = pull
            clock.advance(&frame)
            let radius = frame.plasmaRadius
            precondition(frame.solarBirth == [0, 1, 1, 1])
            gather.advance(&frame)
            precondition(abs(frame.plasmaRadius - radius * frame.solarBirth.z) < 0.00001)
            return frame.solarBirth
        }

        // A soft, single-frame syllable after silence and an immediate strong
        // one both ignite once. The core scale is relative to the outer volume.
        for (delay, level, duration): (Int, Float, Float) in [(2, 0.14, 0.88), (0, 0.8, 1.08)] {
            gather = SolarGather()
            var previous: Float = 0.05
            var peak: Float = 0
            var breath: Float = 0
            for tick in 0...4 * fps {
                let seconds = Double(tick) / Double(fps)
                let birth = sample(seconds, tick == delay * fps ? level : 0.08)
                let physical = birth.z * birth.w
                let progress = min(1, max(0, (Float(seconds) - Float(delay)) / duration))
                precondition(abs(birth.x - Float(seconds)) < 0.0001 && abs(birth.y - progress) < 0.0001)
                precondition(abs(physical - previous) < 2.5 / Float(fps), "Core size jumped")
                if seconds <= Double(delay) { precondition(abs(birth.z - 1.82) < 0.0001) }
                if seconds >= 1 && seconds <= Double(delay) {
                    precondition((0.30...0.34).contains(physical))
                    breath = max(breath, abs(physical - 0.32))
                }
                if progress == 1 { precondition(birth.z == 1 && birth.w == 1) }
                previous = physical
                peak = max(peak, physical)
            }
            if delay > 0 { precondition(breath > 0.01, "Silent ember stopped breathing") }
            precondition((1.01...1.06).contains(peak))
        }

        // Finish even a short snippet before the pull reaches 12%. A catch
        // during that acceleration cannot rewind the birth with the stream.
        for recall in [false, true] {
            gather = SolarGather()
            var previous = sample(0, recall ? 0 : 0.6)
            precondition(abs(previous.z * previous.w - 0.05) < 0.0001)
            for tick in 1...fps {
                let t = Double(tick) / Double(fps)
                let held = t < 0.05 || (recall && t >= 0.15)
                let pull = held ? 0 : Float(t - 0.05) / 2
                let birth = sample(t, held ? 0 : 0.35, held: held, pull: pull)
                precondition(birth.y >= previous.y && birth.y - previous.y < 7 / Float(fps))
                if t >= 0.29 { precondition(birth.y == 1 && birth.z == 1 && birth.w == 1) }
                previous = birth
            }
            precondition(sample(1.5, 0).y == 1, "Tracking gap replayed the birth")
        }
        gather = SolarGather()
        _ = sample(0, 0.6)
        precondition((0.5...0.6).contains(sample(0.6, 0).y), "Lost ignition across a tracking gap")
        gather = SolarGather()
        precondition(sample(0, 0.35, held: false, pull: 0.3).y == 1)
        precondition(sample(0.1, 0.15).y == 1, "First visible frame in flight replayed the birth on recall")
    }

    private static func checkParticleSettings() {
        let suite = "VoiceParticleSettings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func restored() -> VoiceParticleSettings { .restored(from: defaults) }

        precondition(restored() == VoiceParticleSettings(renderer: .flow, shape: .star, palette: .automatic))
        let initialDev = VoiceParticleSettings.restored(from: defaults, isDev: true)
        precondition(initialDev.activeSolarLook == .eclipse && initialDev.eclipsePalette == .opal)
        precondition(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        // Existing installs only stored the renderer.
        for renderer in VoiceRenderer.allCases {
            defaults.set(renderer.rawValue, forKey: "immersiveVoiceRenderer")
            precondition(restored() == VoiceParticleSettings(renderer: renderer))
            precondition(VoiceParticleSettings.restored(from: defaults, isDev: true) == restored())
        }
        precondition(PlasmaShape.allCases == [.star, .vortex, .bloom])
        precondition(PlasmaPalette.allCases == [.automatic, .solar, .glacier, .orchid, .jade])
        precondition(SolarLook.classic.shaderIndex == 0 && SolarLook.photosphere.shaderIndex == 1)
        precondition(SolarLook.eclipse.shaderIndex == 2 && SolarLook.magnetar.shaderIndex == 3)
        precondition(restored().eclipsePalette == .gold)
        for (index, color) in [EclipsePalette.gold, .tide, .bloodMoon, .opal].enumerated() {
            precondition(color.shaderIndex == Float(index))
            let ramp = color.fingertipRamp
            precondition(ramp.count == 256 * 4 && ramp[3] == 0 && ramp.last == 112)
            let alpha = stride(from: 3, to: ramp.count, by: 4).map { ramp[$0] }
            precondition(alpha == alpha.sorted(), "Fingertip falloff reversed")
            let rim = color.colors.rim
            precondition(ramp.suffix(4).dropLast() == [UInt8(rim.x), UInt8(rim.y), UInt8(rim.z)])
            var settings = VoiceParticleSettings(renderer: .plasma, palette: .solar, solarLook: .eclipse,
                                                 eclipsePalette: color)
            settings.save(to: defaults)
            precondition(restored() == settings)
            precondition(VoiceParticleSettings.restored(from: defaults, isDev: true) == settings)
            settings.solarLook = .magnetar
            settings.save(to: defaults)
            precondition(restored().eclipsePalette == color, "Switching stars lost the Eclipse color")
        }
        defaults.set("Unknown", forKey: "immersiveVoiceEclipsePalette")
        precondition(restored().eclipsePalette == .gold && restored().activeSolarLook == .magnetar)
        for look in SolarLook.allCases {
            var settings = VoiceParticleSettings(renderer: .plasma, palette: .solar, solarLook: look)
            settings.save(to: defaults)
            precondition(restored().activeSolarLook == look)
            settings.renderer = .flow
            settings.save(to: defaults)
            precondition(restored() == settings && restored().activeSolarLook == nil)
        }
        defaults.set("Unknown", forKey: "immersiveVoiceSolarLook")
        precondition(restored().solarLook == .classic)
        for shape in PlasmaShape.allCases {
            for palette in PlasmaPalette.allCases {
                var settings = VoiceParticleSettings(renderer: .plasma, shape: shape, palette: palette)
                precondition(settings.isSolarStar == (shape == .star && palette == .solar))
                precondition(settings.activeSolarLook == (settings.isSolarStar ? .classic : nil))
                settings.save(to: defaults)
                precondition(restored() == settings)
                settings.renderer = .ink
                precondition(!settings.isSolarStar)
                settings.save(to: defaults)
                precondition(restored() == settings, "Changing renderers lost the Plasma choices")
            }
        }
        defaults.set("Unknown", forKey: "immersiveVoicePlasmaShape")
        precondition(restored() == VoiceParticleSettings(renderer: .ink, shape: .star, palette: .jade))
        defaults.set("Unknown", forKey: "immersiveVoicePlasmaPalette")
        precondition(restored() == VoiceParticleSettings(renderer: .ink))
    }

    private static func checkRotation(_ matrix: simd_float3x3) {
        precondition(simd_almost_equal_elements(matrix.transpose * matrix, matrix_identity_float3x3, 0.00001))
        precondition(abs(simd_determinant(matrix) - 1) < 0.00001, "The volume must stay right-handed.")
    }

    private static func checkPlasmaAtlas() {
        for atlas in PlasmaAtlas.allCases {
            let side = atlas.divisions + 1
            let indices = atlas.indices.map(Int.init)
            precondition(indices.count.isMultiple(of: 6))
            var cells = Set<Int>()
            for i in stride(from: 0, to: indices.count, by: 6) {
                let base = indices[i]
                let face = indices[i..<(i+6)].map { $0 - base }
                precondition(face == [0, 1, side, side, 1, side+1])
                precondition(cells.insert(base).inserted)
            }
            let knots: [Float] = [0, 0.16, 0.35, 0.62, 1]
            for slice in 0..<atlas.count {
                let z = (Float(slice) + 0.5) / Float(atlas.count) - 0.5
                let near = max(0, abs(z) - 0.5 / Float(atlas.count))
                for y in 0..<side {
                    for x in 0..<side {
                        let (p, uv) = atlas.vertex(slice: slice, x: x, y: y)
                        let metal = SIMD2(uv.x * 8, (1 - uv.y) * Float(atlas.rows))
                        let local = metal - SIMD2(Float(slice % 8), Float(slice / 8))
                        precondition(abs(p.z - z) < 0.00001)
                        for axis in 0..<2 {
                            let raw = local[axis] * 2 - 1
                            let index = Int((abs(raw) * 4).rounded())
                            let value = atlas == .stellar ? (raw < 0 ? -knots[index] : knots[index]) : raw
                            precondition(abs(p[axis]*2 - value) < 0.00001)
                        }
                        if atlas == .standard {
                            precondition(abs(p.x) <= 0.5 && abs(p.y) == abs(p.x))
                            precondition(p.x * p.x + near * near >= 0.25, "Cropped plasma cross-section")
                        } else if atlas == .transfer {
                            precondition(abs(p.x) == 0.5 && abs(p.y) == 0.5, "Cropped transfer path")
                        }
                        if x == side - 1 || y == side - 1 { continue }
                        let q = atlas.vertex(slice: slice, x: x+1, y: y+1).position
                        precondition(p.x < q.x && p.y < q.y)
                        let dx = max(0, max(p.x, -q.x)), dy = max(0, max(p.y, -q.y))
                        if dx*dx + dy*dy + near*near < 0.25 - 0.00001 {
                            precondition(cells.contains(slice * side * side + y * side + x), "Hole in plasma mesh")
                        }
                    }
                }
            }
        }
    }

    private static func checkPlasmaViewpoint() {
        // Walk through both poles on each axis and check for sudden rolls.
        for axis in [SIMD3<Float>(1, 0, 0), [0, 1, 0]] {
            var view = PlasmaViewpoint()
            for degree in 0...360 {
                let angle = Float(degree) * .pi / 180
                let direction = axis * sin(angle) + SIMD3<Float>(0, 0, cos(angle))
                let previous = view.basis
                view.face(direction * 0.4)
                checkRotation(view.basis)
                precondition(abs((view.distance ?? 0) - 0.4) < 0.00001)
                precondition(simd_distance(view.basis.columns.2, direction) < 0.00001)
                precondition(simd_dot(previous.columns.0, view.basis.columns.0) > 0.999)
                precondition(simd_dot(previous.columns.1, view.basis.columns.1) > 0.999)
            }
        }

        var view = PlasmaViewpoint()
        view.face([1, 0, 0]) // The viewer can start exactly on the initial right axis.
        checkRotation(view.basis)
        precondition(simd_distance(view.basis.columns.2, [1, 0, 0]) < 0.00001)
        let lastGood = view.basis
        let lost: [SIMD3<Float>?] = [
            nil, .zero, [0, 0.001, 0], [.nan, 0, 0], [0, .infinity, 0], [0, 0, .greatestFiniteMagnitude]
        ]
        for sample in lost {
            view.face(sample)
            precondition(view.basis == lastGood, "Invalid tracking must preserve the last good viewpoint.")
        }
        view.face([0, -0.5, 0])
        checkRotation(view.basis)
        precondition(simd_distance(view.basis.columns.2, [0, -1, 0]) < 0.00001)
    }

    private static func checkPlasmaInspection(_ fps: Int) {
        func frame(time: Double, progress: Float = 0) -> VoiceEffectFrame {
            VoiceEffectFrame(position: [0, 0.235, 0.24], destination: .zero, right: [1, 0, 0],
                             time: time, energy: 0.3, progress: progress, held: progress == 0)
        }
        var sample = frame(time: 0)
        precondition(sample.plasmaInspection == nil && sample.plasmaScale == 1)
        sample.inspectPlasma(elapsed: 4)
        sample.inspectPlasma(elapsed: 13)
        precondition(sample.plasmaInspection == nil, "Repeated inspection must clear the frozen time.")
        var clock = PlasmaClock()
        var view = PlasmaViewpoint()
        view.face([0.2, -0.3, 1])
        var yaw: Float = 0
        var tilt: Float = 0
        let ticks = Int((16.4 * Double(fps)).rounded())
        for tick in 0...ticks {
            let elapsed = Double(tick) / Double(fps)
            let previous = sample.plasmaRotation.columns.0
            let previousTime = sample.plasmaTime
            let previousScale = sample.plasmaScale
            sample = frame(time: elapsed)
            sample.plasmaBasis = view.basis
            sample.inspectPlasma(elapsed: elapsed)
            clock.advance(&sample)
            if elapsed < 13 { precondition(sample.plasmaFlares == simd_float4x4(diagonal: .zero)) }
            let rotation = sample.plasmaRotation
            checkRotation(rotation)
            precondition(sample.plasmaBasis == view.basis, "Rotate the gas independently of the viewer.")
            if tick > 0 { precondition(abs(previousScale - sample.plasmaScale) < 0.03) }
            if (1.55...14.85).contains(elapsed) { precondition(abs(sample.plasmaScale - 3.35) < 0.0001) }
            if tick == 0 || tick == ticks { precondition(abs(sample.plasmaScale - 1.8) < 0.0001) }
            if (4..<13).contains(elapsed) {
                precondition(sample.plasmaInspection == 4, "Freeze the field for the entire turn.")
                precondition(sample.plasmaTime == 4 && sample.plasmaPower == 0.6)
            } else {
                if elapsed < 4 {
                    precondition(sample.plasmaInspection == Float(elapsed) && sample.plasmaTime == Float(elapsed))
                } else {
                    precondition(sample.plasmaInspection == nil)
                }
                precondition(simd_almost_equal_elements(rotation, matrix_identity_float3x3, 0.00001))
                if tick > 0 {
                    let dt = sample.plasmaTime - previousTime
                    precondition(dt > 0 && dt < 0.03, "Resume from the frozen instant without a time jump.")
                }
                if elapsed == 13 {
                    precondition(sample.plasmaPower > sample.energy && sample.plasmaPower < 0.6)
                }
            }
            let right = rotation.columns.0
            let step = atan2(simd_cross(previous, right).y, simd_dot(previous, right))
            precondition(step >= -0.00001 && step < 0.03, "The turn must advance smoothly.")
            yaw += step
            tilt = max(tilt, abs(rotation.columns.2.y))
        }
        precondition(abs(yaw - 2 * .pi) < 0.0001 && tilt > 0.3)
        var resumed = frame(time: 18)
        clock.advance(&resumed)
        precondition(resumed.plasmaTime < 0.1 && resumed.plasmaPower == resumed.energy)
        for (progress, scale): (Float, Float) in [(0.5, 1.4), (1, 1)] {
            var returning = frame(time: 17, progress: progress)
            returning.inspectPlasma(elapsed: 17)
            precondition(abs(returning.plasmaScale - scale) < 0.00001 && returning.plasmaInspection == nil)
            if progress == 1 { precondition(returning.plasmaRadius < 0.01) }
        }
    }

    static func checkCurrents(_ fps: Int) {
        precondition(VoiceRenderer.volumes == [.plasma, .aurora, .ink])
        var clock = PlasmaClock()
        var previousTime: Float = -1
        var previousWave: Float = 0
        var onsets = 0
        var overlap = false
        for tick in 0...(7 * fps) {
            let t = Double(tick) / Double(fps)
            let level = MagicRehearsal.volumeLevel(at: t)
            let x: Float = t < 2 ? 0 : 0.1
            var frame = VoiceEffectFrame(position: [x, 0, 0], destination: .zero, right: [1, 0, 0],
                                         time: t, energy: level, progress: 0, held: true)
            clock.advance(&frame)
            precondition(frame.plasmaTime > previousTime, "Currents must continue through quiet passages")
            previousTime = frame.plasmaTime
            let wave = frame.plasmaWaves
            if previousWave == 0 && wave.x > 0 { onsets += 1 }
            if wave.y > 0 && wave.x > 0 { overlap = true }
            previousWave = wave.x
            if t == 2 { precondition(frame.plasmaDrift.x > 0.1) }
            if t > 3 { precondition(simd_length(frame.plasmaDrift) < 0.001) }
            if t > 6.4 { precondition(wave == .zero, "Wave did not dissipate") }
        }
        precondition(onsets == 6 && overlap, "Expected six distinct attacks with overlapping waves")
    }

    private static func checkFlares(_ fps: Int) {
        let empty = simd_float4x4(diagonal: SIMD4<Float>.zero)
        var clock = PlasmaClock()
        func sample(_ t: Double, _ level: Float, held: Bool = true, inspecting: Bool = false) -> simd_float4x4 {
            var frame = VoiceEffectFrame(position: .zero, destination: .zero, right: [1, 0, 0],
                                         time: t, energy: level, progress: held ? 0 : 0.5, held: held)
            if inspecting { frame.plasmaInspection = 4 }
            clock.advance(&frame)
            return frame.plasmaFlares
        }

        // A delayed whisper swells, then four louder syllables fill all slots
        // and reuse the first. After release even a full meter cannot relaunch.
        var births = SIMD4<Double>(repeating: -.infinity)
        var previous = empty
        var whisperStart: Float = 0
        var count = 0
        let spacing = fps * 2 / 5
        for tick in 0...5 * fps {
            let t = Double(tick) / Double(fps)
            let offset = tick - fps
            var level: Float = t >= 3 ? 1 : 0
            if (0..<5 * spacing).contains(offset), offset % spacing < fps / 10 {
                level = offset < spacing ? (offset < fps / 20 ? 0.16 : 0.24) : 0.91
            }
            let arcs = sample(t, level, held: t < 3)
            for i in 0..<4 {
                let arc = arcs[i]
                if arc.x == 0 && arc.y > 0 {
                    precondition(i == count % 4 && t >= 1 && t < 3 && t - births.max() >= 0.36)
                    let angle = (0.65 + 2.4 * Float(count)).truncatingRemainder(dividingBy: 2 * .pi)
                    precondition(abs(arc.z - angle) < 0.001 && abs(arc.w) <= 0.28)
                    if count == 0 { whisperStart = arc.y }
                    births[i] = t
                    count += 1
                }
                let elapsed = t - births[i]
                if elapsed >= 1.44 {
                    precondition(arc == .zero)
                } else {
                    precondition(arc.y > 0 && arc.y <= 1 && abs(arc.x - Float(elapsed / 1.44)) < 0.0001)
                    if elapsed > 0 { precondition(arc.z == previous[i].z && arc.w == previous[i].w) }
                    if elapsed >= 0.12 { precondition(arc.y == previous[i].y) }
                }
            }
            if t == 1.5 { precondition(arcs[0].y > whisperStart && arcs[0].y < arcs[1].y) }
            previous = arcs
        }
        precondition(count == 5 && previous == empty)

        clock = PlasmaClock()
        var accents: [Double] = []
        for tick in 0...5 * fps {
            let t = Double(tick) / Double(fps)
            let arcs = sample(t, t < 3 ? 0.8 : 0.08)
            for i in 0..<4 where arcs[i].x == 0 && arcs[i].y > 0 { accents.append(t) }
            if t >= 4.5 { precondition(arcs == empty) }
        }
        precondition(accents.count == 3 && accents.last! < 3)
        for i in 1..<accents.count { precondition((1.09...1.13).contains(accents[i] - accents[i - 1])) }

        // Two attacks 300 ms apart can produce waves, but only one major flare.
        clock = PlasmaClock()
        for tick in 0...fps {
            let t = Double(tick) / Double(fps)
            let burst = (0.2..<0.28).contains(t) || (0.5..<0.58).contains(t)
            let arcs = sample(t, burst ? 1 : 0)
            if t == 1 { precondition(arcs[0].y > 0 && arcs[1] == .zero) }
        }
        precondition(sample(1.3, 0) == empty, "Tracking gap left stale flares")
        precondition(sample(1.35, 1)[0].y > 0)
        precondition(sample(1.4, 1, inspecting: true) == empty, "Inspection retained a live flare")

        // Look behind the spinning star during live speech, then let it settle.
        clock = PlasmaClock()
        var launches = 0
        var previousView = SIMD3<Float>(0, 0, 1)
        var sawBack = false
        for tick in 0...Int(MagicRehearsal.solarDuration * Double(fps)) {
            let t = Double(tick) / Double(fps)
            let view = MagicRehearsal.solarRotation(at: t).transpose.columns.2
            precondition(simd_distance(view, previousView) < 1.5 / Float(fps), "Solar camera jumped")
            previousView = view
            let arcs = sample(t, MagicRehearsal.solarLevel(at: t))
            if t <= 2 || t >= 13 { precondition(arcs == empty) }
            if view.z < -0.9 && arcs != empty { sawBack = true }
            for i in 0..<4 where arcs[i].x == 0 && arcs[i].y > 0 { launches += 1 }
        }
        precondition(launches == 12 && sawBack && previousView.z > 0.5)
    }

    static func checkWake(_ fps: Int) {
        var wake = VoiceWake()
        func sample(_ seconds: Double, _ level: Float) {
            let position = MagicRehearsal.comparisonPoint(at: seconds)
            wake.advance(.init(position: position, destination: .zero, right: [1, 0, 0],
                               time: seconds, energy: level, progress: 0, held: true))
        }
        var carriedPulse = false
        var leftTrail = false
        for i in 0...4 * fps {
            let t = Double(i) / Double(fps)
            sample(t, (0.2...0.45).contains(t) ? 1 : 0)
            let tip = wake.samples[0]
            let tail = wake.samples[15]
            if t > 0.5, tail.w > tip.w + 0.2 { carriedPulse = true }
            for point in wake.samples {
                let delta = point - tip
                let gap = simd_length(SIMD3(delta.x, delta.y, delta.z))
                precondition(gap <= 0.361 && (0...1).contains(point.w))
                if gap > 0.15 { leftTrail = true }
            }
        }
        precondition(carriedPulse && leftTrail)
        sample(4.5, 0.25)
        precondition(wake.samples.allSatisfy { $0 == wake.samples[0] }, "Tracking gaps must clear stale positions.")
        wake.reset()
        precondition(wake.phase == 0 && wake.samples.allSatisfy { $0 == .zero })
    }

    static func checkPath(_ style: VoiceEffect) {
        for fps in [24, 60, 90, 120] {
            var flight = VoiceFlight()
            let target = SIMD3<Float>(0, 1.1, -1.2)
            let dt = 1 / Double(fps)
            var traveled: Float = 0
            for i in 0...Int(3.4 * Double(fps)) {
                let time = Double(i) * dt
                let sample = MagicRehearsal.point(at: time, style: style)
                precondition(sample.z > 0.18 && simd_length(sample) < 0.48)
                let last = flight.position
                flight.follow(target + sample, at: time)
                guard let next = flight.position else { preconditionFailure() }
                let step = simd_distance(next, last ?? next)
                precondition(step < 0.03)
                traveled += step
            }
            precondition(traveled > 0.2)
            if style == .comet { precondition(traveled > 0.8, "The demo should draw a full ribbon.") }
            flight.fly(to: target, progress: 0.5, at: 4.4)
            guard let midpoint = flight.position else { preconditionFailure() }
            flight.follow(target + MagicRehearsal.point(at: 4.4 + dt, style: style), at: 4.4 + dt)
            guard let recall = flight.position else { preconditionFailure() }
            precondition(simd_distance(midpoint, recall) < 0.18)
            for i in 0...(2 * fps) {
                let fraction = Float(i) / Float(2 * fps)
                let moving = target + [0.16 * fraction, 0, 0]
                flight.fly(to: moving, progress: fraction, at: 4.5 + Double(i) * dt)
                guard let point = flight.position else { preconditionFailure() }
                precondition(simd_length(point - moving) < 0.5)
                if i == 2 * fps { precondition(simd_distance(point, moving) < 0.0001) }
            }
        }
    }

    @MainActor static func main() async throws {
        checkRehearsal()
        checkFlight()
        try await LauncherFixtureChecks.run()
        let lab = LabModel()
        precondition(lab.arrangement == .split && lab.dictation == .hold && lab.session == .connected)

        let original = lab.payload
        precondition(original.url != nil)
        lab.rename("Docs", target: .workspace)
        lab.rename("Review", target: .window)
        precondition(lab.payload.headerTitle == "Review" && lab.payload.workspaceName == "Docs")
        lab.selectSession(.invalid)
        precondition(lab.payload.url == nil)
        lab.reset()
        precondition(lab.payload == original)

        lab.selectSession(.readOnly)
        lab.submitKeyboard("ignored")
        lab.interrupt()
        precondition(lab.output.isEmpty && lab.session.acceptsControls)
        lab.selectSession(.connected)
        lab.submitKeyboard("pwd")
        lab.interrupt()
        precondition(lab.output == ["> pwd", "⎋ Interrupted"])

        lab.reload()
        precondition(lab.session == .connecting)
        lab.selectSession(.disconnected)
        try await Task.sleep(for: .milliseconds(650))
        precondition(lab.session == .disconnected, "A late reload must not replace a selected scenario.")

        lab.selectDictation(.magic)
        lab.stageVoice(.partial)
        try await until { lab.voice.captureState == .listening }
        let initial = lab.voice.audioLevels
        try await until { lab.voice.audioLevels != initial }
        lab.voice.endTerminalHold(LabModel.terminalID)
        try await until { lab.voice.sendDeadline != nil }
        lab.voice.beginTerminalHold(LabModel.terminalID)
        try await until { lab.voice.captureState == .listening }
        precondition(lab.voice.sendDeadline == nil && lab.voice.hasText)
        try await Task.sleep(for: .milliseconds(2100))
        precondition(lab.voice.lastSubmission == nil && lab.output.count == 2)

        lab.stageVoice(.partial)
        try await until { lab.voice.transcript == FixtureSpeechCapture.partial }
        lab.voice.endTerminalHold(LabModel.terminalID)
        try await until { lab.voice.sendDeadline != nil }
        precondition(lab.voice.transcript == FixtureSpeechCapture.full)
        lab.selectSession(.disconnected)
        precondition(lab.voice.sendDeadline == nil && lab.voice.hasText)
        try await Task.sleep(for: .milliseconds(2100))
        precondition(lab.output.count == 2, "Disconnect must cancel the pending delivery.")

        lab.stageVoice(.countdown)
        try await until { lab.voice.heldTargetID == LabModel.terminalID }
        try await until(seconds: 6) { lab.voice.sendDeadline != nil }
        lab.stopVoice()
        precondition(lab.voice.targetID == nil && lab.voice.sendDeadline == nil)
        try await Task.sleep(for: .milliseconds(2100))
        precondition(lab.output.count == 2, "Stopping the controller must cancel the pending delivery.")

        lab.stageVoice(.denied)
        try await until { lab.voice.statusText.contains("permission was denied") }
        lab.stageVoice(.retry)
        try await until(seconds: 4) { lab.voice.needsRetry }
        precondition(lab.output.count == 2 && lab.voice.hasText)
        precondition(LabObservation(lab: lab, frames: [:]).deliveryAttempts == 1)
        let expectedOutput = lab.output + ["> " + FixtureSpeechCapture.full]
        precondition(lab.voice.lastSubmission == nil)
        lab.voice.send()
        try await until { lab.voice.targetID == nil && !lab.voice.isSubmitting }
        precondition(lab.voice.lastSubmission?.targetID == LabModel.terminalID)
        precondition(lab.output == expectedOutput, "Retry must append the full transcript exactly once.")
        precondition(LabObservation(lab: lab, frames: [:]).deliveryAttempts == 2)

        lab.selectDictation(.review)
        lab.stageVoice(.retry)
        try await until { lab.reviewDeliveryFailed }
        precondition(lab.reviewReady && lab.voice.hasText && lab.output.count == 3)
        lab.sendReview()
        precondition(lab.output.count == 4 && lab.voice.targetID == nil)

        lab.stageVoice(.long)
        try await until { lab.voice.transcript == FixtureSpeechCapture.long }
        let waveform = lab.voice.audioLevels
        lab.stopVoice()
        lab.stageVoice(.long)
        try await until { lab.voice.transcript == FixtureSpeechCapture.long }
        precondition(lab.voice.audioLevels == waveform, "Repeating a fixture must reproduce the waveform.")
        lab.selectSession(.disconnected)
        precondition(lab.reviewReady && lab.voice.hasText)
        lab.sendReview()
        precondition(lab.output.count == 4)
        lab.selectSession(.connected)
        lab.resumeReview()
        try await until { lab.voice.captureState == .listening }
        lab.closeTerminal()
        precondition(!lab.terminalVisible && lab.voice.targetID == nil)

        lab.reset()
        precondition(lab.output.isEmpty && lab.deliveryAttempts == 0 && lab.session == .connected && lab.dictation == .review)
        checkDraftLayout()
        try await checkLabControl()
        print("PASS: fixture input, reload cancellation, voice disconnect, denial, retry, review, close, and lab control")
    }

    private static func checkDraftLayout() {
        for width: CGFloat in [320, 480, 679, 680, 720, 815, 816, 900, 1280, 1480] {
            let draft = WindowVoiceControlLayout.draft(in: width, hasWindowMic: true)
            let controls = width - WindowVoiceControlLayout.edgeInset - WindowVoiceControlLayout.hitSize
            precondition(draft.leading >= 12 && draft.width > 0)
            precondition(draft.leading + draft.width <= controls - 8, "Draft overlaps Cancel or mic.")
            if width >= 680 { precondition(draft.width == 520) }
            if width >= 816 { precondition(draft.leading + draft.width / 2 == width / 2) }

            let external = WindowVoiceControlLayout.draft(in: width, hasWindowMic: false)
            precondition(external.leading + external.width / 2 == width / 2)
        }
    }

    @MainActor private static func checkLabControl() async throws {
        let lab = LabModel()
        lab.selectDictation(.review)
        lab.selectSession(.disconnected)
        let control = LabControl()
        let nonce = UUID().uuidString
        let folder = URL.temporaryDirectory.appendingPathComponent(nonce, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        final class Window {
            var size = CGSize(width: 1280, height: 832)
        }
        let window = Window()
        let server = Task {
            await control.serve(nonce: nonce, directory: folder, lab: lab, windowReady: { $0 == window.size })
        }
        defer { server.cancel() }
        let input = folder.appendingPathComponent("lab-request.json")
        let output = folder.appendingPathComponent("lab-response.json")
        let id = UUID().uuidString
        func request(_ fields: [String: String]) throws {
            try JSONEncoder().encode(fields).write(to: input, options: .atomic)
        }
        func reply() -> [String: Any]? {
            try? JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any]
        }

        let seed = ["id": id, "scenario": "terminal.voice-long", "size": "compact"]
        try request(seed.merging(["nonce": UUID().uuidString]) { _, new in new })
        try await Task.sleep(for: .milliseconds(120))
        precondition(control.requestID == nil, "Discard a previous simulator launch's commands.")
        try request(seed.merging(["nonce": nonce]) { _, new in new })
        try await until { lab.voice.transcript == FixtureSpeechCapture.long }
        precondition(lab.session == .connected && lab.dictation == .hold && lab.size == .compact)
        let idle = ["window": LabFrame(CGRect(x: 0, y: 0, width: 680, height: 510)),
                    "actions": LabFrame(CGRect(x: 14, y: 14, width: 60, height: 60)),
                    "interrupt": LabFrame(CGRect(x: 534, y: 14, width: 60, height: 60)),
                    "end": LabFrame(CGRect(x: 606, y: 14, width: 60, height: 60)),
                    "mic": LabFrame(CGRect(x: 540, y: 370, width: 120, height: 120))]
        var active = idle
        active["cancel"] = LabFrame(CGRect(x: 540, y: 250, width: 120, height: 120))
        active["transcript"] = LabFrame(CGRect(x: 80, y: 171, width: 520, height: 168))
        precondition(!LabObservation(lab: lab, frames: active).matches(.long, in: lab))
        active["transcriptViewport"] = LabFrame(CGRect(x: 96, y: 171, width: 488, height: 152))
        control.observe(id: id, state: LabObservation(lab: lab, frames: idle))
        control.observe(id: "stale", state: LabObservation(lab: lab, frames: active))
        try await Task.sleep(for: .milliseconds(330))
        precondition(reply() == nil, "Stale or incomplete view bounds cannot acknowledge a new command.")
        control.observe(id: id, state: LabObservation(lab: lab, frames: active))
        try await Task.sleep(for: .milliseconds(330))
        precondition(reply() == nil, "A correctly laid-out view inside a stale native window is not ready.")
        window.size = CGSize(width: 680, height: 510)
        try await until { reply()?["id"] as? String == id }
        precondition(reply()?["ok"] as? Bool == true && reply()?["nonce"] as? String == nonce)
        let startup = reply()?["startup"] as? [String: Any]
        for key in ["initToServeMs", "serveToRequestMs", "applyMs"] {
            precondition((startup?[key] as? Int ?? -1) >= 0)
        }
        precondition((startup?["layoutMs"] as? Int ?? 0) >= 240)
        let body = try String(contentsOf: output, encoding: .utf8)
        precondition(!body.contains(FixtureSpeechCapture.partial))

        let cancel = UUID().uuidString
        try request(["nonce": nonce, "id": cancel, "action": "cancel"])
        try await until { lab.cancelRequest == cancel }
        precondition(lab.voice.hasText && lab.activatedCancel == nil, "The driver must wait for a mounted button.")
        lab.activateCancel("stale") { preconditionFailure("Stale activation") }
        lab.activateCancel(cancel) { lab.voice.stop() }
        lab.activateCancel(cancel) { preconditionFailure("Repeated activation") }
        precondition(lab.activatedCancel == cancel)
        control.observe(id: cancel, state: LabObservation(lab: lab, frames: idle))
        try await until { reply()?["id"] as? String == cancel }
        precondition(reply()?["ok"] as? Bool == true && !lab.voice.hasText && lab.output.isEmpty)
        precondition((reply()?["state"] as? [String: Any])?["deliveryAttempts"] as? Int == 0)
        precondition(reply()?["startup"] == nil, "Only the first reply reports launch timings.")
        server.cancel()
        await server.value

        let invalid = LabRequest(nonce: nonce, id: UUID().uuidString, scenario: nil, size: nil, action: "cancel")
        let rejection = await control.perform(invalid, in: lab)
        precondition(!rejection.ok && rejection.error != nil)
        let missing = LabRequest(nonce: nonce, id: UUID().uuidString, scenario: "terminal.voice-idle", size: "compact", action: nil)
        let timeout = await control.perform(missing, in: lab, timeout: .milliseconds(60))
        precondition(!timeout.ok && timeout.state.frames.isEmpty, "A missing layout must time out without reusing old frames.")

        lab.stageVoice(.long)
        try await until { lab.voice.hasText }
        let absent = LabRequest(nonce: nonce, id: UUID().uuidString, scenario: nil, size: nil, action: "cancel")
        let unhandled = await control.perform(absent, in: lab, timeout: .milliseconds(60))
        precondition(!unhandled.ok && lab.voice.hasText && lab.cancelRequest == nil)
        lab.activateCancel(absent.id) { preconditionFailure("Expired requests must not fire later.") }

        // The button was triggered, but a disconnected action left the controller active.
        let broken = LabRequest(nonce: nonce, id: UUID().uuidString, scenario: nil, size: nil, action: "cancel")
        let button = Task {
            try await until { lab.cancelRequest == broken.id }
            lab.activateCancel(broken.id) {}
            let sample = LabObservation(lab: lab, frames: active)
            control.observe(id: broken.id, state: sample)
        }
        let failed = await control.perform(broken, in: lab, timeout: .milliseconds(420))
        try await button.value
        precondition(!failed.ok && failed.state.activatedCancel == broken.id && lab.voice.hasText)

        for (name, expected) in [("partial", "listening"), ("preparing", "preparing"),
                                 ("denied", "unavailable"), ("listening", "listening"), ("idle", "idle")] {
            let step = LabRequest(nonce: nonce, id: UUID().uuidString, scenario: "terminal.voice-\(name)", size: "compact", action: nil)
            let preset = try step.apply(to: lab)
            try await until {
                let state = LabObservation(lab: lab, frames: name == "idle" ? idle : active)
                return state.capture == expected && state.hasText == (name == "partial") && state.matches(preset, in: lab)
            }
        }

        // Captures require the real countdown or acknowledged pulse, including its rendered bounds.
        func stage(_ name: String, text: String? = nil, progress: Double? = nil) throws -> VoiceScenario {
            try LabRequest(nonce: nonce, id: UUID().uuidString, scenario: name, size: "compact", action: nil,
                           text: text, progress: progress).apply(to: lab)
        }
        let sample = "Check the draft.\nKeep this line."
        let listening = try stage("terminal.voice-listening", text: sample)
        try await until { LabObservation(lab: lab, frames: active).matches(listening, in: lab) }
        precondition(lab.voice.transcript == sample)
        let metadata = try JSONEncoder().encode(LabObservation(lab: lab, frames: active))
        precondition(!String(decoding: metadata, as: UTF8.self).contains("Check the draft."))
        precondition((try? stage("terminal.voice-listening", progress: 0.5)) == nil)
        precondition((try? stage("terminal.voice-submit", text: "  ")) == nil)
        precondition((try? stage("terminal.voice-countdown", progress: 1.1)) == nil)

        // Explicit text wins even if it happens to match the scripted partial.
        let countdown = try stage("terminal.voice-countdown", text: FixtureSpeechCapture.partial, progress: 0)
        try await until { lab.voice.sendDeadline != nil }
        precondition(lab.voice.transcript == FixtureSpeechCapture.partial && lab.checkpoint?.progress == 0)
        var counting = active
        counting["countdown"] = active["transcript"]
        precondition(!LabObservation(lab: lab, frames: active).matches(countdown, in: lab))
        try await Task.sleep(for: .seconds(TerminalVoiceController.sendDelay + 0.2))
        precondition(LabObservation(lab: lab, frames: counting).matches(countdown, in: lab))

        let submit = try stage("terminal.voice-submit")
        var submitted = idle
        submitted["submitPulse"] = idle["window"]
        precondition(!LabObservation(lab: lab, frames: submitted).matches(submit, in: lab))
        try await until { lab.deliveryAttempts == 1 && lab.voice.targetID == nil }
        lab.clearVoiceFixture()
        precondition(!LabObservation(lab: lab, frames: idle).matches(submit, in: lab))
        precondition(LabObservation(lab: lab, frames: submitted).matches(submit, in: lab))
        precondition(lab.output == ["> " + FixtureSpeechCapture.full] && lab.checkpoint?.progress == 1)
        precondition((try? stage("codex.voice-submit")) == nil, "A plain window cannot confirm system glass.")
        let medium = try stage("terminal.voice-medium")
        try await until { LabObservation(lab: lab, frames: active).matches(medium, in: lab) }
        precondition(lab.checkpoint == nil && lab.deliveryAttempts == 0)

        let sessions: [(String, SessionState)] = [
            ("connecting", .connecting), ("disconnected", .disconnected), ("recovery", .recovery), ("pairing", .pairing)
        ]
        for (name, session) in sessions {
            let request = LabRequest(nonce: nonce, id: UUID().uuidString, scenario: "terminal.\(name)",
                                     size: "compact", action: nil)
            let preset = try request.apply(to: lab)
            precondition(lab.session == session && preset == .idle)
            precondition(!LabObservation(lab: lab, frames: idle).matches(preset, in: lab))
            var frames = session.showsRecovery ? idle.filter { $0.key == "window" } : idle
            let anchor = session.showsRecovery ? "recovery" : "connectionNotice"
            frames[anchor] = LabFrame(CGRect(x: 120, y: 165, width: 440, height: 180))
            precondition(LabObservation(lab: lab, frames: frames).matches(preset, in: lab))
        }

        func observation() -> LabRequest {
            LabRequest(nonce: nonce, id: UUID().uuidString, scenario: nil, size: nil, action: "observe-tap")
        }
        let unseeded = await control.perform(observation(), in: lab)
        precondition(!unseeded.ok, "Observing a tap requires a seeded probe.")
        let probe = LabRequest(nonce: nonce, id: UUID().uuidString, scenario: "terminal.voice-long",
                               size: "compact", action: nil, probe: "cancel")
        _ = try probe.apply(to: lab)
        try await until { lab.voice.hasText }
        let bypass = await control.perform(invalid, in: lab, timeout: .milliseconds(60))
        precondition(!bypass.ok && lab.cancelRequest == nil, "A tap probe must refuse synthetic activation.")
        lab.tap = LabTap(x: 490, y: 220)
        let miss = observation()
        let background = Task {
            try await until { control.requestID == miss.id }
            control.observe(id: miss.id, state: LabObservation(lab: lab, frames: active))
        }
        let missed = await control.perform(miss, in: lab)
        try await background.value
        precondition(missed.ok && missed.state.probeID == probe.id && missed.state.tap == lab.tap)
        precondition(missed.state.canCancel && missed.state.hasText && missed.state.activatedCancel == nil)

        let menu = LabRequest(nonce: nonce, id: UUID().uuidString, scenario: "terminal.voice-idle",
                              size: "compact", action: nil, probe: "actions")
        _ = try menu.apply(to: lab)
        precondition(lab.tap == nil && lab.probeID == menu.id && !lab.menuVisible && !missed.state.isCurrent(in: lab))
        let opened = observation()
        let popover = Task {
            try await until { control.requestID == opened.id }
            lab.tap = LabTap(x: 44, y: 44)
            control.observe(id: opened.id, state: LabObservation(lab: lab, frames: idle))
            try await Task.sleep(for: .milliseconds(60))
            lab.menuVisible = true
            control.observe(id: opened.id, state: LabObservation(lab: lab, frames: idle))
        }
        let observed = await control.perform(opened, in: lab)
        try await popover.value
        precondition(observed.ok && observed.state.menuVisible && observed.state.probeID == menu.id)
        let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(observed.state)) as? [String: Any]
        precondition(payload?["tap"] as? [String: Int] == ["x": 44, "y": 44])
        _ = try missing.apply(to: lab)
        precondition(lab.tap == nil && lab.probeID == nil)
        precondition(!LabObservation(lab: lab, frames: idle).matches(.idle, in: lab), "Wait for popover dismissal.")
        lab.menuVisible = false
        precondition(LabObservation(lab: lab, frames: idle).matches(.idle, in: lab))
    }

    @MainActor private static func until(seconds: Int = 2, _ ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(seconds))
        while !ready() {
            precondition(clock.now < deadline, "Fixture did not reach the expected state.")
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
