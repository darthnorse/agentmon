import AgentMonCore
import SwiftUI

/// One open session in the wide layout: a header and its terminal.
struct SessionTile: View {
    static let headerHeight: CGFloat = 42

    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    private var row: SessionRow? { app.fleet?.row(for: ref) }
    private var name: String { row?.session.name ?? "session" }
    private var isActive: Bool { workspace.active == ref }

    var body: some View {
        VStack(spacing: 0) {
            header
            TerminalPane(
                session: workspace.session(for: ref), isActive: isActive, fontSize: app.settings.fontSize,
                theme: app.settings.usesLightTerminal ? .light : .dark
            ) { workspace.close(ref) }
        }
        .background(Palette.card)
        .clipShape(.rect(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(isActive ? Palette.text : Palette.ring, lineWidth: isActive ? 2 : 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button { workspace.activate(ref) } label: {
                HStack(spacing: 8) {
                    StatusDot(state: state, size: 8)
                    Text(name).font(.system(size: 16, weight: .bold)).lineLimit(1).layoutPriority(1)
                    Text(row?.server.name ?? "")
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                    if let provider = row?.provider { ProviderTag(provider: provider) }
                    Spacer(minLength: 4)
                    TimelineView(.everyMinute) { time in
                        Text(statusText(state, since: row.flatMap { app.states.since($0.key) }, now: max(time.date, .now)))
                            .font(.system(size: 14))
                            .foregroundStyle(state == .blocked ? Palette.blocked : Palette.secondaryText)
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 13)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .accessibilityLabel("\(name), \(state.name)")
            .draggable(ref.dragText)
            .contextMenu { if let row { SessionActions(row: row) } }

            if workspace.arrangement == .maximized {
                icon("arrow.down.right.and.arrow.up.left", "Back to the grid") { workspace.showGrid() }
            } else {
                icon("arrow.up.left.and.arrow.down.right", "Maximize \(name)") { workspace.show(ref, as: .maximized) }
            }
            icon("xmark", "Close \(name)") { workspace.close(ref) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.text)
        .frame(height: Self.headerHeight)
        .dropDestination(for: String.self) { items, _ in
            guard let dragged = items.first.flatMap(PaneRef.init(dragText:)),
                let index = workspace.open.firstIndex(of: ref)
            else { return false }
            workspace.move(dragged, to: index)
            return true
        }
    }

    private var state: SessionState { row.map(app.state) ?? .unknown }

    private func icon(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.secondaryText)
                .frame(width: controlLength - 4, height: Self.headerHeight)
                .contentShape(.rect)
        }
        .accessibilityLabel(name)
    }
}

extension PaneRef {
    var dragText: String { (try? String(decoding: JSONEncoder().encode(self), as: UTF8.self)) ?? "" }

    init?(dragText: String) {
        guard let ref = try? JSONDecoder().decode(PaneRef.self, from: Data(dragText.utf8)) else { return nil }
        self = ref
    }
}
