import AgentMonCore
import SwiftUI

/// What one session shows, in a tile or on a whole screen.
struct SessionWindow: View {
    let workspace: Workspace
    let ref: PaneRef
    let settings: AgentMonCore.Settings
    let isActive: Bool
    var isPreview = false
    var onClose: (() -> Void)?

    var body: some View {
        switch workspace.session(for: ref) {
        case .terminal(let session):
            TerminalPane(
                workspace: workspace, session: session, settings: settings, isActive: isActive, isPreview: isPreview,
                onClose: onClose)
        case .conversation(let session):
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(session.items) { Text($0.text) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
