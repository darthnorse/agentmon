import AgentMonUI
import SwiftUI

@main
struct AgentMonApp: App {
    init() { receiveNotifications() }

    var body: some Scene { AgentMonScene() }
}
