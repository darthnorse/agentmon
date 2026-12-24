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
        case .conversation(let session):
            VStack(spacing: 0) {
                ConversationList(session: session, fontSize: app.settings.conversationFontSize)
                // The text view is in one place only.
                if !isPreview { Composer(app: app, workspace: workspace, ref: ref) }
            }
            .onFileDrop { workspace.attach($0, to: ref, typed: false) }
        }
    }
}

private struct ConversationList: View {
    let session: ConversationSession
    let fontSize: Double
    @ScaledMetric private var scale = 1.0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 13) {
                ForEach(entries(session.items)) { entry in
                    EntryView(
                        session: session, entry: entry,
                        isBeingWritten: session.state?.status == .working && entry.id == session.items.last?.id,
                        look: TextLook(size: fontSize * scale))
                }
            }
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(EdgeInsets(top: 4, leading: 16, bottom: 14, trailing: 16))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
