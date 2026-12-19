import ARKit
import RealityKit
import UIKit

/// Use ARKit for articulation and RealityKit for the displayed hand location.
/// A window presentation can move the two origins relative to one another.
struct TrackedHand {
    let skeleton: HandSkeleton
    let transform: float4x4
}

@MainActor
final class HandReference {
    let index: AnchorEntity
    let wrist: AnchorEntity
    private var reportedIndex = false
    private let tipDot: ModelEntity
    private let wristDot: ModelEntity

    init(_ side: AnchoringComponent.Target.Chirality) {
        index = AnchorEntity(.hand(side, location: .indexFingerTip), trackingMode: .continuous)
        wrist = AnchorEntity(.hand(side, location: .wrist), trackingMode: .continuous)
        let green = UnlitMaterial(color: .green, applyPostProcessToneMap: false)
        tipDot = ModelEntity(mesh: .generateSphere(radius: 0.007), materials: [green])
        wristDot = ModelEntity(mesh: .generateSphere(radius: 0.009), materials: [green])
        index.addChild(tipDot)
        wrist.addChild(wristDot)
        tipDot.isEnabled = false
        wristDot.isEnabled = false
    }

    func sample(_ hand: HandAnchor?, in room: Entity, guides: Bool, authorized: Bool) -> TrackedHand? {
        tipDot.isEnabled = guides
        wristDot.isEnabled = guides
        guard let hand, hand.isTracked, let skeleton = hand.handSkeleton else { return nil }
        var matrix = hand.originFromAnchorTransform
        if authorized {
            let tip = skeleton.joint(.indexFingerTip)
            let point = matrix * tip.anchorFromJointTransform.columns.3
            let offset = tip.isTracked ? delta(index, from: point, in: room) : nil
            if offset != nil && !reportedIndex {
                reportedIndex = true
                AppLog("wrist").info("tracking.index.available", [:])
            }
            if let correction = offset ?? delta(wrist, from: matrix.columns.3, in: room) {
                matrix.columns.3 += SIMD4(correction, 0)
            }
        }
        return TrackedHand(skeleton: skeleton, transform: matrix)
    }

    private func delta(_ anchor: AnchorEntity, from point: SIMD4<Float>, in room: Entity) -> SIMD3<Float>? {
        guard anchor.isAnchored else { return nil }
        let position = anchor.position(relativeTo: room)
        // A private or unresolved anchor may report identity. Never snap to the floor.
        guard simd_length_squared(position) > 0.0001 else { return nil }
        let offset = position - SIMD3(point.x, point.y, point.z)
        return simd_length(offset) < 0.5 ? offset : nil
    }
}

/// Draw the ARKit sample in room coordinates, independent of the menu's
/// transform. No colliders, input targets, pose history, or disk writes.
@MainActor
final class HandGuides {
    let root = Entity()
    private let measured: Strokes
    private let estimated: Strokes
    private let reference: Strokes
    private let pinch: Strokes

    init() {
        measured = Strokes(root, color: .cyan, capacity: 120)
        estimated = Strokes(root, color: .systemOrange, capacity: 120)
        reference = Strokes(root, color: .white, capacity: 8)
        pinch = Strokes(root, color: .systemPink, capacity: 12)
    }

    /// Every path is ordered from the arm toward the fingertips.
    private static let chains: [[HandSkeleton.JointName]] = [
        [.forearmArm, .forearmWrist, .wrist],
        [.wrist, .thumbKnuckle, .thumbIntermediateBase, .thumbIntermediateTip, .thumbTip],
        [.wrist, .indexFingerMetacarpal, .indexFingerKnuckle, .indexFingerIntermediateBase, .indexFingerIntermediateTip, .indexFingerTip],
        [.wrist, .middleFingerMetacarpal, .middleFingerKnuckle, .middleFingerIntermediateBase, .middleFingerIntermediateTip, .middleFingerTip],
        [.wrist, .ringFingerMetacarpal, .ringFingerKnuckle, .ringFingerIntermediateBase, .ringFingerIntermediateTip, .ringFingerTip],
        [.wrist, .littleFingerMetacarpal, .littleFingerKnuckle, .littleFingerIntermediateBase, .littleFingerIntermediateTip, .littleFingerTip]
    ]

    func begin() {
        measured.clear()
        estimated.clear()
        reference.clear()
        pinch.clear()
    }

