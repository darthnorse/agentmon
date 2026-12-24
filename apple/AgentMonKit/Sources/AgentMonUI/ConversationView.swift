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
            + Composer.minHeight
    }
}

/// Whether text that is added at the end keeps the end in view.
func follows(wasAtBottom: Bool, isDragging: Bool) -> Bool { wasAtBottom && !isDragging }

struct MessageList: View {
    static let margins = (top: 4.0, bottom: 14.0)

    let session: ConversationSession
    let fontSize: Double
    var isPreview = false
    @ScaledMetric private var scale = 1.0
    @State private var rows = Rows()
    /// Of the message at the top, which stays there when older ones come before it.
    @State private var position = ScrollPosition(idType: Entry.ID.self, edge: .bottom)
    @State private var isAtBottom = true
    @State private var isNearTop = false
    @State private var isDragging = false

    private var look: TextLook { TextLook(size: fontSize * scale) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 13) {
                ForEach(rows.entries(session.items)) { entry in
                    Row {
                        EntryView(
                            session: session, entry: entry,
                            isBeingWritten: session.isWorking && entry.id == session.items.last?.id, look: look)
                    }
                }
                if let working { Row { WorkingLine(text: working, look: look) } }
                if session.state?.status == .ended {
                    Row { Ending(session: session, reason: reason, look: look) }
                }
            }
            .scrollTargetLayout()
            .padding(.top, Self.margins.top)
            .padding(.bottom, Self.margins.bottom)
        }
        .scrollPosition($position, anchor: .top)
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { isDragging = $1 == .interacting }
        .onScrollGeometryChange(for: End.self) {
            End(space: $0.contentSize.height - $0.visibleRect.maxY, heights: [$0.contentSize.height, $0.containerSize.height])
        } action: { old, new in
            // On a Mac the end is lost at some changes of size, even with an anchor for
            // them and though the space given here is 0.
            if new.heights != old.heights, follows(wasAtBottom: isAtBottom, isDragging: isDragging) {
                position.scrollTo(edge: .bottom)
            } else {
                isAtBottom = new.space < 20
            }
        }
        .onScrollGeometryChange(for: CGFloat?.self) {
            let isNear = $0.visibleRect.minY < $0.containerSize.height
            // Messages that just came are not laid out yet, and then it is empty.
            return isNear && $0.contentSize.height > Self.margins.top + Self.margins.bottom ? $0.contentSize.height : nil
        } action: { _, height in
            isNearTop = height != nil
            // Older messages are at the top at first, and pushed above it at once.
            Task { loadEarlier() }
        }
        .onChange(of: session.phase) { loadEarlier() }
        .onChange(of: session.items.first?.id) { _, first in
            // They all joined the first activity, so the list is no taller.
            if rows.first != first { loadEarlier() }
        }
        .overlay(alignment: .bottom) {
            ZStack {
                if !isAtBottom, !isPreview {
                    Button { position.scrollTo(edge: .bottom) } label: { Label("Latest", systemImage: "arrow.down") }
                        .buttonStyle(PillButtonStyle())
                        .padding(8)
                }
            }
            .animates(.easeOut(duration: 0.15), value: isAtBottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadEarlier() {
        if isNearTop, !isPreview { session.loadEarlier() }
    }

    /// What the agent does now, and nil unless it works.
    var working: String? { session.isWorking ? doing(session.items) ?? "Working" : nil }

    /// Why the agent ended, unless a message says so already.
    var reason: String? {
        guard let state = session.state, state.status == .ended, !state.endedBecause.isEmpty else { return nil }
        let notice = session.items.last { $0.offer == .restart }
        return notice?.text.hasSuffix(state.endedBecause) == true ? nil : state.endedBecause
    }
}

private struct End: Equatable {
    /// Between what is shown and the end of the list.
    let space: CGFloat
    let heights: [CGFloat]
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
private struct Row<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
    }
}

private struct WorkingLine: View {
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

private struct Ending: View {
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
