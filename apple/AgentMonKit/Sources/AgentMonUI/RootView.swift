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
            .onChange(of: app.current?.ref) { router.session = app.current }
    }

    @ViewBuilder private var content: some View {
        switch app.phase {
        case .launching: ProgressView()
        case .signedOut: LoginView(app: app)
        case .mustChangePassword: ChangePasswordView(app: app)
        case .ready:
            if let session = app.current {
                SessionScreen(app: app, session: session).id(session.ref)
            } else if let fleet = app.fleet {
                SessionListView(app: app, fleet: fleet)
            }
        }
    }
}
