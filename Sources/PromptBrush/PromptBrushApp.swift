import SwiftUI

@main
struct PromptBrushApp: App {
    @StateObject private var state = AppState()

    init() {
        if CommandLine.arguments.contains("--selftest") {
            exit(SelfTest.run() ? 0 : 1)
        }
        // Running as a bare SPM executable (swift run) has no app bundle; promote
        // ourselves to a regular app so the window fronts and gets a Dock presence.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    var body: some Scene {
        WindowGroup("PromptBrush") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 1100, minHeight: 700)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Image…") { state.openImagePanel() }
                    .keyboardShortcut("o", modifiers: [.command])
                Button("Export Current…") { state.exportCurrentPanel() }
                    .keyboardShortcut("s", modifiers: [.command])
            }
        }
    }
}
