import AgentMonCore
import SwiftUI

/// What the drawer shows of an open conversation.
enum Drawer: Hashable, Identifiable {
    /// The one with this step, as older steps can join it.
    case activity(PaneRef, Item.ID)
    case tasks(PaneRef)
    case task(PaneRef, ConversationState.Task.ID)

    var ref: PaneRef {
        switch self {
        case .activity(let ref, _), .tasks(let ref), .task(let ref, _): ref
        }
    }

    /// The same for all it shows of one conversation, as a sheet with another id closes and
    /// opens again.
    var id: PaneRef { ref }
}

/// Nil if there is none with this step any more.
func steps(with id: Item.ID, in items: [Item]) -> [Item]? {
    for case .activity(_, let steps) in entries(items) where steps.contains(where: { $0.id == id }) { return steps }
    return nil
}

/// A line that opens the drawer. VoiceOver returns to it from there.
struct DrawerLine: ViewModifier {
    let isShown: Bool
    @Environment(InputRouter.self) private var router
    @AccessibilityFocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityAddTraits(isShown ? .isSelected : [])
            .accessibilityFocused($isFocused)
            .onChange(of: isShown) { if !isShown, router.drawer == nil { isFocused = true } }
    }
}

/// Shows the router's drawer: over the right side of the windows, or as a sheet where there
/// is room for only one.
struct DrawerHost: ViewModifier {
    let app: AppModel
    let workspace: Workspace
    let size: CGSize
    @Environment(InputRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    /// What was open when a click began.
    @State private var clicked: Drawer?

    private var isWide: Bool { AgentMonCore.isWide(size) }

    private var isGone: Bool {
        guard let drawer = router.drawer else { return false }
        guard let session = workspace.openConversation(drawer.ref) else { return true }
        // A sheet would hide the one that a notification opened.
        if !isWide, workspace.shown != drawer.ref { return true }
        guard case .activity(_, let id) = drawer else { return false }
        return steps(with: id, in: session.items) == nil
    }

    func body(content: Content) -> some View {
        content
            .onWindowClick(isWanted: {
                clicked = router.drawer
                return clicked != nil
            }) { click in
                // By then a line that was clicked has closed it, or shows something else in it.
                Task { if router.drawer == clicked { router.closeDrawer(takesKeyboard: click.isPlain) } }
            }
            .overlay(alignment: .trailing) {
                ZStack {
                    if isWide, let drawer = router.drawer {
                        DrawerView(app: app, workspace: workspace, drawer: drawer)
                            .frame(width: 420)
                            .background {
                                Palette.card.shadow(color: .black.opacity(0.5), radius: 24).ignoresSafeArea()
                            }
                            .overlay(alignment: .leading) { Palette.divider.frame(width: 1).ignoresSafeArea() }
                            .coversWindowClicks()
                            .ignoresSafeArea(.container, edges: hasSystemBar ? [] : .top)
                            .transition(reducesMotion ? .opacity : .move(edge: .trailing))
                    }
                }
                .animation(.snappy(duration: 0.25), value: router.drawer == nil)
            }
            .sheet(
                item: Binding { isWide ? nil : router.drawer } set: { if $0 == nil { router.closeDrawer() } },
                onDismiss: { router.focusActive() }
            ) {
                DrawerView(app: app, workspace: workspace, drawer: $0)
                    .background(Palette.card)
                    .sheetSize(isTall: false)
                    .preferredColorScheme(.dark)
            }
            .onChange(of: isGone) { if isGone { router.closeDrawer() } }
    }
}

struct DrawerView: View {
    let app: AppModel
    let workspace: Workspace
    let drawer: Drawer
    @Environment(InputRouter.self) private var router
    /// Only for links. The app's own question about one does not appear over a sheet.
    @State private var links = InputRouter()
    @ScaledMetric private var scale = 1.0
    @AccessibilityFocusState private var isTitleFocused: Bool

    private var look: TextLook { TextLook(size: app.settings.conversationFontSize * scale) }