    func draw(_ sample: TrackedHand?, orb: SIMD3<Float>?) {
        guard let sample else { return }
        let skeleton = sample.skeleton
        let transform = sample.transform
        let wrist = transform.columns.3
        reference.dot([wrist.x, wrist.y, wrist.z], radius: 0.006)
        for chain in Self.chains {
            var prior: (point: SIMD3<Float>, tracked: Bool)?
            for name in chain {
                let joint = skeleton.joint(name)
                let position = transform * joint.anchorFromJointTransform.columns.3
                let point = SIMD3<Float>(position.x, position.y, position.z)
                let tracked = joint.isTracked
                if let prior {
                    segment(prior.point, point, tracked: prior.tracked && tracked, arm: name == .forearmWrist)
                }
                if name == .indexFingerTip || name == .thumbTip {
                    (tracked ? pinch : estimated).dot(point, radius: 0.005)
                    if let orb { pinch.line(point, orb, radius: 0.0014) }
                }
                prior = (point, tracked)
            }
        }
    }

    private func segment(_ a: SIMD3<Float>, _ b: SIMD3<Float>, tracked: Bool, arm: Bool = false) {
        let batch = tracked ? measured : estimated
        batch.line(a, b, radius: arm ? 0.003 : 0.0016)
        batch.dot(b, radius: 0.003)
    }

    func finish(wrist: SIMD3<Float>?, controls: SIMD3<Float>?) {
        if let wrist, let controls {
            reference.line(wrist, controls, radius: 0.0011)
            reference.dot(controls, radius: 0.004)
        }
        measured.flush()
        estimated.flush()
        reference.flush()
        pinch.flush()
    }

    #if targetEnvironment(simulator)
    /// A known asymmetric pose so a mirrored hand or doubled transform is visible.
    func fixture(wrist: SIMD3<Float>) {
        reference.dot(wrist, radius: 0.006)
        segment(wrist + [-0.15, -0.12, -0.06], wrist, tracked: true, arm: true)
        for i in 0..<5 {
            let offset = Float(i - 2) * 0.019
            var start = wrist
            for j in 0..<4 {
                let length: Float = [0.074, 0.036, 0.024, 0.018][j]
                let spread = j == 0 ? offset : offset * 0.16
                let end = start + SIMD3<Float>(0.6 * length + spread, 0.8 * length - spread, -0.008)
                segment(start, end, tracked: i != 4 || j != 3)
                start = end
            }
            if i < 2 { pinch.dot(start, radius: 0.005) }
        }
    }
    #endif

    /// One instance buffer per color. Thin ellipsoids taper into the joint dots.
    @MainActor
    private final class Strokes {
        private let model: ModelEntity
        private let data: LowLevelInstanceData?
        private var matrices: [float4x4] = []

        init(_ root: Entity, color: UIColor, capacity: Int) {
            data = try? LowLevelInstanceData(instanceCount: capacity)
            let mesh = MeshResource.generateSphere(radius: 1)
            var material = UnlitMaterial(color: color, applyPostProcessToneMap: false)
            material.blending = .transparent(opacity: .init(floatLiteral: 0.76))
            material.writesDepth = false
            model = ModelEntity(mesh: mesh, materials: [material])
            model.isEnabled = false
            guard let data, let component = try? MeshInstancesComponent(mesh: mesh, instances: data) else { return }
            model.components.set(component)
            matrices.reserveCapacity(capacity)
            root.addChild(model)
        }

        func clear() { matrices.removeAll(keepingCapacity: true) }

        func dot(_ point: SIMD3<Float>, radius: Float) {
            guard simd_length_squared(point).isFinite else { return }
            matrices.append(Transform(scale: .init(repeating: radius), rotation: simd_quatf(real: 1, imag: .zero), translation: point).matrix)
        }

        func line(_ a: SIMD3<Float>, _ b: SIMD3<Float>, radius: Float) {
            let delta = b - a
            let length = simd_length(delta)
            guard length > 0.0005, length < 0.6 else { return }
            matrices.append(Transform(scale: [radius, length / 2, radius],
                rotation: simd_quatf(from: [0, 1, 0], to: delta / length), translation: (a + b) * 0.5).matrix)
        }

        func flush() {
            model.isEnabled = !matrices.isEmpty
            guard model.isEnabled else { return }
            data?.replaceMutableTransforms { buffer in
                for i in buffer.indices {
                    buffer[i] = i < matrices.count ? matrices[i] : float4x4(diagonal: [0, 0, 0, 1])
                }
            }
        }
    }
}
