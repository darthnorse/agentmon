import AgentMonCore
import SwiftUI

/// A conversation's rows, which stay where the reader has them: at the end while text
/// comes, and else at what is being read. SwiftUI alone does not do this, as a
/// `LazyVStack` guesses the heights of rows it has not built, and can come to rest on an
/// empty stretch past all of them.
struct MessageList: View {
    static let margins = (top: 4.0, bottom: 14.0)
    private static let spacing = 13.0
    private static let end = "end of the list"

    let session: ConversationSession
    let fontSize: Double
    var openInTerminal: OpenInTerminal?
    @ScaledMetric private var scale = 1.0
    @State private var rows = Rows()
    @State private var position = ScrollPosition(idType: Entry.ID.self, edge: .bottom)
    @State private var request = ScrollRequest.made
    @State private var reader = Reader()
    @State private var isDragging = false
    @State private var stackID = 0
    @State private var showsTasks = false
    @Environment(InputRouter.self) private var router

    private var look: TextLook { TextLook(size: fontSize * scale) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: Self.spacing) {
                ForEach(rows.entries(session.items)) { entry in
                    Row {
                        EntryView(
                            session: session, entry: entry,
                            isBeingWritten: session.isWorking && entry.id == session.items.last?.id, look: look)
                        if case .message(let item) = entry, item.offer == .terminal { openInTerminal.padding(.top, 10) }
                    }
                }
                if let line {
                    Row { WorkingLine(text: line, isWorking: session.isWorking, look: look, onPress: showTasks) }
                }
                if session.state?.status == .ended {
                    Row { Ending(session: session, reason: reason, look: look) }
                }
                Color.clear.frame(height: Self.margins.bottom - Self.spacing).id(Self.end)
            }
            .scrollTargetLayout()
            .id(stackID)
            .padding(.top, Self.margins.top)
        }
        .scrollPosition($position, anchor: .top)
        .defaultScrollAnchor(.bottom, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { isDragging = $1 == .interacting }
        .onScrollGeometryChange(for: ListGeometry.self) {
            ListGeometry(
                offset: $0.visibleRect.minY, content: $0.contentSize.height, height: $0.containerSize.height,
                opened: [session.opened, Set(session.whole.keys)])
        } action: { old, new in
            geometryChanged(from: old, to: new)
        }
        .onChange(of: request, initial: true) { Task { if request != .none { advance() } } }
        .onChange(of: session.phase) { settle() }
        .onScrollTargetVisibilityChange(idType: Entry.ID.self, threshold: 0.01) {
            reader.visibleRows = $0
            settle()
        }
        .onChange(of: session.items.first?.id) { firstItemChanged(from: $0, to: $1) }
        .overlay(alignment: .bottom) {
            ZStack {
                if !reader.isAtEnd {
                    Button(action: goToEnd) { Label("Latest", systemImage: "arrow.down") }
                        .buttonStyle(PillButtonStyle())
                        .padding(8)
                }
            }
            .animates(.easeOut(duration: 0.15), value: reader.isAtEnd)
        }
        // Behind the line and not on it, as it goes when the last task ends.
        .background(alignment: .bottom) {
            Color.clear.frame(height: Self.margins.bottom + look.height(ofLines: 1))
                .popover(isPresented: $showsTasks, arrowEdge: popoverAboveEdge) {
                    TasksView(session: session, look: look).onDisappear { router.focusActive() }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func goToEnd() {
        reader.isAtEnd = true
        settle()
    }

    private func geometryChanged(from old: ListGeometry, to new: ListGeometry) {
        // Until the list is at rest, SwiftUI corrects its offset too.
        let isAtRest = request == .none && !reader.hasListChanged
        let isScrolledUp =
            isAtRest && new.offset < old.offset && new.content == old.content && new.height == old.height
        if reader.isAtEnd, new.opened != old.opened {
            reader.isAtEnd = false
            reader.placeToRestore = .offset(max(0, old.offset))
        } else if reader.placeToRestore == nil,
            isScrolledUp || !follows(wasAtBottom: reader.isAtEnd, isDragging: isDragging)
        {
            reader.isAtEnd = new.isAtEnd
        }
        reader.geometry = new
        settle()
    }

    private func firstItemChanged(from old: Item.ID?, to first: Item.ID?) {
        if let old, !session.items.contains(where: { $0.id == old }), !isReadingWhatIsLeft {
            // SwiftUI looks for the rows it had, and can show none of the others.
            stackID += 1
            goToEnd()
        }
        // SwiftUI holds on to a row only once the reader has scrolled.
        if !reader.isAtEnd, position.viewID == nil,
            let top = session.items.drop(while: { $0.id != old }).first(where: { reader.visibleRows.contains($0.id) })
        {
            reader.placeToRestore = .row(top.id)
            settle()
        }
        // They all joined the first activity, so the list is no taller.
        if rows.first != first { settle() }
    }

    private var isReadingWhatIsLeft: Bool {
        if let held = position.viewID(type: Entry.ID.self) { return session.items.contains { $0.id == held } }
        return !reader.isAtEnd && session.items.contains { reader.visibleRows.contains($0.id) }
    }

    /// Scrolls to where the reader should be, again and again until nothing moves.
    private func settle() {
        reader.hasListChanged = true
        // Older messages are at the top at first, and pushed above it at once.
        Task { if request == .none { advance() } }
    }

    /// SwiftUI holds on to whatever it was asked for, and a list tied to its end also
    /// follows an activity that opens, so each request is withdrawn. It sees neither if
    /// both come in one update.
    private func advance() {
        if request == .made {
            position = ScrollPosition(idType: Entry.ID.self)
            request = .withdrawn
            guard reader.placeToRestore != nil, let geometry = reader.geometry else { return }
            reader.placeToRestore = nil
            reader.isAtEnd = geometry.isAtEnd
        } else {
            request = reader.hasListChanged && scroll() ? .made : .none
            reader.hasListChanged = false
            if request == .none { loadEarlier() }
        }
    }

    /// False if the list may stay where it is.
    private func scroll() -> Bool {
        switch reader.placeToRestore {
        case .offset(let offset): position.scrollTo(y: offset)
        case .row(let id): position.scrollTo(id: id, anchor: .top)
        case nil:
            guard follows(wasAtBottom: reader.isAtEnd, isDragging: isDragging), let geometry = reader.geometry else {
                return false
            }
            // The edge is a guess too, unless all rows fit. Asked for a row, a list that
            // fits never comes to rest.
            if geometry.content > geometry.height {
                position.scrollTo(id: Self.end, anchor: .bottom)
            } else {
                position.scrollTo(edge: .bottom)
            }
        }
        return true
    }

    private func loadEarlier() {
        // Messages that just came are not laid out yet, and then it is empty.
        let empty = Self.margins.top + Self.margins.bottom - Self.spacing
        guard let geometry = reader.geometry, geometry.content > empty else { return }
        // One that follows its end is on its way there.
        let offset = reader.isAtEnd ? geometry.content - geometry.height : geometry.offset
        if offset < geometry.height { session.loadEarlier() }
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

/// Whether text that is added at the end keeps the end in view.
func follows(wasAtBottom: Bool, isDragging: Bool) -> Bool { wasAtBottom && !isDragging }

/// What SwiftUI was last asked to scroll to.
private enum ScrollRequest { case made, withdrawn, none }

private enum PlaceToRestore {
    /// Something opened or closed.
    case offset(CGFloat)
    /// Older rows came before this one.
    case row(Entry.ID)
}

private struct ListGeometry: Equatable {
    let offset, content, height: CGFloat
    /// Its change and that of the height come together only here.
    let opened: [Set<Item.ID>]

    var isAtEnd: Bool { content - offset - height < 20 }
}

/// An object, as SwiftUI can report several changes before a written `@State` reads as
/// new.
@MainActor @Observable private final class Reader {
    var isAtEnd = true
    @ObservationIgnored var placeToRestore: PlaceToRestore?
    @ObservationIgnored var visibleRows: [Entry.ID] = []
    @ObservationIgnored var geometry: ListGeometry?
    /// Since the last request.
    @ObservationIgnored var hasListChanged = false
}