    var body: some View {
        if let session = workspace.openConversation(drawer.ref) {
            VStack(spacing: 0) {
                header(session)
                Divider().overlay(Palette.divider)
                content(session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .id(drawer)
                    .environment(links)
            }
            .foregroundStyle(Palette.text)
            .confirmations(links)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("drawer")
            .accessibilityAction(.escape) { router.closeDrawer() }
            .task(id: drawer) { isTitleFocused = true }
            // A new request is in the list, which this can cover.
            .onChange(of: session.waiting.map(\.id)) { old, new in
                if !Set(new).isSubset(of: old) { router.closeDrawer() }
            }
            // Those of another conversation are not new.
            .id(drawer.ref)
        }
    }

    private func header(_ session: ConversationSession) -> some View {
        HStack(spacing: 10) {
            if case .task(let ref, _) = drawer {
                Button { router.show(.tasks(ref)) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Background tasks")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title(session)).textSize(16, weight: .semibold).lineLimit(2)
                if workspace.open.count > 1 {
                    Text(app.name(of: drawer.ref)).textSize(13).foregroundStyle(Palette.secondaryText).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityFocused($isTitleFocused)
            Button { router.closeDrawer() } label: { Image(systemName: "xmark") }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
        }
        .buttonStyle(RoundButtonStyle())
        .limitsTextSize()
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 12))
    }

    private func title(_ session: ConversationSession) -> String {
        switch drawer {
        case .activity(_, let id): summary(steps(with: id, in: session.items) ?? [])
        case .tasks: "Background tasks"
        case .task(_, let id): session.state?.tasks.first { $0.id == id }?.kind.name ?? "Background task"
        }
    }

    @ViewBuilder private func content(_ session: ConversationSession) -> some View {
        switch drawer {
        case .activity(_, let id):
            if let steps = steps(with: id, in: session.items) {
                ActivitySteps(session: session, items: steps, look: look)
            }
        case .tasks(let ref):
            TaskList(session: session, look: look) { router.show(.task(ref, $0)) }
        case .task(_, let id):
            if let task = session.state?.tasks.first(where: { $0.id == id }) {
                TaskDetails(session: session, task: task, look: look)
            } else {
                Text("This task is no longer listed.").foregroundStyle(Palette.secondaryText).padding(16)
            }
        }
    }
}

struct ActivitySteps: View {
    let session: ConversationSession
    let items: [Item]
    let look: TextLook
    @State private var isAtEnd: Bool

    init(session: ConversationSession, items: [Item], look: TextLook) {
        self.session = session
        self.items = items
        self.look = look
        // A message can be queued after the one that runs.
        isAtEnd = items.contains { $0.step?.state == .running }
            || session.isWorking && items.last?.id == session.items.last?.id
    }

    var body: some View {
        LatestScrollView(isAtEnd: $isAtEnd) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(items) { item in
                    if let step = item.step {
                        // All of an output is read from where its end was.
                        StepView(session: session, id: item.id, step: step, look: look) { isAtEnd = false }
                    } else {
                        Answer(text: item.request?.answer ?? "", look: look)
                    }
                }
            }
        }
    }
}

/// Stays at its end while more comes, until the reader scrolls up.
struct LatestScrollView<Content: View>: View {
    @Binding var isAtEnd: Bool
    @ViewBuilder let content: Content
    @State private var position = ScrollPosition()

    var body: some View {
        ScrollView {
            content.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($position)
        .onScrollPhaseChange { old, phase, context in
            // It also reports that nothing scrolls yet.
            guard old != phase else { return }
            let shown = context.geometry
            isAtEnd = phase == .idle && shown.visibleRect.maxY >= shown.contentSize.height - 16
        }
        // The system's own anchor is lost when the room gets less.
        .onScrollGeometryChange(for: [CGFloat].self) {
            [$0.contentSize.height, $0.containerSize.height]
        } action: { _, _ in
            if isAtEnd { position.scrollTo(edge: .bottom) }
        }
    }
}
