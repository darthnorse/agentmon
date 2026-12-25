import AgentMonCore
import SwiftUI

/// A conversation's newest rows, and earlier ones as the reader nears them. The stack is
/// not lazy: a `LazyVStack` guesses the heights of rows it has not built, and can come to
/// rest on an empty stretch past all of them.
struct MessageList: View {
    static let margins = (top: 4.0, bottom: 14.0)
    fileprivate static let spacing = 13.0

    let session: ConversationSession
    let fontSize: Double
    var openInTerminal: OpenInTerminal?
    @ScaledMetric private var scale = 1.0
    @State private var rows = Rows()
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isAtEnd = true
    /// The first row shown while the end is not in view.
    @State private var first: Entry.ID?
    @State private var newest = Rows.newest
    @State private var geometry: ListGeometry?
    @State private var isScrolling = false
    @State private var showsTasks = false
    @Environment(InputRouter.self) private var router

    private var look: TextLook { TextLook(size: fontSize * scale) }

    var body: some View {
        // Asked for its ideal size, the list would lay out all of its text.
        Color.clear.overlay { list }
            .overlay(alignment: .bottom) {
                ZStack {
                    if !isAtEnd {
                        Button(action: goToEnd) { Label("Latest", systemImage: "arrow.down") }
                            .buttonStyle(PillButtonStyle())
                            .padding(8)
                    }
                }
                .animates(.easeOut(duration: 0.15), value: isAtEnd)
            }
            // Behind the line and not on it, as it goes when the last task ends.
            .background(alignment: .bottom) {
                Color.clear.frame(height: Self.margins.bottom + look.height(ofLines: 1))
                    .popover(isPresented: $showsTasks, arrowEdge: popoverAboveEdge) {
                        TasksView(session: session, look: look).onDisappear { router.focusActive() }
                    }
            }
            .environment(\.isListCovered, showsTasks)
            .onChange(of: session.waiting.last?.id) { if $1 != nil { showsTasks = false } }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: Self.spacing) {
                let entries = rows.entries(session.items, from: first, newest: newest)
                if entries.count > 1 {
                    EarlierRows(
                        session: session, entries: entries.dropLast(), look: look, openInTerminal: openInTerminal
                    )
                    .equatable()
                }
                if let last = entries.last {
                    EntryRow(
                        session: session, entry: last,
                        isBeingWritten: session.isWorking && last.id == session.items.last?.id, look: look,
                        openInTerminal: openInTerminal
                    )
                    .id(last.id)
                }
                if let line {
                    Row { WorkingLine(text: line, isWorking: session.isWorking, look: look, onPress: showTasks) }
                }
                if session.state?.status == .ended {
                    Row { Ending(session: session, reason: reason, look: look) }
                }
            }
            .padding(.top, Self.margins.top)
            .padding(.bottom, Self.margins.bottom)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange {
            isScrolling = $1 != .idle
            keepPlace()
        }
        .onScrollGeometryChange(for: ListGeometry.self) {
            ListGeometry(
                offset: $0.visibleRect.minY, content: $0.contentSize.height, height: $0.containerSize.height,
                rows: rows.shown, earliest: session.items.first?.id, isLive: session.phase == .live,
                opened: [session.opened, Set(session.whole.keys)])
        } action: { old, new in
            geometryChanged(from: old, to: new)
        }
        .onChange(of: isTied) { keepPlace() }
    }

    /// To the end. SwiftUI unties it when the reader scrolls, and never by itself.
    private var isTied: Bool { position.edge == .bottom }

    private func goToEnd() {
        isAtEnd = true
        position.scrollTo(edge: .bottom)
    }

    private func geometryChanged(from old: ListGeometry, to new: ListGeometry) {
        geometry = new
        if new.rows.run != old.rows.run {
            goToEnd()
        } else if new.opened != old.opened {
            position.scrollTo(y: old.offset)
        } else if !isTied, new.rows.first != old.rows.first {
            position.scrollTo(y: old.offset + new.content - old.content)
        }
        keepPlace()
    }

    /// Later, for two reasons. SwiftUI says that the reader scrolls only after the first
    /// movement. And it leaves out reports after the first ones of an update, so that the
    /// geometry can be out of date: a tied list goes to its end whatever that says.
    private func keepPlace() {
        Task {
            guard let geometry else { return }
            if !isTied {
                isAtEnd = geometry.space < 20
                if isAtEnd, !isScrolling { goToEnd() }
            } else {
                position.scrollTo(edge: .bottom)
            }
            first = isAtEnd ? nil : rows.shown.first
            showEarlier(geometry)
        }
    }

    private func showEarlier(_ geometry: ListGeometry) {
        // One that is tied to its end is on its way there.
        let offset = isTied ? geometry.content - geometry.height : geometry.offset
        // Rows that just came are not laid out yet, and then the list is short.
        guard geometry.rows == rows.shown, offset < geometry.height else { return }
        guard let earlier = rows.earlier else { return session.loadEarlier() }
        // Can run twice before the rows are there.
        if isAtEnd { newest = rows.count + Rows.page } else { first = earlier }
    }

    /// What the agent does now, and nil unless it works.
    var working: String? { session.isWorking ? doing(session.items) ?? "Working" : nil }

    var line: String? {
        let parts = [working, session.state.flatMap { runningTasks($0.runningTasks.count) }].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var showTasks: (() -> Void)? {
        session.state?.tasks.isEmpty == false ? { showsTasks = true } : nil
    }

    /// Why the agent ended, unless a message says so already.
    var reason: String? {
        guard let state = session.state, state.status == .ended, !state.endedBecause.isEmpty else { return nil }
        let notice = session.items.last { $0.offer == .restart }
        return notice?.text.hasSuffix(state.endedBecause) == true ? nil : state.endedBecause
    }
}

private struct ListGeometry: Equatable {
    let offset, content, height: CGFloat
    let rows: Rows.Shown
    let earliest: Item.ID?
    let isLive: Bool
    /// Its change and that of the height come together only here.
    let opened: [Set<Item.ID>]

    /// Below what is in view.
    var space: CGFloat { content - offset - height }
}

/// In a view of their own, SwiftUI skips them while the last one grows.
private struct EarlierRows: View, Equatable {
    let session: ConversationSession
    let entries: ArraySlice<Entry>
    let look: TextLook
    let openInTerminal: OpenInTerminal?

    nonisolated static func == (one: Self, other: Self) -> Bool { one.entries == other.entries && one.look == other.look }

    var body: some View {
        VStack(spacing: MessageList.spacing) {
            ForEach(entries) { entry in
                EntryRow(session: session, entry: entry, isBeingWritten: false, look: look, openInTerminal: openInTerminal)
            }
        }
    }
}

private struct EntryRow: View {
    let session: ConversationSession
    let entry: Entry
    let isBeingWritten: Bool
    let look: TextLook
    let openInTerminal: OpenInTerminal?

    var body: some View {
        Row {
            EntryView(session: session, entry: entry, isBeingWritten: isBeingWritten, look: look)
            if case .message(let item) = entry, item.offer == .terminal { openInTerminal.padding(.top, 10) }
        }
    }
}
