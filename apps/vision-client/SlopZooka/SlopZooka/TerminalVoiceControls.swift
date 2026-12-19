import SwiftUI

@MainActor
final class VoicePinch {
    var hand: Chirality?
    private(set) var generation: UInt64 = 0

    func begin(_ side: Chirality?) {
        generation &+= 1
        hand = side
    }
}

extension EnvironmentValues {
    @Entry var voicePinch: VoicePinch?
    @Entry var voiceCue = "terminal-voice-submit"
}

private let voiceAccent = Color("AccentHighlight")

struct TerminalVoiceButton: View {
    let id: String
    let isAvailable: Bool
    var mode: TerminalVoiceController.Mode = .terminal
    var hints: [String] = []
    @EnvironmentObject private var voice: TerminalVoiceController
    @State private var showingPendingDraft = false

    private var canHold: Bool { isAvailable || voice.heldTargetID == id }
    private var pendingTarget: String? { voice.pendingDeliveryTarget(excluding: id) }

    var body: some View {
        Group {
            if let pendingTarget {
                VoiceInputButton(voice: voice, id: pendingTarget, label: "Resolve pending dictation") {
                    showingPendingDraft = true
                }
                .accessibilityHint("Review dictation from another window.")
                .popover(isPresented: $showingPendingDraft) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pending dictation from another window").font(.headline)
                        TerminalVoiceDraft(id: pendingTarget)
                    }
                    .frame(width: 440)
                    .padding(16)
                }
            } else {
                VoiceInputButton(voice: voice, id: id, label: "Hold to dictate") {}
                    .modifier(VoicePinchHold(id: id, mode: mode, hints: hints, voice: voice))
                    .accessibilityHint("Hold to speak. Release to send in two seconds. Hold again to add more, or tap close to cancel.")
                    .accessibilityAction {
                        if voice.heldTargetID == id { voice.endHold(id) }
                        else { voice.beginHold(id, mode: mode, hints: hints) }
                    }
                    .opacity(canHold ? 1 : 0.45)
                    .disabled(!canHold || voice.isSubmitting || voice.needsRetry)
            }
        }
        .onChange(of: pendingTarget) { _, _ in showingPendingDraft = false }
    }
}

/// Track the original spatial input through release, even after its location leaves the mic.
struct VoicePinchHold: ViewModifier {
    let id: String
    let mode: TerminalVoiceController.Mode
    let hints: [String]
    let voice: TerminalVoiceController
    @Environment(\.voicePinch) private var pinch
    @State private var owner: SpatialEventCollection.Event.ID?
    @GestureState private var tracking = false

    func body(content: Content) -> some View {
        content.highPriorityGesture(
            SpatialEventGesture()
                .updating($tracking) { _, active, _ in active = true }
                .onChanged { events in
                    if owner == nil, let first = events.first(where: { $0.phase == .active }) {
                        owner = first.id
                        voice.beginHold(id, mode: mode, hints: hints)
                        if mode == .terminal && voice.heldTargetID == id {
                            pinch?.begin(first.chirality)
                        }
                    } else if mode == .terminal, voice.heldTargetID == id, pinch?.hand == nil,
                              let event = events.first(where: { $0.id == owner && $0.phase == .active }) {
                        pinch?.hand = event.chirality
                    }
                    finish(events)
                }
                .onEnded { events in
                    finish(events)
                    cancel()
                }
        )
        .onChange(of: tracking) { _, active in if !active { cancel() } }
    }

    private func finish(_ events: SpatialEventCollection) {
        guard let owner, let event = events.first(where: { $0.id == owner }) else { return }
        switch event.phase {
        case .ended:
            self.owner = nil
            voice.endHold(id)
        case .cancelled: cancel()
        default: break
        }
    }

    private func cancel() {
        guard owner != nil else { return }
        owner = nil
        voice.interruptHold(id)
    }
}

/// Shared microphone control for terminal input and native composition.
struct VoiceInputButton: View {
    @ObservedObject var voice: TerminalVoiceController
    let id: String
    let label: String
    let action: () -> Void

    var body: some View {
        VoiceControlButton(label: label, action: action) {
            VoiceOrb(isSelected: voice.targetID == id,
                isListening: voice.targetID == id && voice.captureState == .listening,
                isBusy: voice.targetID == id && (voice.isSubmitting || voice.captureState == .preparing || voice.captureState == .finishing),
                meter: voice.audioMeter)
        }
        .accessibilityValue(voice.targetID == id ? voice.statusText : "Off")
    }
}

