import AgentMonCore
import SwiftUI

struct SessionScreen: View {
    let app: AppModel
    let workspace: Workspace
    let session: TerminalSession

    private var row: SessionRow? { app.fleet?.row(for: session.ref) }
    private var name: String { row?.session.name ?? "session" }

    private var draft: Binding<Draft> {
        Binding { workspace.drafts[session.ref] ?? Draft() } set: { workspace.drafts[session.ref] = $0 }
    }

    private func close() {
        workspace.close(session.ref)
        workspace.presentation = .narrowHome
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { workspace.presentation = .narrowHome } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(Palette.raised, in: .circle)
                        .overlay { Circle().strokeBorder(Palette.ring) }
                }
                .buttonStyle(.plain)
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

            VStack(spacing: 0) {
                TerminalPane(session: session, onClose: close)
                MessageBox(session: session, name: name, draft: draft)
            }
            .background(TerminalTheme.dark.background.color)
            .liftedByKeyboard()
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
    }
}
