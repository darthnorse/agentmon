import AgentMonCore
import SwiftUI

/// What one session shows, in a tile or on a whole screen.
struct SessionWindow: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef
    @Environment(SessionManager.self) private var manager

    var body: some View {
        @Bindable var manager = manager
        switch workspace.session(for: ref) {
        case .terminal(let session):
            TerminalPane(
                workspace: workspace, session: session, settings: app.settings, progress: manager.progress(of: ref),
                onClose: close
            )
            .onWindowClick { workspace.activate(ref, takesKeyboard: $0.isPlain, takesSize: $0.isPlain && $0.isOver) }
            .picksFiles(from: $manager.fileSources[ref]) { workspace.attach($0, to: ref) }
        case .conversation(let session):
            ConversationView(
                app: app, workspace: workspace, session: session, progress: manager.progress(of: ref), onClose: close)
        }
    }

    private func close() { workspace.close(ref) }
}
