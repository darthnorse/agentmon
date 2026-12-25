import AgentMonCore
import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// The `arrowEdge` of a popover that opens above its view, where the on-screen keyboard
/// leaves room. A Mac takes it for that edge of the view, and an iPad for the edge of the
/// popover that has the arrow.
#if os(macOS)
    let popoverAboveEdge = Edge.top
#else
    let popoverAboveEdge = Edge.bottom
#endif

/// Pointers need less room than fingers.
#if os(macOS)
    let controlLength: CGFloat = 34
    let listRowHeight: CGFloat = 32
    /// Room for the window's own buttons.
    let titleBarHeight: CGFloat = 52
    let trafficLightsWidth: CGFloat = 72
#else
    let controlLength: CGFloat = 44
    let listRowHeight: CGFloat = 44
    let titleBarHeight: CGFloat = 0
    let trafficLightsWidth: CGFloat = 0
#endif

extension View {
    func underTitleBar() -> some View {
        #if os(macOS)
            ignoresSafeArea(.container, edges: .top)
        #else
            self
        #endif
    }

    /// A Mac sheet is only as large as its content says.
    func sheetSize(isTall: Bool) -> some View {
        #if os(macOS)
            frame(width: 420, height: isTall ? 620 : 440)
        #else
            presentationDetents(isTall ? [.large] : [.medium, .large])
        #endif
    }

    /// The part that is lifted while its context menu is open. A Mac lifts nothing.
    func lifted(as shape: some Shape) -> some View {
        #if os(macOS)
            self
        #else
            contentShape(.contextMenuPreview, shape)
        #endif
    }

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
                // Launched in the background, it never resigns.
                .onAppear { app.isInFront(NSApplication.shared.isActive) }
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

@MainActor func openInBrowser(_ url: URL) {
    #if os(macOS)
        NSWorkspace.shared.open(url)
    #else
        UIApplication.shared.open(url)
    #endif
}
