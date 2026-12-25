import AgentMonCore
import SwiftUI

/// What one session shows, in a tile or on a whole screen.
struct SessionWindow: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef
    var onClose: (() -> Void)?

    var body: some View {
        switch workspace.session(for: ref) {
        case .terminal(let session):
            TerminalPane(workspace: workspace, session: session, settings: app.settings, onClose: onClose)
        case .conversation(let session):
            ConversationView(app: app, workspace: workspace, session: session, onClose: onClose)
        }
    }
}
