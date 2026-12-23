import AgentMonCore
import SwiftUI

struct GridView: View {
    let app: AppModel
    let workspace: Workspace
    /// How far the active tile's bottom is from the bottom of the grid.
    @Binding var spaceBelowActive: CGFloat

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

    /// Twelve rows of text and the header.
    private var minTileHeight: CGFloat {
        SessionTile.headerHeight + 2 * TerminalPane.margin.height
            + (TerminalHost.lineHeight(app.settings.fontSize) * 12).rounded(.up)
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
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    var body: some View {
        let row = app.fleet?.row(for: ref)
        let state = row.map(app.state) ?? .unknown
        let name = row?.session.name ?? "session"
        Button { workspace.activate(ref) } label: {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    StatusDot(state: state, size: 8)
                    Text(name).font(.system(size: 15, weight: .bold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(state.name)
                        .font(.system(size: 13))
                        .foregroundStyle(state == .blocked ? Palette.blocked : Palette.secondaryText)
                }
                .padding(.horizontal, 13)
                .frame(height: SessionTile.headerHeight)
                if row?.pane.size != nil {
                    TerminalPane(
                        session: workspace.session(for: ref), isActive: false, fontSize: app.settings.fontSize,
                        theme: app.settings.usesLightTerminal ? .light : .dark
                    )
                    .frame(height: 150)
                    .allowsHitTesting(false)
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
        .accessibilityLabel("\(name), \(state.name)")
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
