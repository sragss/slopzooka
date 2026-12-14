import CoreGraphics
import Foundation

@main
struct LabModelChecks {
    @MainActor static func main() async throws {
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
        try await until { lab.voice.sendDeadline != nil }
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
        lab.voice.send()
        try await until { lab.voice.targetID == nil && !lab.voice.isSubmitting }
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
