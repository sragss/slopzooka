import SwiftUI

private let voiceAccent = Color("AccentHighlight")

enum WindowVoiceControlLayout {
    static let hitSize: CGFloat = 120
    static let edgeInset: CGFloat = 20
}

struct TerminalVoiceButton: View {
    let id: String
    let isAvailable: Bool
    var mode: TerminalVoiceController.Mode = .terminal
    @EnvironmentObject private var voice: TerminalVoiceController
    @State private var showingPendingDraft = false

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
                    .modifier(VoicePinchHold(id: id, mode: mode, voice: voice))
                    .accessibilityHint("Hold to speak. Release to send in two seconds. Hold again to add more, or tap close to cancel.")
                    .accessibilityAction {
                        if voice.heldTargetID == id { voice.endHold(id) }
                        else { voice.beginHold(id, mode: mode) }
                    }
                    .opacity(isAvailable ? 1 : 0.45)
                    .disabled(!isAvailable || voice.isSubmitting || voice.needsRetry)
            }
        }
        .onChange(of: pendingTarget) { _, _ in showingPendingDraft = false }
    }
}

/// Track the original spatial input through release, even after its location leaves the mic.
private struct VoicePinchHold: ViewModifier {
    let id: String
    let mode: TerminalVoiceController.Mode
    let voice: TerminalVoiceController
    @State private var owner: SpatialEventCollection.Event.ID?
    @GestureState private var tracking = false

    func body(content: Content) -> some View {
        content.highPriorityGesture(
            SpatialEventGesture()
                .updating($tracking) { _, active, _ in active = true }
                .onChanged { events in
                    if owner == nil, let first = events.first(where: { $0.phase == .active }) {
                        owner = first.id
                        voice.beginHold(id, mode: mode)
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
        .buttonStyle(.plain)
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

/// All voice tasks share a centered glass draft; the microphone stays bottom right.
struct TerminalVoiceOverlay: ViewModifier {
    let id: String
    let isAvailable: Bool
    let canRename: Bool
    var mode: TerminalVoiceController.Mode = .terminal
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var submitSound = TerminalVoiceSubmitSound()
    @State private var submitPulse = false

    private var canCancel: Bool { voice.targetID == id && voice.mode == mode && !voice.isSubmitting }

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(voiceAccent.opacity(voice.captureState == .listening ? 0.8 : 0.3), lineWidth: 2)
                    .opacity(voice.targetID == id ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: voice.targetID == id)
                    .allowsHitTesting(false)
            }
            .overlay {
                // Keep the glass surface mounted at its centered geometry. Only
                // opacity changes; closing never presents/dismisses glass from
                // the microphone's interaction origin.
                TerminalVoiceDraft(id: id, transcriptOnly: mode.usesWindowMicrophone && voice.mode != .rename)
                    .transaction { $0.animation = nil }
                    .frame(maxWidth: 520)
                    .padding(20)
                    .opacity(voice.targetID == id ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: voice.targetID == id)
                    .allowsHitTesting(voice.targetID == id)
                    .accessibilityHidden(voice.targetID != id)
            }
            .overlay(alignment: .bottomTrailing) {
                if mode.usesWindowMicrophone {
                    VStack(spacing: 0) {
                        VoiceDraftCancelButton(isVisible: canCancel) {
                            if canCancel { voice.stop() }
                        }
                        TerminalVoiceButton(id: id, isAvailable: isAvailable, mode: mode)
                    }
                    .fixedSize()
                    .padding(WindowVoiceControlLayout.edgeInset)
                }
            }
            .onChange(of: voice.mode == .rename ? canRename : isAvailable) { _, available in
                if !available { voice.targetUnavailable(id) }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(voiceAccent, lineWidth: 4)
                    .opacity(submitPulse ? 0.8 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: submitPulse ? 0.1 : 0.28), value: submitPulse)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onChange(of: voice.lastSubmission) { _, command in
                guard let command, command.targetID == id else { return }
                submitSound.play(commandID: command.commandID)
                submitPulse = true
            }
            .task(id: submitPulse) {
                guard submitPulse else { return }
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
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var retainedTranscript = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if voice.mode == .rename {
                Text("Name this \(voice.renameTarget.rawValue)").font(.title2.weight(.semibold))
            }
            if !transcriptOnly { statusRow }
            VoiceTranscript(text: hasVisibleText ? visibleTranscript : placeholder, isPlaceholder: !hasVisibleText)
                .frame(height: transcriptOnly ? 136 : (voice.mode == .rename || voice.mode == .draft ? 148 : 80))
            if transcriptOnly, voice.targetID == id, let issue = voice.dictationIssue {
                Text(issue).font(.caption)
            }
            // Recognition handoffs briefly pass through idle/preparing. They are
            // still part of the hold, and never expose a separate Send action.
            if voice.mode != nil && (!voice.usesHoldToTalk || voice.needsRetry) {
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
        .padding(16)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            if voice.targetID == id, let deadline = voice.sendDeadline {
                TimelineView(.animation) { context in
                    let progress = min(1, max(0, 1 - deadline.timeIntervalSince(context.date) / TerminalVoiceController.sendDelay))
                    RoundedRectangle(cornerRadius: 20)
                        .trim(from: 0, to: progress)
                        .stroke(voiceAccent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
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
    private var visibleTranscript: String { voice.targetID == id ? draft : retainedTranscript }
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
    @State private var fadesTop = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(text)
                        .foregroundStyle(isPlaceholder ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    Color.clear.frame(height: 1).id("latest-words").accessibilityHidden(true)
                }
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 1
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
