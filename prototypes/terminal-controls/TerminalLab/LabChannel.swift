import CoreGraphics
import Foundation
import Observation

/// The simulator driver sends one request at a time. A new launch nonce prevents
/// a previous build's request in the same app container from being replayed.
struct LabRequest: Decodable {
    let nonce: String
    let id: String
    let scenario: String?
    let size: String?
    let action: String?
    var probe: String?
    var text: String?
    var progress: Double?
    var repos: Int?
    var width: Int?
}

struct LabFrame: Encodable, Equatable {
    let x, y, width, height: CGFloat
    init(_ rect: CGRect) {
        x = rect.minX
        y = rect.minY
        width = rect.width
        height = rect.height
    }
}

// Monotonic durations only. The Mac and the simulator need not share a clock.
struct LabStartup: Encodable {
    let initToServeMs, serveToRequestMs, applyMs, layoutMs: Int

    init(initialized: ContinuousClock.Instant, serving: ContinuousClock.Instant,
         received: ContinuousClock.Instant, applied: ContinuousClock.Instant) {
        let ready = ContinuousClock.now
        initToServeMs = Int((serving - initialized) / .milliseconds(1))
        serveToRequestMs = Int((received - serving) / .milliseconds(1))
        applyMs = Int((applied - received) / .milliseconds(1))
        layoutMs = Int((ready - applied) / .milliseconds(1))
    }
}

struct LabReply<State: Encodable>: Encodable {
    let nonce, id: String
    let ok: Bool
    let error: String?
    let state: State
    let startup: LabStartup?
}

@MainActor @Observable
final class LabChannel<State: Equatable & Encodable> {
    private(set) var requestID: String?
    @ObservationIgnored private var rendered: State?

    func observe(id: String?, state: State) {
        if id == requestID { rendered = state }
    }

    func serve(nonce: String, directory: URL,
               handle: (LabRequest, ContinuousClock.Instant?) async -> LabReply<State>) async {
        var firstServe: ContinuousClock.Instant? = .now
        let input = directory.appendingPathComponent("lab-request.json")
        let output = directory.appendingPathComponent("lab-response.json")
        while !Task.isCancelled {
            // The runner usually posts its first request before the scene appears.
            guard let data = try? Data(contentsOf: input),
                  let request = try? JSONDecoder().decode(LabRequest.self, from: data),
                  request.nonce == nonce, UUID(uuidString: request.id) != nil, request.id != requestID else {
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            let reply = await handle(request, firstServe)
            firstServe = nil
            guard !Task.isCancelled else { return }
            do {
                try JSONEncoder().encode(reply).write(to: output, options: .atomic)
            } catch {
                AppLog("terminal-lab").error("reply.write.failed", [:])
            }
        }
    }

    func measure(_ request: LabRequest, initialized: ContinuousClock.Instant, firstServe: ContinuousClock.Instant?,
                 timeout: Duration = .seconds(5), missing: @autoclosure () -> State,
                 stage: () throws -> (State) -> Bool) async -> LabReply<State> {
        let received = ContinuousClock.now
        var applied = received
        func reply(error: String? = nil) -> LabReply<State> {
            LabReply(nonce: request.nonce, id: request.id, ok: error == nil, error: error,
                     state: rendered ?? missing(),
                     startup: firstServe.map {
                         LabStartup(initialized: initialized, serving: $0, received: received, applied: applied)
                     })
        }

        rendered = nil
        requestID = request.id
        let ready: (State) -> Bool
        do { ready = try stage() }
        catch { return reply(error: error.localizedDescription) }
        applied = .now

        // SwiftUI may deliver intermediate frames before the view has settled.
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var previous: State?
        var changed = clock.now
        while clock.now < deadline && !Task.isCancelled {
            if let sample = rendered, ready(sample) {
                if previous != sample {
                    previous = sample
                    changed = clock.now
                } else if clock.now - changed >= .milliseconds(240) {
                    return reply()
                }
            } else {
                previous = nil
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return reply(error: "Timed out waiting for the requested state and layout.")
    }
}
