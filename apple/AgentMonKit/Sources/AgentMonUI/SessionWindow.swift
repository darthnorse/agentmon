import AgentMonCore
import SwiftUI

/// What one session shows, in a tile or on a whole screen.
struct SessionWindow: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef
    let isActive: Bool
    var isPreview = false
    var onClose: (() -> Void)?

    var body: some View {
        switch workspace.session(for: ref) {
        case .terminal(let session):
            TerminalPane(
                workspace: workspace, session: session, settings: app.settings, isActive: isActive, isPreview: isPreview,
                onClose: onClose)
        case .conversation:
            ConversationView(app: app, workspace: workspace, ref: ref, isPreview: isPreview, onClose: onClose)
        }
    }
}
