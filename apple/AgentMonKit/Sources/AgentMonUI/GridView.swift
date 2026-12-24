import AgentMonCore
import SwiftUI

struct GridView: View {
    let app: AppModel
    let workspace: Workspace
    /// How far the active tile's bottom is from the bottom of the grid.
    @Binding var spaceBelowActive: CGFloat
    @ScaledMetric private var scale = 1.0

    var body: some View {
        @Bindable var workspace = workspace
        GeometryReader { space in
            let layout = tileLayout(
                count: workspace.open.count, in: space.size, maxColumns: app.settings.maxColumns,
                minTileHeight: minTileHeight)
            ScrollView {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.fixed(layout.tileSize.width), spacing: TileLayout.gap),
                        count: layout.columns),
                    alignment: .leading, spacing: TileLayout.gap
                ) {
                    ForEach(workspace.open, id: \.self) { ref in
                        SessionTile(app: app, workspace: workspace, ref: ref)
                            .frame(height: layout.tileSize.height)
                            .reportsBottom(when: workspace.active == ref, in: space.size.height, to: $spaceBelowActive)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollDisabled(!layout.scrolls)
            .scrollPosition(id: $workspace.gridPosition, anchor: .top)
            .scrollIndicators(layout.scrolls ? .automatic : .hidden)
            .coordinateSpace(.named(tileSpace))
        }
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

struct FocusView: View {
    let app: AppModel
    let workspace: Workspace
    let width: CGFloat

    var body: some View {
        HStack(spacing: TileLayout.gap) {
            if let active = workspace.active {
                SessionTile(app: app, workspace: workspace, ref: active).id(active)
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

private let tileSpace = "tiles"

extension View {
    fileprivate func reportsBottom(when isActive: Bool, in height: CGFloat, to space: Binding<CGFloat>) -> some View {
        onGeometryChange(for: CGFloat?.self) {
            isActive ? height - $0.frame(in: .named(tileSpace)).maxY : nil
        } action: { below in
            if let below { space.wrappedValue = below }
        }
    }
}
