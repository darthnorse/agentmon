import AgentMonCore
import SwiftUI

/// One conversation: its messages, and the box to write in.
struct ConversationView: View {
    let app: AppModel
    let workspace: Workspace
    let session: ConversationSession
    var progress: String?
    var onClose: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            MessageList(
                session: session, fontSize: app.settings.conversationFontSize,
                openInTerminal: OpenInTerminal(app: app, ref: session.ref)
            )
            .overlay { PaneCondition(phase: session.phase, progress: progress, onClose: onClose) }
            .id(ObjectIdentifier(session))
            .overlay(alignment: .bottom) { CommandList(choices: CommandChoices(workspace: workspace, ref: session.ref)) }
            Composer(app: app, workspace: workspace, session: session, isSwitching: progress != nil)
        }
        .onFileDrop { workspace.attach($0, to: session.ref) }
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

/// What the agent does now, and how many tasks run in the background.
struct WorkingLine: View {
    let text: String
    /// Else only tasks run.
    let isWorking: Bool
    let look: TextLook
    /// Nil if there are no tasks to show.
    let onPress: (() -> Void)?

    var body: some View {
        if let onPress {
            Button(action: onPress) { line.contentShape(.rect) }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the background tasks")
        } else {
            line
        }
    }

    private var line: some View {
        HStack(spacing: 8) {
            Group {
                if isWorking {
                    StatusDot(state: .working, size: 8)
                } else {
                    Image(systemName: "ellipsis").accessibilityHidden(true)
                }
            }
            .frame(width: look.size)
            Text(text).lineLimit(1).truncationMode(.middle)
            if onPress != nil { Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true) }
        }
        .font(.system(size: look.size - 1))
        .foregroundStyle(isWorking ? Palette.working : Palette.secondaryText)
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
