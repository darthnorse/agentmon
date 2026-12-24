import AgentMonCore
import SwiftUI

struct SessionScreen: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { workspace.presentation = .narrowHome } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(RoundButtonStyle())
                    .accessibilityLabel("All sessions")
                TabBar(app: app, workspace: workspace)
            }
            .padding(.leading, 10)
            .padding(.vertical, 7)
            .background(Palette.background)
            .zIndex(1)

            KeyboardLifted { lift in
                VStack(spacing: 0) {
                    SessionWindow(workspace: workspace, ref: ref, settings: app.settings, isActive: true) {
                        workspace.close(ref)
                    }
                    .id(ref)
                    if workspace.terminal(for: ref) != nil {
                        MessageBox(app: app, workspace: workspace, ref: ref)
                    }
                }
                .offset(y: -lift)
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
    }
}
