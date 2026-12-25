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
        BarMenu(title: "More", symbol: "ellipsis") {
            SettingsButton(isShown: $showsSettings)
            Button("Sign out", role: .destructive) { Task { await app.signOut() } }
        }
        .sheet(isPresented: $showsSettings, onDismiss: { router.focusActive() }) { SettingsSheet(app: app) }
    }
}

/// One button, as an upright Duo has no room for two beside the title. Neither is on while a
/// window is maximized.
struct ArrangementMenu: View {
    let workspace: Workspace

    var body: some View {
        BarMenu(title: "Layout", symbol: symbol(workspace.arrangement)) {
            option("Grid", .grid)
            option("Focus", .focus)
        }
    }

    private func option(_ name: String, _ arrangement: Arrangement) -> some View {
        Toggle(
            name, systemImage: symbol(arrangement),
            isOn: Binding { workspace.arrangement == arrangement } set: { _ in workspace.arrange(as: arrangement) })
    }

    private func symbol(_ arrangement: Arrangement) -> String {
        arrangement == .focus ? "rectangle.righthalf.inset.filled" : "square.grid.2x2"
    }
}

/// Goes to the next session that waits for an answer.
struct JumpButton: View {
    let workspace: Workspace

    var body: some View {
        if let row = workspace.nextBlocked, row.ref != workspace.active {
            Button { workspace.openSession(row.ref) } label: { JumpLabel(name: row.session.name) }
                .plainInOurBar()
                .accessibilityLabel("Go to \(row.session.name), needs you")
        }
    }
}
