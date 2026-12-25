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
            .managesSessions(manager, in: app)
            .environment(router)
            .environment(manager)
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
                    .modifier(DrawerHost(app: app, workspace: workspace, size: space.size))
                    .onChange(of: isWide(space.size), initial: true) { _, isWide in
                        workspace.fit(isWide: isWide)
                    }
                }
                .ignoresSafeArea(.keyboard)
                .onAppear { router.serve(workspace) }
            }
        }
    }
}
