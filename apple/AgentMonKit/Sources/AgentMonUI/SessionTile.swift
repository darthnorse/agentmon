import AgentMonCore
import SwiftUI

/// One open session in the wide layout: a header and what it shows.
struct SessionTile: View {
    static let headerHeight: CGFloat = 42

    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef
    @State private var source: FileSource?

    private var row: SessionRow? { app.fleet?.row(for: ref) }
    private var name: String { app.name(of: ref) }
    private var state: SessionState { app.state(of: ref) }
    private var isActive: Bool { workspace.active == ref }

    var body: some View {
        VStack(spacing: 0) {
            header
            SessionWindow(app: app, workspace: workspace, ref: ref) {
                workspace.close(ref)
            }
            .onWindowClick { workspace.activate(ref, takesKeyboard: $0) }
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
        .picksFiles(from: $source) { workspace.attach($0, to: ref) }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button { workspace.activate(ref) } label: {
                ViewThatFits(in: .horizontal) {
                    title(withServer: true, withProvider: true)
                    title(withServer: false, withProvider: true)
                    title(withServer: false, withProvider: false)
                }
                .padding(.leading, 13)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .accessibilityLabel(sessionLabel(name, state, host: app.host(of: ref)))
            .draggable(ref.jsonText)
            .contextMenu {
                if workspace.terminal(for: ref) != nil {
                    FileMenu { workspace.activate(ref); source = $0 } label: { Label("Send a file", systemImage: "paperclip") }
                }
                if let row { SessionActions(row: row) }
            }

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
            guard let dragged = items.first.flatMap(PaneRef.init(jsonText:)),
                let index = workspace.open.firstIndex(of: ref)
            else { return false }
            workspace.move(dragged, to: index)
            return true
        }
    }

    private func title(withServer: Bool, withProvider: Bool) -> some View {
        HStack(spacing: 8) {
            StatusDot(state: state, size: 8)
            Text(name).textSize(16, weight: .bold).lineLimit(1)
            if withServer {
                Text(row?.server.name ?? "")
                    .textSize(14)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
            }
            if withProvider, let provider = row?.provider { ProviderTag(provider: provider) }
            Spacer(minLength: 4)
            StatusText(state: state, since: row.flatMap { app.states.since($0.key) }, size: 14)
                .layoutPriority(1)
        }
    }

    private func icon(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .textSize(13, weight: .medium)
                .foregroundStyle(Palette.secondaryText)
                .frame(width: controlLength - 4, height: Self.headerHeight)
                .contentShape(.rect)
        }
        .accessibilityLabel(name)
    }
}

/// For carrying a value through the system as text.
extension Encodable {
    var jsonText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? ""
    }
}

extension Decodable {
    init?(jsonText: String) {
        guard let value = try? JSONDecoder().decode(Self.self, from: Data(jsonText.utf8)) else { return nil }
        self = value
    }
}
