import AgentMonCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

extension View {
    /// For addresses and user names, which autocorrect would spoil.
    func plainText() -> some View {
        #if os(macOS)
            autocorrectionDisabled()
        #else
            autocorrectionDisabled().textInputAutocapitalization(.never)
        #endif
    }

    /// Tells the app when it is, and isn't, being looked at.
    func followsLifecycle(of app: AppModel) -> some View { modifier(Lifecycle(app: app)) }
}

private struct Lifecycle: ViewModifier {
    let app: AppModel

    #if os(macOS)
        func body(content: Content) -> some View {
            content
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    app.isInFront(true)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    app.isInFront(false)
                }
        }
    #else
        @Environment(\.scenePhase) private var scenePhase

        func body(content: Content) -> some View {
            content.onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active: app.enteredForeground()
                case .background: app.enteredBackground()
                default: break
                }
            }
        }
    #endif
}
