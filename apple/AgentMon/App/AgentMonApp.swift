import AgentMonUI
import SwiftUI

@main
struct AgentMonApp: App {
    var body: some Scene {
        #if os(macOS)
            // A single window: closing it quits, which gives the sessions' sizes
            // back. In a group its connections would outlive it.
            Window("AgentMon", id: "main") {
                RootView()
            }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1440, height: 900)
        #else
            WindowGroup {
                RootView()
            }
        #endif
    }
}
