import AgentMonCore
import SwiftUI

/// One conversation: its messages, and the box to write in.
struct ConversationView: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef
    var isPreview = false
    var onClose: (() -> Void)?

    var body: some View {
        if let session = workspace.conversation(for: ref) {
            VStack(spacing: 0) {
                MessageList(session: session, fontSize: app.settings.conversationFontSize, isPreview: isPreview)
                    .overlay { PaneCondition(phase: session.phase, onClose: onClose) }
                    .id(ObjectIdentifier(session))
                // The text view is in one place only.
                if !isPreview { Composer(app: app, workspace: workspace, ref: ref) }
            }
            .onFileDrop { workspace.attach($0, to: ref, typed: false) }
        }
    }

    /// Room for eight lines of text above the message box.
    static func minHeight(fontSize: Double) -> CGFloat {
        MessageList.margins.top + TextLook(size: fontSize).height(ofLines: 8) + MessageList.margins.bottom
            + Composer.minHeight(fontSize: fontSize)
    }
}

/// An activity is known by its first step, which is another one once older steps
/// have joined it. This keeps the id it was first shown with, as the place in the
/// list goes by it.
final class Rows {
    private var shown: Set<Entry.ID> = []
    private(set) var first: Entry.ID?

    func entries(_ items: [Item]) -> [Entry] {
        let entries = AgentMonCore.entries(items).map { entry in
            guard case .activity(_, let steps) = entry, let known = steps.first(where: { shown.contains($0.id) }) else {
                return entry
            }
            return .activity(id: known.id, steps)
        }
        shown = Set(entries.map(\.id))
        first = entries.first?.id
        return entries
    }
}

/// One view as wide as the list. SwiftUI would else count the views of all rows at
/// every change, and scroll sideways to the edge of one that is narrower.
struct Row<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
    }
}

struct WorkingLine: View {
    let text: String
    let look: TextLook

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(state: .working, size: 8).frame(width: look.size)
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: look.size - 1))
        .foregroundStyle(Palette.working)
    }
}

struct Ending: View {
    let session: ConversationSession
    let reason: String?
    let look: TextLook

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reason { Notice(text: reason, look: look) }
            Button("Start again") { session.restart() }
                .buttonStyle(PillButtonStyle())
                .disabled(session.phase != .live)
        }
    }
}
