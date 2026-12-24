import AgentMonCore
import SwiftUI

struct WideLayout: View {
    let app: AppModel
    let fleet: Fleet
    let workspace: Workspace
    let size: CGSize
    @State private var spaceBelowActive: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            if isSidebarVisible {
                SidebarView(app: app, fleet: fleet, workspace: workspace)
                    .frame(width: 236)
                    .transition(.move(edge: .leading))
            }
            VStack(spacing: 0) {
                header.zIndex(1)
                KeyboardLifted { lift in
                    VStack(spacing: 0) {
                        // Only as far as the active tile needs, or one at the top
                        // would leave the screen.
                        stage.offset(y: -max(0, lift - spaceBelow))
                        // Also below a conversation, or selecting one would resize
                        // the terminals.
                        if let active = workspace.active, workspace.open.contains(where: { workspace.terminal(for: $0) != nil }) {
                            MessageBox(app: app, workspace: workspace, ref: active)
                                .background(Palette.background)
                                .offset(y: -lift)
                        }
                    }
                }
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
        .underTitleBar()
        .focusedSceneValue(\.sidebar, Binding { isSidebarVisible } set: { app.settings.sidebarVisible = $0 })
        .animates(.snappy(duration: 0.2), value: isSidebarVisible)
        .limitsTextSize()
    }

    private var isSidebarVisible: Bool { app.settings.sidebarVisible ?? (size.width >= 700) }
    private var spaceBelow: CGFloat { workspace.arrangement == .grid ? max(0, spaceBelowActive) : 0 }

    @ViewBuilder private var stage: some View {
        Group {
            if workspace.open.isEmpty {
                ContentUnavailableView(
                    "No open sessions", systemImage: "square.grid.2x2",
                    description: Text("Pick one in the sidebar."))
            } else {
                switch workspace.arrangement {
                case .grid: GridView(app: app, workspace: workspace, spaceBelowActive: $spaceBelowActive)
                case .focus: FocusView(app: app, workspace: workspace, width: size.width)
                case .maximized:
                    if let active = workspace.active {
                        SessionTile(app: app, workspace: workspace, ref: active).id(active)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 10)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { app.settings.sidebarVisible = !isSidebarVisible } label: { Image(systemName: "sidebar.left") }
                .accessibilityLabel(isSidebarVisible ? "Hide the sidebar" : "Show the sidebar")
            ArrangementSwitch(workspace: workspace)
            if fleet.isOffline {
                Label("Offline", systemImage: "wifi.slash").font(.callout).foregroundStyle(Palette.secondaryText)
            }
            Spacer()
            JumpButton(workspace: workspace)
            NewSessionButton()
            AppMenu(app: app)
        }
        .buttonStyle(RoundButtonStyle())
        .padding(.horizontal, 12)
        .padding(.leading, isSidebarVisible ? 0 : trafficLightsWidth)
        .frame(height: max(titleBarHeight, controlLength + 18))
        .background(Palette.background)
    }
}

private struct ArrangementSwitch: View {
    let workspace: Workspace

    var body: some View {
        HStack(spacing: 0) {
            option("Grid", isOn: workspace.arrangement == .grid) { workspace.showGrid() }
            option("Focus", isOn: workspace.arrangement == .focus) {
                if let active = workspace.active { workspace.show(active, as: .focus) }
            }
        }
        .padding(4)
        .raised(in: .capsule)
    }

    private func option(_ title: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .textSize(15, weight: .semibold)
                .foregroundStyle(isOn ? Palette.text : Palette.secondaryText)
                .padding(.horizontal, 18)
                .frame(height: controlLength - 8)
                .background(isOn ? Palette.selected : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Goes to the session that has waited longest for an answer.
private struct JumpButton: View {
    let workspace: Workspace

    var body: some View {
        if let row = workspace.longestBlocked {
            Button { workspace.openSession(row.ref) } label: {
                HStack(spacing: 8) {
                    StatusDot(state: .blocked, size: 8)
                    Text(row.session.name).textSize(15).lineLimit(1)
                }
                .padding(.horizontal, 15)
                .frame(height: controlLength)
                .raised(in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Go to \(row.session.name), needs you")
        }
    }
}

struct AppMenu: View {
    let app: AppModel
    @State private var showsSettings = false

    var body: some View {
        Menu {
            SettingsButton(isShown: $showsSettings)
            Button("Sign out", role: .destructive) { Task { await app.signOut() } }
        } label: {
            Image(systemName: "ellipsis").frame(width: controlLength, height: controlLength).raised(in: .circle)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .sheet(isPresented: $showsSettings) { SettingsSheet(app: app) }
    }
}
