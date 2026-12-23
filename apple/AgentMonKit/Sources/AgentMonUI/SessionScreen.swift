import AgentMonCore
import SwiftUI

struct SessionScreen: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    private var row: SessionRow? { app.fleet?.row(for: ref) }
    private var name: String { row?.session.name ?? "session" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { workspace.presentation = .narrowHome } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(RoundButtonStyle())
                    .accessibilityLabel("All sessions")
                if let row {
                    StatusDot(state: app.state(row))
                    Text(name).font(.headline).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Palette.background)
            .zIndex(1)

            KeyboardLifted { lift in
                VStack(spacing: 0) {
                    TerminalPane(
                        session: workspace.session(for: ref), isActive: true, fontSize: app.settings.fontSize,
                        theme: app.settings.usesLightTerminal ? .light : .dark
                    ) {
                        workspace.close(ref)
                        workspace.presentation = .narrowHome
                    }
                    MessageBox(workspace: workspace, ref: ref, name: name)
                }
                .offset(y: -lift)
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
    }
}
