import AgentMonCore
import SwiftUI

struct SidebarView: View {
    let app: AppModel
    let fleet: Fleet
    let workspace: Workspace
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .plainText()
                .font(.system(size: 15))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Palette.raised, in: .rect(cornerRadius: 11))
                .padding(.top, max(titleBarHeight, 14))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        Text(group.server.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                        if group.rows.isEmpty {
                            Text("No sessions")
                                .font(.system(size: 14))
                                .foregroundStyle(Palette.secondaryText)
                                .padding(.horizontal, 10)
                                .frame(height: listRowHeight)
                        }
                        ForEach(group.rows) { SidebarRow(app: app, workspace: workspace, row: $0) }
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 12)
        .foregroundStyle(Palette.text)
        .background(Palette.sidebar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sessions")
    }

    private var groups: [HostGroup] {
        hostGroups(
            fleet.servers, fleet.rows, query: query, blockedFirst: app.settings.blockedFirst, state: app.state)
    }
}

private struct SidebarRow: View {
    let app: AppModel
    let workspace: Workspace
    let row: SessionRow

    var body: some View {
        let state = app.state(row)
        let isActive = workspace.active == row.ref
        Button { workspace.openSession(row.ref) } label: {
            HStack(spacing: 9) {
                StatusDot(state: state, size: 8)
                Text(row.session.name).font(.system(size: 15)).lineLimit(1)
                Spacer(minLength: 4)
                if let provider = row.provider {
                    Text(provider.name).font(.system(size: 13)).foregroundStyle(Palette.secondaryText)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: listRowHeight)
            .background(isActive ? Palette.selected : .clear, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { SessionActions(row: row) }
        .accessibilityLabel("\(row.session.name), \(state.name)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
