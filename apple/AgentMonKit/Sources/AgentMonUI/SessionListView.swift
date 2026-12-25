import AgentMonCore
import SwiftUI

struct SessionListView: View {
    let app: AppModel
    let fleet: Fleet
    let workspace: Workspace

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !hasSystemBar {
                    HStack {
                        Text("Sessions")
                            .textSize(32, weight: .bold, design: .rounded)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Spacer()
                        NewSessionButton()
                        AppMenu(app: app).limitsTextSize()
                    }
                    .padding(.bottom, 8)
                }

                if fleet.isOffline {
                    Label("Offline. Showing the last known sessions.", systemImage: "wifi.slash")
                        .font(.callout)
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.vertical, 8)
                }

                let blocked = workspace.longestBlocked
                if let blocked {
                    HomePreview(app: app, workspace: workspace, row: blocked).padding(.top, 8)
                }
                ForEach(hostGroups(fleet.servers, fleet.rows.filter { $0.ref != blocked?.ref }, query: "", blockedFirst: true, state: app.state)) { group in
                    Text(group.server.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.top, 18)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    if group.rows.isEmpty, group.server.id != blocked?.server.id {
                        Text("No sessions").foregroundStyle(Palette.secondaryText).padding(.vertical, 10)
                    }
                    ForEach(group.rows) { row in
                        Button {
                            workspace.openSession(row.ref)
                        } label: {
                            SessionRowView(row: row, state: app.state(row), since: app.states.since(row.key))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { SessionActions(row: row) }
                        .swipeActions { SessionActions(row: row) }
                        .overlay(alignment: .bottom) { Palette.divider.frame(height: 1) }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .swipeActionsContainer()
        .foregroundStyle(Palette.text)
        .background(Palette.background)
        .largeTitle("Sessions")
        .systemBar {
            ToolbarItemGroup(placement: .primaryAction) {
                NewSessionButton()
                AppMenu(app: app)
            }
        }
        .onChange(of: workspace.longestBlocked.flatMap { $0.pane.size == nil ? nil : $0.ref }, initial: true) {
            workspace.preview = $1
        }
        .onChange(of: previewed.map(ObjectIdentifier.init), initial: true) {
            // Nothing is drawn, or read back, without it.
            if let previewed { _ = TerminalHost.host(for: previewed) }
        }
    }

    private var previewed: TerminalSession? { workspace.preview.flatMap(workspace.terminal) }
}

extension AppModel {
    func state(_ row: SessionRow) -> SessionState { states.state(of: row.key, listed: row.session.state) }
    /// For an open pane, which need not be listed yet.
    func state(of ref: PaneRef) -> SessionState { fleet?.row(for: ref).map(state) ?? .unknown }
    func host(of ref: PaneRef) -> String { fleet?.row(for: ref)?.server.name ?? "the server" }
    func name(of ref: PaneRef) -> String { fleet?.row(for: ref)?.session.name ?? "session" }
}

struct SessionRowView: View {
    let row: SessionRow
    let state: SessionState
    let since: Date?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        TimelineView(.everyMinute) { time in
            content.accessibilityValue(
                rowDetails(
                    state, since: since, now: max(time.date, .now), provider: row.provider, folder: row.session.cwd))
        }
    }

    @ViewBuilder private var content: some View {
        // Side by side, the largest sizes leave no room for either.
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        HStack(spacing: 12) {
            StatusDot(state: state, size: 10)
            layout {
                summary.frame(maxWidth: .infinity, alignment: .leading)
                StatusText(state: state, since: since, size: 15)
            }
        }
        .frame(minHeight: 58)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sessionLabel(row.session.name, state, host: row.server.name))
        .accessibilityAddTraits(.isButton)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                Text(row.session.name).textSize(18, weight: .bold, design: .rounded).lineLimit(1)
                if let provider = row.provider { ProviderTag(provider: provider) }
            }
            Text(folderName(row.session.cwd))
                .textSize(14)
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
        }
    }
}

/// What VoiceOver adds to a row's label. The status only if it says a time.
func rowDetails(_ state: SessionState, since: Date?, now: Date, provider: Provider?, folder: String) -> String {
    let status = statusText(state, since: since, now: now)
    return [status == state.name ? nil : status, provider?.name, folderName(folder)]
        .compactMap(\.self).joined(separator: ", ")
}

func folderName(_ path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? path
}
