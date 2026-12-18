//
//  SlopZookaApp.swift
//  SlopZooka
//
//  Created by Sam Ragsdale on 3/22/26.
//

import SwiftUI

@main
struct SlopZookaApp: App {
    @UIApplicationDelegateAdaptor(WindowApplicationDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Launcher", id: "launcher") {
            WindowScene(windows: appDelegate.windows, kind: .launcher) { ContentView() }
                .environmentObject(appDelegate.voice)
        }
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
            }
            .environmentObject(appDelegate.voice)
        }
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
        .defaultSize(width: 900, height: 760)
        .defaultLaunchBehavior(.suppressed)

        ImmersiveSpace(id: ImmersiveWorkspaceState.sceneID) {
            ImmersiveWorkspaceScene(windows: appDelegate.windows)
        }
        .immersionStyle(selection: .constant(.mixed), in: .mixed)
    }
}
