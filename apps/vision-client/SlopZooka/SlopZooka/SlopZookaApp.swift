//
//  SlopZookaApp.swift
//  SlopZooka
//
//  Created by Sam Ragsdale on 3/22/26.
//

import SwiftUI

// Keep the launcher a window group so closing it leaves the other scenes
// running. Give both system launches and Open Launcher the same value.
enum LauncherIdentity: String, Codable { case main }

@main
struct SlopZookaApp: App {
    @UIApplicationDelegateAdaptor(WindowApplicationDelegate.self) private var appDelegate

    @State private var space = VoiceMagicSpace()
    @AppStorage("immersiveVoiceMagic") private var voiceMagic = false

    var body: some Scene {
        WindowGroup("Launcher", id: "launcher", for: LauncherIdentity.self) { _ in
            WindowScene(windows: appDelegate.windows, kind: .launcher) { ContentView() }
                .environment(\.voiceSpace, space)
                .environmentObject(appDelegate.voice)
        } defaultValue: { .main }
        .defaultSize(width: 910, height: 580)
        .windowStyle(.plain)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.presented)
        .handlesExternalEvents(matching: [LauncherWidgetProject.sceneMatch])

        WindowGroup("Ask SlopZooka", id: CoordinatorState.sceneID, for: String.self) { _ in
            WindowScene(windows: appDelegate.windows, kind: .coordinator) {
                CoordinatorView(state: appDelegate.windows.coordinator)
            }
            .environmentObject(appDelegate.voice)
        }
        .defaultSize(width: 520, height: 560)
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        WindowGroup("Terminal", id: "terminal", for: String.self) { sessionID in
            WindowScene(windows: appDelegate.windows, kind: .terminal, id: sessionID.wrappedValue) {
                TerminalWindowView(sessionID: sessionID.wrappedValue)
                    .environment(\.voiceSpace, voiceMagic ? space : nil)
            }
            .environmentObject(appDelegate.voice)
        }
        .defaultWindowPlacement { _, context in initialPlacement(.terminal, in: context) }
        .defaultSize(width: 1280, height: 832)
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        WindowGroup("Preview", id: "preview", for: String.self) { previewID in
            WindowScene(windows: appDelegate.windows, kind: .preview, id: previewID.wrappedValue) {
                BrowserWindowView(previewID: previewID.wrappedValue)
            }
        }
        .defaultSize(width: 1200, height: 820)
        .windowStyle(.plain)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        WindowGroup("Thread", id: "thread", for: String.self) { threadWindowID in
            WindowScene(windows: appDelegate.windows, kind: .thread, id: threadWindowID.wrappedValue) {
                ThreadWindowView(id: threadWindowID.wrappedValue)
                    .environmentObject(appDelegate.voice)
            }
        }
        .defaultWindowPlacement { _, context in initialPlacement(.thread, in: context) }
        .defaultSize(width: 900, height: 760)
        .defaultLaunchBehavior(.suppressed)

        ImmersiveSpace(id: ImmersiveWorkspaceState.sceneID) {
            ZStack {
                if voiceMagic { SpatialVoiceEffects(space: space) }
                ImmersiveWorkspaceScene(windows: appDelegate.windows)
                    .environment(\.voiceSpace, space)
                    .task { await space.track() }
            }
            .environmentObject(appDelegate.voice)
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)
    }
}

// This hint applies to new windows only. Leave ambiguous layouts to visionOS.
private func initialPlacement(_ kind: WindowRecord.Kind, in context: WindowPlacementContext) -> WindowPlacement {
    let launchers = context.windows.filter { $0.id == "launcher" && $0.phase == .active }
    guard launchers.count == 1, let launcher = launchers.first,
          !context.windows.contains(where: { $0.id == kind.rawValue }) else { return WindowPlacement() }
    return WindowPlacement(kind == .terminal ? .leading(launcher) : .trailing(launcher))
}
