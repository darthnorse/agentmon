#if os(macOS)
    import AgentMonCore
    import AppKit
    import SwiftUI

    let deviceName = "Mac"

    struct TerminalContainerView: NSViewRepresentable {
        let session: TerminalSession
        let shownSize: GridSize?
        let fontSize: CGFloat
        let theme: TerminalTheme
        let router: InputRouter

        func makeNSView(context: Context) -> TerminalContainer { TerminalContainer() }

        func updateNSView(_ container: TerminalContainer, context: Context) {
            let host = TerminalHost.host(for: session)
            host.fontSize = fontSize
            host.apply(theme)
            host.router = router
            container.show(host, session)
        }
    }

    /// Shows a terminal at its own size when that fits, and scaled down to the
    /// container's width when another device has made it larger.
    final class TerminalContainer: NSView {
        private let scaled = NSView()
        private var host: TerminalHost?
        private var session: TerminalSession?

        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = true
            addSubview(scaled)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func show(_ host: TerminalHost, _ session: TerminalSession) {
            if host !== self.host || host.view.window == nil { scaled.addSubview(host.view) }
            self.host = host
            self.session = session
            needsLayout = true
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let host, let session, host.view.superview === scaled else { return }
            if let fitting = fittingGrid(in: bounds.size, cell: host.cellSize) { session.setWanted(fitting) }
            let content = host.view.frame.size
            let scale = terminalScale(content: content, viewWidth: bounds.width)
            scaled.frame = NSRect(x: 0, y: 0, width: content.width * scale, height: content.height * scale)
            scaled.setBoundsSize(content)
        }
    }
#endif
