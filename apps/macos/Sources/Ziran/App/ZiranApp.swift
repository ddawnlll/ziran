// WHY: Minimal @main entry point stub so Wire + State + Look compile and test before full Views land.
// WHAT: ZiranApp entry struct hosting a WindowGroup placeholder.
// WHERE: App/ZiranApp.swift — expanded in Phase 4 with full MainWindow, MenuBarExtra, Settings, and Commands.
// INVARIANTS: Closing window or quitting never cancels remote agent turns.

import SwiftUI

@main
struct ZiranApp: App {
    @State private var appState = AppState()

    init() {
        ZiranFont.registerBundledFonts()
    }

    var body: some Scene {
        WindowGroup {
            Text("Ziran")
                .frame(minWidth: 900, minHeight: 620)
                .task {
                    await appState.bootstrap()
                }
        }
    }
}