/// Shared glass, hover feedback and pinch target for the mic and its companion Stop control.
struct VoiceControlButton<Content: View>: View {
    let label: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            content()
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 88, height: 88)
                .glassBackgroundEffect(in: Circle())
                .frame(width: WindowVoiceControlLayout.hitSize, height: WindowVoiceControlLayout.hitSize)
                .contentShape(.interaction, Circle())
        }
        #if TERMINAL_LAB && targetEnvironment(simulator)
        .modifier(LabVoiceStyle())
        #else
        .buttonStyle(.plain)
        #endif
        .buttonBorderShape(.circle)
        .contentShape(.hoverEffect, Circle())
        .hoverEffect(.lift)
        .accessibilityLabel(label)
    }
}

/// Match the microphone’s face and hit area. Keep the glass mounted so only opacity animates.
struct VoiceDraftCancelButton: View {
    let isVisible: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VoiceControlButton(label: "Cancel voice input and discard draft", action: action) {
            Image(systemName: "xmark").accessibilityHidden(true)
        }
        .opacity(isVisible ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isVisible)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
        #if TERMINAL_LAB && targetEnvironment(simulator)
        .environment(\.labVoiceTarget, isVisible ? "cancel" : nil)
        #endif
    }
}

/// Foreground content only; visionOS owns the button's glass material and lighting.
/// Listening motion follows microphone energy inside a fixed hit area.
private struct VoiceOrb: View {
    let isSelected: Bool
    let isListening: Bool
    let isBusy: Bool
    let meter: VoiceAudioMeter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isBusy {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                    let angle = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 1) * 360
                    Circle().trim(from: 0.12, to: 0.85)
                        .stroke(voiceAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .frame(width: 28, height: 28)
                        .rotationEffect(.degrees(angle))
                }
            } else if isListening {
                VoiceWaveform(meter: meter)
            } else {
                Image(systemName: "mic.fill")
                    .foregroundStyle(isSelected ? voiceAccent : .white)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct VoiceWaveform: View {
    @ObservedObject var meter: VoiceAudioMeter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { _ in
            let levels = reduceMotion ? meter.levels : meter.displayLevels(at: ProcessInfo.processInfo.systemUptime)
            HStack(spacing: 4) {
                ForEach(levels.indices, id: \.self) { index in
                    Capsule().fill(voiceAccent)
                        .frame(width: 4, height: 6 + 28 * levels[index])
                }
            }
            .frame(width: 40, height: 40)
        }
    }
}

