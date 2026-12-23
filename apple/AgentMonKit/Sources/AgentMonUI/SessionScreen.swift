import AgentMonCore
import SwiftUI

struct SessionScreen: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    private var name: String { app.fleet?.row(for: ref)?.session.name ?? "session" }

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
                    TerminalPane(
                        session: workspace.session(for: ref), isActive: true, fontSize: app.settings.fontSize,
                        theme: app.settings.usesLightTerminal ? .light : .dark
                    ) { workspace.close(ref) }
                    .id(ref)
                    MessageBox(workspace: workspace, ref: ref, name: name)
                }
                .offset(y: -lift)
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
    }
}
