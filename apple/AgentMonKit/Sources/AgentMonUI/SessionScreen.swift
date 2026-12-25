import AgentMonCore
import SwiftUI

struct SessionScreen: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    var body: some View {
        WindowSpace(workspace: workspace) { lift, covered in
            SessionWindow(app: app, workspace: workspace, ref: ref)
                .covered(covered)
                .id(ref)
                .modifier(LiftedForActive(lift: lift, workspace: workspace))
        }
        .background(Palette.background)
        .topBar {
            Button("All sessions", systemImage: "chevron.left") { workspace.presentation = .narrowHome }.barButtonStyle()
        } middle: {
            TabBar(app: app, workspace: workspace).frame(maxWidth: .infinity)
        } actions: {
            PlanUsage(workspace: workspace)
            BarMenu(title: "Session", symbol: "ellipsis") {
                SessionMenu(app: app, workspace: workspace, ref: ref, closing: "Close tab")
            }
        }
        .foregroundStyle(Palette.text)
    }
}