/// The glass draft stays centered wherever it clears the window controls.
struct TerminalVoiceOverlay: ViewModifier {
    let id: String
    let isAvailable: Bool
    let canRename: Bool
    var mode: TerminalVoiceController.Mode = .terminal
    var hints: [String] = []
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.voiceCue) private var cue
    @State private var submitSound = TerminalVoiceSubmitSound()
    @State private var submitPulse = false
    #if TERMINAL_LAB
    @Environment(\.labVoiceCheckpoint) private var checkpoint
    #endif

    private var paused: String? { voice.targetID == id ? nil : voice.pausedDraft(id, mode: mode) }
    private var showsDraft: Bool { voice.targetID == id || paused != nil }
    private var canCancel: Bool { paused != nil || (voice.targetID == id && voice.mode == mode && !voice.isSubmitting) }

    func body(content: Content) -> some View {
        content
            .overlay {
                WindowAttentionBorder(color: voiceAccent.opacity(voice.captureState == .listening ? 0.8 : 0.3), lineWidth: 2)
                    .opacity(voice.targetID == id ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: voice.targetID == id)
            }
            .overlay {
                GeometryReader { geometry in
                    let draft = WindowVoiceControlLayout.draft(in: geometry.size.width, hasWindowMic: mode.usesWindowMicrophone)
                    // Keep the glass mounted and fade it in place.
                    TerminalVoiceDraft(id: id, transcriptOnly: mode.usesWindowMicrophone && (paused != nil || voice.mode != .rename),
                                       pausedText: paused)
                        .transaction { $0.animation = nil }
                        .frame(width: draft.width)
                        .offset(z: showsDraft && mode.usesWindowMicrophone ? 36 : 0)
                        .padding(.leading, draft.leading)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, WindowVoiceControlLayout.edgeInset)
                        .opacity(showsDraft ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: showsDraft)
                }
                .allowsHitTesting(showsDraft)
                .accessibilityHidden(!showsDraft)
            }
            .overlay(alignment: .bottomTrailing) {
                if mode.usesWindowMicrophone {
                    VStack(spacing: 0) {
                        VoiceDraftCancelButton(isVisible: canCancel) {
                            if canCancel { voice.cancelWindowDraft(id, mode: mode) }
                        }
                        TerminalVoiceButton(id: id, isAvailable: isAvailable, mode: mode, hints: hints)
                            #if TERMINAL_LAB && targetEnvironment(simulator)
                            .environment(\.labVoiceTarget, "mic")
                            #endif
                    }
                    .fixedSize()
                    .padding(WindowVoiceControlLayout.edgeInset)
                }
            }
            .onChange(of: voice.mode == .rename ? canRename : isAvailable) { _, available in
                voice.connectionChanged(id, available: available)
            }
            .overlay {
                WindowAttentionBorder(color: voiceAccent, lineWidth: 4)
                    #if TERMINAL_LAB
                    .labTerminalBounds("submitPulse", visible: submitPulse)
                    .opacity(checkpoint?.progress ?? 1)
                    #endif
                    .opacity(submitPulse ? 0.8 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: submitPulse ? 0.1 : 0.28), value: submitPulse)
            }
            .onChange(of: voice.lastSubmission) { _, command in
                guard let command, command.targetID == id else { return }
                submitPulse = true
                #if TERMINAL_LAB
                if checkpoint?.effect == .submit { return }
                #endif
                submitSound.play(commandID: command.commandID, cue: cue)
            }
            #if TERMINAL_LAB
            .onChange(of: checkpoint) { _, _ in submitPulse = false }
            .onChange(of: voice.targetID) { _, target in
                if target == id && checkpoint?.effect == .submit { submitPulse = false }
            }
            #endif
            .task(id: submitPulse) {
                guard submitPulse else { return }
                #if TERMINAL_LAB
                if checkpoint?.effect == .submit { return }
                #endif
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
                submitPulse = false
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background || (phase == .inactive && voice.mode == .rename) { voice.targetUnavailable(id) }
            }
            .onDisappear { voice.targetUnavailable(id) }
    }
}

