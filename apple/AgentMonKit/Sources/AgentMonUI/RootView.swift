import AgentMonCore
import SwiftUI

struct RootView: View {
    @State private var app: AppModel
    @State private var router = InputRouter()
    @State private var manager = SessionManager()

    init(app: AppModel = AppModel()) { _app = State(initialValue: app) }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.background)
            .focusedSceneValue(\.appCommands, AppCommands(app: app, router: router, manager: manager))
            .environment(router)
            .environment(manager)
            .managesSessions(manager, in: app)
            .confirmations(router)
            .alerts(of: app)
            .modifier(HardwareKeys(router: router))
            .followsLifecycle(of: app)
            .preferredColorScheme(.dark)
            .task {
                await app.launch()
                for await key in Notifications.shared.opened { await app.open(key) }
            }
            .onChange(of: app.phase) { if app.phase == .signedOut { Notifications.shared.removeAll() } }
            .onChange(of: activeSession.map(ObjectIdentifier.init), initial: true) { router.session = activeSession }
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
                GeometryReader { space in
                    Group {
                        if isWide(space.size) {
                            WideLayout(app: app, fleet: fleet, workspace: workspace, size: space.size)
                        } else if workspace.presentation == .narrowSession, let active = workspace.active {
                            SessionScreen(app: app, workspace: workspace, ref: active)
                        } else {
                            SessionListView(app: app, fleet: fleet, workspace: workspace)
                        }
                    }
                    .onChange(of: isWide(space.size), initial: true) { _, isWide in
                        workspace.fit(isWide: isWide)
                    }
                }
                .ignoresSafeArea(.keyboard)
                .onAppear {
                    router.onActivate = { workspace.activate($0) }
                    router.onSelectTile = { workspace.selectTile($0) }
                    router.onFiles = { files, session in
                        let isTyped = TerminalHost.host(for: session).takesTyping
                        workspace.attach(files, to: session.ref, typed: isTyped)
                        // Its message box shows them.
                        if !isTyped { workspace.activate(session.ref) }
                    }
                }
            }
        }
    }
}
