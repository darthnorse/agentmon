import AgentMonCore
import SwiftUI

/// A conversation's newest rows, and earlier ones as the reader nears them. The stack is
/// not lazy: a `LazyVStack` guesses the heights of rows it has not built, and can come to
/// rest on an empty stretch past all of them.
struct MessageList: View {
    static let margins = (top: 4.0, bottom: 28.0)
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
    @Environment(\.coveredHeight) private var covered

    private var look: TextLook { TextLook(size: fontSize * scale) }
    /// The room it takes at the end, with the margin.
    private var lastLine: CGFloat { Self.margins.bottom + look.height(ofLines: 1) }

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
                Color.clear.frame(height: lastLine)
                    .popover(isPresented: $showsTasks, arrowEdge: popoverAboveEdge) {
                        TasksView(session: session, look: look).onDisappear { router.focusActive() }
                    }
            }
            .environment(\.isListCovered, showsTasks)
            .onChange(of: session.waiting.last?.id) { if $1 != nil { showsTasks = false } }
    }

    private var list: some View {
        ScrollView {
            RowStack(spacing: Self.spacing, tops: rows.tops) {
                ForEach(rows.entries(session.items, from: first, newest: newest)) { entry in
                    EntryRow(
                        session: session, entry: entry,
                        isBeingWritten: session.isWorking && entry.id == session.items.last?.id, look: look,
                        openInTerminal: openInTerminal
                    )
                    .equatable()
                    .layoutValue(key: RowStack.RowID.self, value: entry.id)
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
                offset: $0.visibleRect.minY + covered, content: $0.contentSize.height,
                height: $0.containerSize.height,
                first: rows.shown, earliest: session.items.first?.id, isLive: session.phase == .live,
                opened: [session.opened, Set(session.whole.keys)])
        } action: { old, new in
            geometryChanged(from: old, to: new)
        }
        .onChange(of: isTied) { keepPlace() }
        .onChange(of: session.isSending) { if $1 { goToEnd() } }
    }

    /// To the end. SwiftUI unties it when the reader scrolls, and never by itself.
    private var isTied: Bool { position.edge == .bottom }

    private func goToEnd() {
        isAtEnd = true
        position.scrollTo(edge: .bottom)
    }

    /// What is read stays where it is, whatever changes around it.
    private func geometryChanged(from old: ListGeometry, to new: ListGeometry) {
        geometry = new
        let hasOpened = new.opened != old.opened
        if hasOpened { isAtEnd = new.space < lastLine }
        if isTied, !hasOpened {
            read(at: new.content - new.height)
        } else if let reading = rows.reading, let row = reading.rows.first(where: { rows.tops[$0.id] != nil }),
            let top = rows.tops[row.id]
        {
            let hasMoved = hasOpened || top != row.top
            if !hasMoved, new.offset != old.offset {
                read(at: new.offset)
                if new.space < lastLine, old.space >= lastLine { rows.end = new.offset + new.space }
            } else {
                let offset = reading.offset + top - row.top
                rows.reading = Rows.Reading(offset: offset, rows: rows.tops.all.drop { $0.id != row.id })
                rows.end += top - row.top
                if hasMoved { position.scrollTo(y: offset) }
            }
        } else {
            goToEnd()
        }
        keepPlace()
    }

    private func read(at offset: CGFloat) {
        let all = rows.tops.all
        let first = all.lastIndex { $0.top + Self.margins.top - Self.spacing <= offset } ?? 0
        rows.reading = Rows.Reading(offset: offset, rows: all[first...])
    }

    /// Later, for two reasons. SwiftUI says that the reader scrolls only after the first
    /// movement. And it leaves out reports after the first ones of an update, so that the
    /// geometry can be out of date: a tied list goes to its end whatever that says.
    private func keepPlace() {
        Task {
            guard let geometry else { return }
            if isTied { rows.end = geometry.offset + geometry.space }
            if isTied || geometry.space < lastLine {
                isAtEnd = true
            } else if geometry.offset < rows.end - lastLine {
                isAtEnd = false
            }
            if isAtEnd, isTied || !isScrolling { position.scrollTo(edge: .bottom) }
            first = isAtEnd ? nil : rows.shown
            showEarlier(geometry)
        }
    }

    private func showEarlier(_ geometry: ListGeometry) {
        // One that is tied to its end is on its way there.
        let offset = isTied ? geometry.content - geometry.height : geometry.offset
        // Rows that just came are not laid out yet, and then the list is short.
        guard geometry.first == rows.shown, offset < geometry.height else { return }
        guard let earlier = rows.earlier else { return session.loadEarlier() }
        // Can run twice before the rows are there.
        if isAtEnd { newest = rows.count + Rows.page } else { first = earlier }
    }

    var line: String? {
        let parts = [session.isWorking ? "Working" : nil, session.state.flatMap { runningTasks($0.runningTasks.count) }].compactMap(\.self)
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

extension View {
    /// This much of its top is behind a bar and beyond. A list goes on there, and all else
    /// starts below it.
    func covered(_ height: CGFloat) -> some View { modifier(Covered(height: height)) }
}

/// Animates the height itself, as a list reckons with the one that it is told: in each frame
/// that is then the one that it has.
private struct Covered: ViewModifier, Animatable {
    var height: CGFloat

    nonisolated var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    func body(content: Content) -> some View {
        content.safeAreaPadding(.top, height).environment(\.coveredHeight, height)
    }
}

extension EnvironmentValues {
    /// Told to a list, as its insets also have the gap above a few messages.
    @Entry fileprivate var coveredHeight: CGFloat = 0
}

private struct ListGeometry: Equatable {
    let offset, content, height: CGFloat
    let first: Entry.ID?
    let earliest: Item.ID?
    let isLive: Bool
    /// Its change and that of the height come together only here.
    let opened: [Set<Item.ID>]

    /// Below what is in view.
    var space: CGFloat { content - offset - height }
}

/// SwiftUI skips those that are the same, while the last one grows.
private struct EntryRow: View, Equatable {
    let session: ConversationSession
    let entry: Entry
    let isBeingWritten: Bool
    let look: TextLook
    let openInTerminal: OpenInTerminal?

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.entry == other.entry && one.isBeingWritten == other.isBeingWritten && one.look == other.look
    }

    var body: some View {
        Row {
            EntryView(session: session, entry: entry, isBeingWritten: isBeingWritten, look: look)
            if case .message(let item) = entry, item.offer == .terminal { openInTerminal.padding(.top, 10) }
        }
    }
}
