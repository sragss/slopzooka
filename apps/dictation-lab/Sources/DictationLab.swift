import SwiftUI

@main struct DictationLab: App {
    init() { NativeDiagnostics.shared.enableDictationLogging() }

    var body: some Scene {
        WindowGroup { ComparisonView() }
            .defaultSize(width: 1320, height: 660)
            .windowResizability(.contentSize)
    }
}

struct ComparisonView: View {
    @Environment(\.scenePhase) private var phase
    @State private var lab = Comparison()
    @State private var showVocabulary = false

    var body: some View {
        @Bindable var lab = lab
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Dictation Lab").font(.largeTitle.bold())
                Spacer()
                Label("On device  ·  English", systemImage: "lock.fill").foregroundStyle(.secondary)
            }
            HStack(spacing: 20) {
                Toggle("Hints", isOn: $lab.useHints).fixedSize()
                Button(lab.hasSnapshot ? "Thread terms" : "View terms") { showVocabulary = true }
                    .popover(isPresented: $showVocabulary) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(lab.hasSnapshot ? "Thread snapshot" : "Test vocabulary").font(.title2.bold())
                            Text(lab.vocabulary).textSelection(.enabled)
                            Text("Apple Dictation takes vocabulary hints. SpeechTranscriber receives them, but may ignore them. Whisper uses the first 24. Parakeet has no hints.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.padding(24).frame(width: 540)
                    }
                TextField("Project names and terms, separated by commas", text: $lab.vocabulary)
                    .textFieldStyle(.roundedBorder)
                    .disabled(!lab.useHints)
            }
            .disabled(lab.busy || lab.recording)
            HStack(spacing: 16) {
                ForEach(Engine.allCases, id: \.self) { engine in
                    result(engine)
                }
            }
            HStack(spacing: 16) {
                Button {
                    if lab.recording { lab.finish() } else { Task { await lab.start() } }
                } label: {
                    Label(lab.recording ? "Stop" : lab.hasTake ? "New take" : "Record",
                          systemImage: lab.recording ? "stop.fill" : "mic.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(lab.recording ? .red : .blue)
                .disabled(lab.busy || lab.warming)
                Text(String(format: "%.1f s", lab.elapsed)).monospacedDigit()
                Text(lab.warming ? "Preparing on-device models…" : lab.message).foregroundStyle(.secondary)
                Spacer()
                Button("Rerun") { lab.compare() }.disabled(!lab.hasTake || lab.busy)
                Button("Clear") { lab.clear() }.disabled(!lab.hasTake && !lab.recording)
            }
        }
        .padding(32)
        .frame(width: 1320, height: 660)
        .task {
            while !Task.isCancelled {
                lab.importHints()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .task { await lab.prepareSpeech() }
        .task {
            await lab.prepare()
            #if targetEnvironment(simulator) && DEBUG
            lab.loadSampleIfRequested()
            #endif
        }
        .onChange(of: phase) { _, value in if value == .background { lab.clear() } }
        .onDisappear { lab.clear() }
    }

    private func result(_ engine: Engine) -> some View {
        let reading = lab.readings[engine] ?? Reading()
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(engine.rawValue).font(.title2.bold()).minimumScaleFactor(0.8)
                Spacer()
                if reading.seconds != nil {
                    Text(reading.status == "Final" ? "Final" : "Check").font(.headline)
                } else if lab.recording {
                    Text(reading.first == nil ? "Listening" : "Live").foregroundStyle(.mint)
                } else if lab.busy {
                    Text("Finishing…").font(.caption)
                }
            }
            Text(engine == .apple ? "Apple · vocabulary" : engine == .progressive ? "Apple · SpeechAnalyzer" : engine == .whisper ? "Small.en · Q5" : "TDT v3 · Q4 · no hints")
                .font(.subheadline).foregroundStyle(.secondary)
            if let first = reading.first {
                Text(String(format: "First %.2f s · %d updates", first, reading.changes))
                    .font(.subheadline).monospacedDigit()
            } else if !reading.replay && lab.hasTake {
                Text("No live words").foregroundStyle(.orange)
            }
            if let seconds = reading.seconds, reading.status == "Final" {
                Text(String(format: reading.replay ? "Rerun %.2f s" : "After stop %.2f s", seconds))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if reading.text.isEmpty {
                            Text(engine == .progressive && reading.status == "Ready" ? lab.progressiveStatus : reading.status).foregroundStyle(.secondary)
                        } else {
                            Text(reading.text).font(.title3).id("draft")
                            if reading.seconds != nil && reading.status != "Final" {
                                Text(reading.status).foregroundStyle(.orange)
                            }
                            if !reading.lastLive.isEmpty && reading.lastLive != reading.text {
                                Text("At stop").font(.headline)
                                Text(reading.lastLive).foregroundStyle(.secondary)
                            }
                        }
                        if engine != .parakeet && lab.hasTake {
                            Text(lab.runLabel).font(.caption).foregroundStyle(.secondary)
                        }
                        if let old = lab.previous[engine] {
                            Divider()
                            Text("Previous run").font(.headline)
                            Text(old.text.isEmpty ? old.status : old.text)
                            if engine != .parakeet { Text(lab.previousLabel).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .onChange(of: reading.text) { _, _ in
                    proxy.scrollTo("draft", anchor: lab.recording ? .bottom : .top)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.black.opacity(0.18), in: AppCorners.surface)
    }
}
