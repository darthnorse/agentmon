import AgentMonCore
import SwiftUI

struct GridView: View {
    /// Around the tiles. A window that is alone goes to the edges.
    static let margins = EdgeInsets(top: 2, leading: 12, bottom: 10, trailing: 12)

    let app: AppModel
    let workspace: Workspace
    let lift: CGFloat
    /// How much of the top of a window that is alone is behind the bar.
    var covered: CGFloat = 0
    @State private var scrolled: CGFloat = 0
    @ScaledMetric private var scale = 1.0

    var body: some View {
        @Bindable var workspace = workspace
        GeometryReader { space in
            let index = workspace.active.flatMap(workspace.open.firstIndex)
            let alone = workspace.showsOneWindow ? index : nil
            let layout = tileLayout(
                count: workspace.open.count, in: alone == nil ? space.size : tileSpace(in: space.size),
                maxColumns: app.settings.maxColumns, minTileHeight: minTileHeight)
            // Not reported by the tile: while tiles are added its last report can be of a
            // place that it was in only for a moment.
            let spaceBelow =
                alone == nil ? index.map { space.size.height + scrolled - layout.bottom(ofTile: $0) } ?? 0 : 0
            ScrollViewReader { grid in
                ScrollView {
                    TileGrid(layout: layout, alone: alone, height: space.size.height) {
                        ForEach(workspace.open, id: \.self) { ref in
                            let isAlone = alone != nil && ref == workspace.active
                            SessionTile(
                                app: app, workspace: workspace, ref: ref, isAlone: isAlone, covered: isAlone ? covered : 0
                            )
                            .accessibilityHidden(alone != nil && !isAlone)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollDisabled(alone != nil || !layout.scrolls)
                // Only a change of it scrolls, and behind a window that is alone the grid loses its place.
                .scrollPosition(id: alone == nil ? $workspace.gridPosition : .constant(nil), anchor: .top)
                .scrollIndicators(alone == nil && layout.scrolls ? .automatic : .hidden)
                // `scrollPosition` is not followed before the first layout.
                .onAppear { if let ref = workspace.gridPosition { grid.scrollTo(ref, anchor: .top) } }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { scrolled = $1 }
                // Moving the grid up doesn't show what its lower edge cuts off.
                .onChange(of: lift > 0 ? workspace.active : nil) { _, ref in
                    // `gridPosition` can still name this tile after a drag, and would scroll nothing.
                    if let ref, spaceBelow < 0 { grid.scrollTo(ref) }
                }
            }
            .modifier(LiftedForActive(lift: lift, spaceBelow: max(0, spaceBelow), workspace: workspace))
        }
    }

    /// What the tiles would have. They keep their sizes behind a window that is alone, as a
    /// terminal's size is that of its session.
    private func tileSpace(in size: CGSize) -> CGSize {
        CGSize(
            width: size.width - Self.margins.leading - Self.margins.trailing,
            height: size.height - covered - Self.margins.top - Self.margins.bottom)
    }

    /// The header and what the kinds of session that are open need.
    var minTileHeight: CGFloat {
        let terminal = 2 * TerminalPane.margin.height + (TerminalHost.lineHeight(app.settings.fontSize) * 12).rounded(.up)
        let conversation = ConversationView.minHeight(fontSize: app.settings.conversationFontSize * scale)
        let sessions = workspace.open.map(workspace.session)
        return SessionTile.headerHeight
            + max(
                sessions.contains { $0.terminal != nil } ? terminal : 0,
                sessions.contains { $0.conversation != nil } ? conversation : 0)
    }
}

/// Not a `LazyVGrid`: that takes a tile away and puts it back when it changes its row, and
/// a conversation's list can go blank from it.
private struct TileGrid: Layout {
    let layout: TileLayout
    /// The one that has all of the space.
    let alone: Int?
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(
            width: proposal.width ?? 0,
            height: alone != nil ? height : subviews.isEmpty ? 0 : layout.bottom(ofTile: subviews.count - 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, tile) in subviews.enumerated() {
            if let alone {
                // The others wait far beside it, out of reach of a click, and out of sight also
                // where the space goes on behind the buttons at the side of a Duo.
                let isAlone = index == alone
                tile.place(
                    at: CGPoint(x: isAlone ? bounds.minX : bounds.maxX + bounds.width, y: bounds.minY),
                    proposal: isAlone ? ProposedViewSize(width: bounds.width, height: height) : ProposedViewSize(layout.tileSize))
                continue
            }
            let left = CGFloat(index % layout.columns) * (layout.tileSize.width + TileLayout.gap)
            tile.place(
                at: CGPoint(x: bounds.minX + left, y: bounds.minY + layout.bottom(ofTile: index)), anchor: .bottomLeading,
                proposal: ProposedViewSize(layout.tileSize))
        }
    }
}

struct FocusView: View {
    let app: AppModel
    let workspace: Workspace
    let width: CGFloat
    /// How much of the top of a window that is alone is behind the bar.
    var covered: CGFloat = 0

    var body: some View {
        HStack(spacing: TileLayout.gap) {
            if let active = workspace.active {
                SessionTile(app: app, workspace: workspace, ref: active, isAlone: workspace.showsOneWindow, covered: covered)
                    .id(active)
            }
            let others = workspace.open.filter { $0 != workspace.active }
            if !others.isEmpty {
                ScrollView {
                    LazyVStack(spacing: TileLayout.gap) {
                        ForEach(others, id: \.self) { RailItem(app: app, workspace: workspace, ref: $0) }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(width: width < 1300 ? 262 : 340)
            }
        }
    }
}

/// A look at a session without taking its size. Tapping swaps it in.
private struct RailItem: View {
    private static let contentHeight: CGFloat = 150

    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    var body: some View {
        let state = app.state(of: ref)
        let name = app.name(of: ref)
        let session = workspace.session(for: ref)
        let text = session.conversation.flatMap { glance($0.items) }
        Button { workspace.activate(ref) } label: {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    StatusDot(state: state, size: 8)
                    Text(name).textSize(15, weight: .bold).lineLimit(1)
                    Spacer(minLength: 4)
                    StatusText(state: state, since: nil, size: 13)
                }
                .padding(.horizontal, 13)
                .frame(height: SessionTile.headerHeight)
                switch session {
                case .conversation(let session):
                    // Of one height, or the items below would move while text arrives.
                    GlanceText(text: text, phase: session.phase).frame(height: Self.contentHeight, alignment: .top)
                case .terminal(let session):
                    if app.fleet?.row(for: ref)?.pane.size != nil {
                        TerminalPane(workspace: workspace, session: session, settings: app.settings, isPreview: true)
                            .frame(height: Self.contentHeight)
                            .allowsHitTesting(false)
                    }
                }
            }
            .foregroundStyle(Palette.text)
            .background(Palette.card)
            .clipShape(.rect(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.ring) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sessionLabel(name, state, host: app.host(of: ref)))
        .accessibilityValue(text ?? "")
        .accessibilityAddTraits(.isButton)
    }
}
