import AgentMonCore
import SwiftUI

struct SessionScreen: View {
    let app: AppModel
    let session: TerminalSession
    @State private var draft = Draft()

    private var row: SessionRow? { app.fleet?.row(for: session.ref) }
    private var name: String { row?.session.name ?? "session" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { app.closeCurrent() } label: {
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
                TerminalPane(session: session, onClose: app.closeCurrent)
                MessageBox(session: session, name: name, draft: $draft)
            }
            .background(TerminalTheme.dark.background.color)
            .liftedByKeyboard()
        }
        .foregroundStyle(Palette.text)
        .background(Palette.background)
    }
}
