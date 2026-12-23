@testable import AgentMonUI
import Testing

@MainActor @Test func rootViewBuilds() {
    _ = RootView().body
}
