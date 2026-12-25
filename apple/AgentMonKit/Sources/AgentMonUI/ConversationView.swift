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
    /// SwiftUI lays out all that are shown, so a conversation opens with few. Of earlier
    /// ones many come at once, as a list that glides stops when they do.
    static let newest = 20, page = 90

    struct Shown: Equatable {
        var first: Entry.ID?
        /// Another one when nothing is left of the rows before.
        var run = 0
    }

    private var known: Set<Entry.ID> = []
    private(set) var shown = Shown()
    private(set) var count = 0
    /// A page before the first one shown, and nil if there are none.
    private(set) var earlier: Entry.ID?

    /// From this one on, or else the newest.
    func entries(_ items: [Item], from first: Entry.ID? = nil, newest: Int = .max) -> ArraySlice<Entry> {
        let entries = AgentMonCore.entries(items).map { entry in
            guard case .activity(_, let steps) = entry, let old = steps.first(where: { known.contains($0.id) }) else {
                return entry
            }
            return .activity(id: old.id, steps)
        }
        let ids = Set(entries.map(\.id))
        if known.isDisjoint(with: ids) { shown.run += 1 }
        known = ids
        let start = first.flatMap { first in entries.firstIndex { $0.id == first } } ?? max(0, entries.count - newest)
        shown.first = entries.dropFirst(start).first?.id
        count = entries.count - start
        earlier = start > 0 ? entries[max(0, start - Self.page)].id : nil
        return entries[start...]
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
