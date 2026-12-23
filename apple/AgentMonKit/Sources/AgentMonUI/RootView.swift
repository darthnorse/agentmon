import AgentMonCore
import SwiftUI

public struct RootView: View {
    @State private var app = AppModel()
    @State private var router = InputRouter()

    public init() {}

    public var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background)
            .environment(router)
            .pasteConfirmation(router)
            .modifier(HardwareKeys(router: router))
            .followsLifecycle(of: app)
            .preferredColorScheme(.dark)
            .task { await app.launch() }
            .onChange(of: activeSession?.ref, initial: true) { router.session = activeSession }
    }

    private var activeSession: TerminalSession? {
        app.workspace.flatMap { workspace in workspace.active.map(workspace.session) }
    }

    @ViewBuilder private var content: some View {
        switch app.phase {
        case .launching: ProgressView()
        case .signedOut: LoginView(app: app)
        case .mustChangePassword: ChangePasswordView(app: app)
        case .ready:
            if let workspace = app.workspace, let fleet = app.fleet {
                if workspace.presentation == .narrowSession, let session = activeSession {
                    SessionScreen(app: app, workspace: workspace, session: session).id(session.ref)
                } else {
                    SessionListView(app: app, fleet: fleet, workspace: workspace)
                }
            }
        }
    }
}
