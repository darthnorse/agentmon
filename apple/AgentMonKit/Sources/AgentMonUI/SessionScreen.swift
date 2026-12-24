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
                SessionWindow(app: app, workspace: workspace, ref: ref) {
                    workspace.close(ref)
                }
                .onWindowClick { workspace.activate(ref, takesKeyboard: $0) }
                .id(ref)
                .modifier(LiftedForActive(lift: lift, workspace: workspace))
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
    }
}
