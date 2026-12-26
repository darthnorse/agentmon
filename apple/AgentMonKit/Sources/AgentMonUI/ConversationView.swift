import AgentMonCore
import SwiftUI
import Synchronization

/// One conversation: its messages, and the box to write in.
struct ConversationView: View {
    let app: AppModel
    let workspace: Workspace
    let session: ConversationSession
    var progress: String?
    var onClose: (() -> Void)?
    @Environment(InputRouter.self) private var router

    var body: some View {
        VStack(spacing: 0) {
            MessageList(
                session: session, fontSize: app.settings.conversationFontSize,
                openInTerminal: OpenInTerminal(app: app, ref: session.ref)
            )
            .overlay {
                if !isOutOfDate { PaneCondition(phase: session.phase, progress: progress, onClose: onClose) }
            }
            .id(ObjectIdentifier(session))
            .overlay(alignment: .bottom) { CommandList(choices: CommandChoices(workspace: workspace, ref: session.ref)) }
            .onWindowClick { click in
                let wasActive = workspace.active == session.ref
                select(click)
                if wasActive, click.isPlain, !click.pressesControl { router.closeOnScreenKeyboard() }
            }
            if isOutOfDate {
                Later {
                    Text("Reconnecting… This may be out of date.")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Palette.working)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                }
            }
            Composer(app: app, workspace: workspace, session: session, isSwitching: progress != nil)
                .onWindowClick(select)
        }
        .onFileDrop { workspace.attach($0, to: session.ref) }
    }

    private var isOutOfDate: Bool { progress == nil && session.phase == .reconnecting }

    private func select(_ click: WindowClick) { workspace.activate(session.ref, takesKeyboard: click.isPlain) }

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

    /// The rows from the first in view on, as that one can go: an allowed request joins
    /// the activity before it.
    struct Reading {
        let offset: CGFloat
        let rows: ArraySlice<RowTops.Row>
    }

    let tops = RowTops()
    var reading: Reading?
    /// The offset at the end when the reader took hold of the list there, or last scrolled to it.
    /// They leave it by going up from here, and not when text moves it away. Text that they
    /// follow does not change it: iOS takes a pull past the end back when the finger is lifted.
    var end: CGFloat = 0
    private var known: Set<Entry.ID> = []
    /// The first one, and how many there are.
    private(set) var shown: Entry.ID?
    private(set) var count = 0
    /// A page before the first one shown, and nil if there are none.
    private(set) var earlier: Entry.ID?

    /// From this one on, or if it is gone, from a page before what is read. Else the newest.
    func entries(_ items: [Item], from first: Entry.ID? = nil, newest: Int = .max) -> ArraySlice<Entry> {
        let entries = AgentMonCore.entries(items).map { entry in
            guard case .activity(_, let steps) = entry, let old = steps.first(where: { known.contains($0.id) }) else {
                return entry
            }
            return .activity(id: old.id, steps)
        }
        known = Set(entries.map(\.id))
        func index(_ id: Entry.ID) -> Int? { entries.firstIndex { $0.id == id } }
        func beforeReading() -> Int? {
            reading?.rows.lazy.compactMap { index($0.id) }.first.map { max(0, $0 - Self.page) }
        }
        let start = first.flatMap { index($0) ?? beforeReading() } ?? max(0, entries.count - newest)
        shown = entries.dropFirst(start).first?.id
        count = entries.count - start
        earlier = start > 0 ? entries[max(0, start - Self.page)].id : nil
        return entries[start...]
    }
}

/// Where the rows are in their stack. A `Layout` may be asked on any thread.
final class RowTops: Sendable {
    typealias Row = (id: Entry.ID, top: CGFloat)

    private let rows = Mutex<[Row]>([])

    var all: [Row] {
        get { rows.withLock { $0 } }
        set { rows.withLock { $0 = newValue } }
    }

    subscript(id: Entry.ID) -> CGFloat? { all.first { $0.id == id }?.top }
}

/// A `VStack` that tells where its rows are.
struct RowStack: Layout {
    struct RowID: LayoutValueKey { static let defaultValue: Entry.ID? = nil }

    let spacing: CGFloat
    let tops: RowTops

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = ProposedViewSize(width: proposal.width, height: nil)
        let heights = subviews.map { $0.sizeThatFits(row).height }
        return CGSize(
            width: proposal.width ?? 0, height: heights.reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let row = ProposedViewSize(width: bounds.width, height: nil)
        var top: CGFloat = 0
        var rows: [RowTops.Row] = []
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + top), proposal: row)
            if let id = subview[RowID.self] { rows.append((id, top)) }
            top += subview.sizeThatFits(row).height + spacing
        }
        tops.all = rows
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

/// That the agent works, and how many tasks run in the background.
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
