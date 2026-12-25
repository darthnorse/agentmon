import AgentMonCore
import SwiftUI

struct SessionScreen: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    var body: some View {
        VStack(spacing: 0) {
            if !hasSystemBar {
                HStack(spacing: 6) {
                    backButton
                    TabBar(app: app, workspace: workspace)
                }
                .padding(.leading, 10)
                .padding(.vertical, 7)
                .background(Palette.background)
                .zIndex(1)
            }

            WindowSpace(workspace: workspace) { lift, covered in
                SessionWindow(app: app, workspace: workspace, ref: ref)
                    .covered(covered)
                    .id(ref)
                    .modifier(LiftedForActive(lift: lift, workspace: workspace))
            }
        }
        .background(Palette.background)
        .systemBar {
            ToolbarItem(placement: .cancellationAction) { backButton }
            ToolbarItem(placement: .principal) {
                TabBar(app: app, workspace: workspace).frame(maxWidth: .infinity)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("Session", systemImage: "ellipsis") {
                    SessionMenu(app: app, workspace: workspace, ref: ref, closing: "Close tab")
                }
            }
        }
        .foregroundStyle(Palette.text)
    }

    private var backButton: some View {
        Button("All sessions", systemImage: "chevron.left") { workspace.presentation = .narrowHome }.barButtonStyle()
    }
}
