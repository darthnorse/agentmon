import AgentMonCore
import SwiftUI

/// One open session in the wide layout: a header and what it shows. The only one in view is
/// no tile but fills its place, and the bar does what its header would.
struct SessionTile: View {
    static let headerHeight: CGFloat = 42
    /// While its menu is open, the system shows the header's title enlarged and on its own.
    private static let liftedRoom: CGFloat = 16

    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef
    var isAlone = false
    /// How much of its top is behind the bar.
    var covered: CGFloat = 0

    private var row: SessionRow? { app.fleet?.row(for: ref) }
    private var name: String { app.name(of: ref) }
    private var state: SessionState { app.state(of: ref) }
    private var isActive: Bool { workspace.active == ref }

    var body: some View {
        VStack(spacing: 0) {
            if !isAlone { header }
            SessionWindow(app: app, workspace: workspace, ref: ref).covered(covered)
        }
        .background(isAlone ? Palette.background : Palette.card)
        .clipShape(.rect(cornerRadius: isAlone ? 0 : 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(isActive ? Palette.text : Palette.ring, lineWidth: isActive ? 2 : 1)
                .opacity(isAlone ? 0 : 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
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
                .padding(.trailing, Self.liftedRoom)
                .frame(maxHeight: .infinity)
                .background(Palette.card)
                .contentShape(.rect)
            }
            .accessibilityLabel(sessionLabel(name, state, host: app.host(of: ref)))
            .draggable(ref.jsonText)
            .contextMenu { SessionMenu(app: app, workspace: workspace, ref: ref) }
            .lifted(as: .rect(cornerRadius: 12))
            .padding(.trailing, -Self.liftedRoom)

            icon("arrow.up.left.and.arrow.down.right", "Maximize \(name)") { workspace.show(ref, as: .maximized) }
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
