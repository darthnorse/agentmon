import AgentMonCore
import SwiftUI

struct WideLayout: View {
    let app: AppModel
    let fleet: Fleet
    let workspace: Workspace
    let size: CGSize

    var body: some View {
        WideFrame(app: app, fleet: fleet, workspace: workspace, size: size) {
            WindowSpace(workspace: workspace) { lift, covered in
                windows(lift: lift, covered: covered).padding(workspace.showsOneWindow ? EdgeInsets() : GridView.margins)
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
        .limitsTextSize()
    }

    @ViewBuilder private func windows(lift: CGFloat, covered: CGFloat) -> some View {
        if workspace.open.isEmpty {
            ContentUnavailableView(
                "No open sessions", systemImage: "square.grid.2x2", description: Text("Pick one in the sidebar."))
        } else if workspace.arrangement == .focus {
            FocusView(app: app, workspace: workspace, width: size.width, covered: covered)
                .modifier(LiftedForActive(lift: lift, workspace: workspace))
        } else {
            GridView(app: app, workspace: workspace, lift: lift, covered: covered)
        }
    }
}

struct AppMenu: View {
    let app: AppModel
    @State private var showsSettings = false
    @Environment(InputRouter.self) private var router

    var body: some View {
        Menu {
            SettingsButton(isShown: $showsSettings)
            Button("Sign out", role: .destructive) { Task { await app.signOut() } }
        } label: {
            BarMenuIcon(symbol: "ellipsis")
        }
        .menuIndicator(.hidden)
        .barMenuStyle()
        .accessibilityLabel("More")
        .sheet(isPresented: $showsSettings, onDismiss: { router.focusActive() }) { SettingsSheet(app: app) }
    }
}