private struct TerminalVoiceDraft: View {
    let id: String
    var transcriptOnly = false
    var pausedText: String?
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var retainedTranscript = ""
    private let inset: CGFloat = 16
    private let draftShape = AppCorners.surface
    #if TERMINAL_LAB
    @Environment(\.labVoiceCheckpoint) private var checkpoint
    #endif
    private let countdownStroke = StrokeStyle(lineWidth: 2, lineCap: .round)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if pausedText == nil, voice.mode == .rename {
                Text("Name this \(voice.renameTarget.rawValue)").font(.title2.weight(.semibold))
            }
            if !transcriptOnly { statusRow }
            // In the compact draft the inset scrolls away with the first line.
            // Keep the fading viewport flush with the glass and the card height fixed.
            VoiceTranscript(text: hasVisibleText ? visibleTranscript : placeholder, isPlaceholder: !hasVisibleText,
                            topInset: transcriptOnly ? inset : 0)
                #if TERMINAL_LAB
                .labTerminalBounds("transcriptViewport", visible: voice.targetID == id)
                #endif
                .frame(height: transcriptOnly ? 136 + inset : (voice.mode == .rename || voice.mode == .draft ? 148 : 80))
            if pausedText != nil {
                Text("Draft paused. Hold this mic to continue.").font(.caption)
            } else if transcriptOnly, voice.targetID == id, let issue = voice.dictationIssue {
                Text(issue).font(.caption)
            }
            // Recognition handoffs briefly pass through idle/preparing. They are
            // still part of the hold, and never expose a separate Send action.
            if pausedText == nil, voice.mode != nil && (!voice.usesHoldToTalk || voice.needsRetry) {
                HStack {
                    Spacer()
                    if voice.canResume && !voice.usesHoldToTalk {
                        Button("Resume") { voice.resume() }
                    }
                    Button(voice.mode == .rename ? "Save Name" : (voice.needsRetry ? "Retry" : "Send")) {
                        if voice.targetID == id { voice.send() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(voice.targetID != id || !voice.canSend)
                }
                .buttonStyle(.bordered)
            }
        }
        .onChange(of: voice.transcript) { _, _ in
            if voice.targetID == id { retainedTranscript = draft }
        }
        .task(id: voice.targetID == id) {
            guard voice.targetID != id else { return }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            retainedTranscript = ""
        }
        .padding(transcriptOnly ? [.horizontal, .bottom] : .all, inset)
        .glassBackgroundEffect(in: draftShape)
        #if TERMINAL_LAB
        .labTerminalBounds("transcript", visible: voice.targetID == id)
        #endif
        .overlay {
            if voice.targetID == id, let deadline = voice.sendDeadline {
                TimelineView(.animation) { context in
                    let progress = countdownProgress(deadline: deadline, now: context.date)
                    // Inset before trimming so the whole stroke stays inside the glass.
                    draftShape
                        .inset(by: countdownStroke.lineWidth / 2)
                        .trim(from: 0, to: progress)
                        .stroke(voiceAccent, style: countdownStroke)
                        #if TERMINAL_LAB
                        .labTerminalBounds("countdown")
                        #endif
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    private func countdownProgress(deadline: Date, now: Date) -> Double {
        #if TERMINAL_LAB
        if let checkpoint, checkpoint.effect == .countdown { return checkpoint.progress }
        #endif
        return min(1, max(0, 1 - deadline.timeIntervalSince(now) / TerminalVoiceController.sendDelay))
    }

    private var statusRow: some View {
        let status = visibleStatusText
        return HStack {
            ZStack(alignment: .leading) {
                if !status.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "mic.fill")
                            .foregroundStyle(voice.captureState == .listening ? voiceAccent : .secondary)
                            .accessibilityHidden(true)
                        if let deadline = voice.sendDeadline {
                            TimelineView(.periodic(from: .now, by: 0.1)) { context in
                                Text("Sending in \(max(1, Int(ceil(deadline.timeIntervalSince(context.date)))))s")
                                    .font(.caption)
                            }
                        } else {
                            Text(status).font(.caption)
                        }
                    }
                    .id(status)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: status)
            Button("Cancel", systemImage: "xmark") {
                if voice.targetID == id { voice.stop() }
            }
            .labelStyle(.iconOnly)
            .disabled(voice.targetID != id || voice.isSubmitting)
            .accessibilityLabel("Cancel voice input and discard draft")
        }
    }

    // stop() clears voice state immediately. Keep the last words and terminal
    // card height steady while the now-inert surface fades out.
    private var visibleTranscript: String { pausedText ?? (voice.targetID == id ? draft : retainedTranscript) }
    private var hasVisibleText: Bool { !visibleTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var visibleStatusText: String {
        guard voice.targetID == id else { return "" }
        if !voice.isSubmitting && voice.sendDeadline == nil && voice.error == nil {
            switch voice.captureState {
            case .idle, .finishing: return ""
            default: break
            }
        }
        return voice.statusText
    }

    private var placeholder: String {
        if voice.mode == .rename { return "Say a name. A short pause saves it with dashes between words." }
        return "Speak naturally."
    }

    private var draft: String {
        voice.mode == .rename ? WindowName.normalized(voice.transcript) : voice.transcript
    }
}

/// Content growth follows the last line without animating behind live speech.
/// Short drafts stay top aligned; only text clipped above the viewport fades.
struct VoiceTranscript: View {
    let text: String
    let isPlaceholder: Bool
    var topInset: CGFloat = 0
    @State private var fadesTop = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text)
                    .foregroundStyle(isPlaceholder ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    #if TERMINAL_LAB
                    .labTerminalBounds(fadesTop ? "fadedText" : "plainText", visible: !isPlaceholder)
                    #endif
                    .id("latest-words")
                    .padding(.top, topInset)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                // The leading padding scrolls away before the first line does.
                geometry.contentOffset.y + geometry.contentInsets.top > topInset + 1
            } action: { _, clipped in fadesTop = clipped }
            .onChange(of: text) { _, _ in proxy.scrollTo("latest-words", anchor: .bottom) }
            .mask {
                LinearGradient(stops: [
                    .init(color: fadesTop ? .clear : .black, location: 0),
                    .init(color: .black, location: 0.18),
                    .init(color: .black, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

extension TerminalVoiceController {
    var dictationIssue: String? {
        if let error { return error }
        switch captureState {
        case .failed(let message), .unavailable(let message): return message
        default: return nil
        }
    }
}
