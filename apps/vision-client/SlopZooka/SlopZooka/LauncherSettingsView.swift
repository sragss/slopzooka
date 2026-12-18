import SwiftUI

struct LauncherSettingsView: View {
    @EnvironmentObject private var workspace: ImmersiveWorkspaceState
    @EnvironmentObject private var voice: TerminalVoiceController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.voiceSpace) private var space
    @AppStorage("immersiveVoiceMagic") private var voiceMagic = false
    @AppStorage("wristCompact") private var compact = false
    @AppStorage("wristMenuHand") private var wrist: Wrist = .left
    @AppStorage(TerminalZoom.defaultStepsKey) private var defaultTerminalZoomSteps = TerminalZoom.initialDefaultSteps
    @AppStorage(TerminalKeyboard.optionAsMetaKey) private var optionAsMeta = false
    @AppStorage(ThreadApprovalObservation.chimeEnabledKey)
    private var threadApprovalChimeEnabled = ThreadApprovalObservation.chimeDefault

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Default terminal zoom", selection: $defaultTerminalZoomSteps) {
                        ForEach(TerminalZoom.stepRange, id: \.self) { steps in
                            Text("\(TerminalZoom.percent(steps: steps))%").tag(steps)
                        }
                    }
                    Toggle("Use Option as Meta", isOn: $optionAsMeta)
                } header: {
                    Text("Terminal")
                } footer: {
                    Text("Reset Zoom applies the saved default. Use Option as Meta for shortcuts like Option+B in Codex and Claude Code.")
                }
                Section {
                    Toggle("Spatial approval chime", isOn: $threadApprovalChimeEnabled)
                } header: {
                    Text("Threads")
                } footer: {
                    Text("Play a short sound from the chat window when a new approval request arrives.")
                }
                Section {
                    Text("Hold to talk · Release to send")
                    if voice.targetID != nil {
                        Button("Stop Voice Input", role: .destructive) { voice.stop() }
                    }
                } header: {
                    Text("Voice")
                } footer: {
                    Text("Pinch and hold the terminal microphone while speaking, then release. A two-second countdown gives you time to cancel with × before sending. Works in both windowed and immersive modes.")
                }
                Section {
                    ImmersiveWorkspaceControl()
                    Picker("Wrist", selection: $wrist) {
                        ForEach(Wrist.allCases, id: \.self) { wrist in
                            Text(wrist.rawValue.capitalized).tag(wrist)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Compact wrist menu", isOn: $compact)
                    Toggle("Voice Magic", isOn: $voiceMagic)
                    if voiceMagic, let space {
                        Picker("Effect", selection: Binding(get: { space.effect }, set: space.select)) {
                            ForEach(VoiceEffect.allCases, id: \.self) { style in
                                Label(style.rawValue, systemImage: style.symbol).tag(style)
                            }
                        }
                        .disabled(voice.targetID != nil)
                        VoiceParticlePickers(space: space)
                            .disabled(voice.targetID != nil)
                        Text(space.effect.instruction).font(.footnote)
                        Text(space.trackingNotice ?? "Allow hand tracking, pinch and hold the terminal mic, then speak. Release to send. Hold again within two seconds to recall.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if workspace.isTransitioning {
                        ProgressView("Updating immersive mode…")
                    }
                    if let error = workspace.error {
                        Text(error).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Immersive workspace")
                } footer: {
                    Text("Raise your chosen wrist to open the launcher or return to recent terminals. Your room stays visible. Other apps are hidden until you exit from your wrist or here.")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(width: 540, height: 560)
    }

}
