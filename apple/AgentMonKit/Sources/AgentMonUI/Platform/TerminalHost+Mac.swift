#if os(macOS)
    import AgentMonCore
    import AppKit
    import SwiftUI

    let deviceName = "Mac"

    extension TerminalContainerView: NSViewRepresentable {
        func makeNSView(context: Context) -> TerminalContainer { TerminalContainer() }
        func updateNSView(_ container: TerminalContainer, context: Context) { update(container) }
    }

    /// Shows a terminal at its own size when that fits, and scaled down to the
    /// container's width when another device has made it larger.
    final class TerminalContainer: NSView {
        private let scaled = NSView()
        private var host: TerminalHost?
        private var session: TerminalSession?
        var isActive = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = true
            addSubview(scaled)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func show(_ host: TerminalHost, _ session: TerminalSession) {
            if host !== self.host { scaled.addSubview(host.view) }
            self.host = host
            self.session = session
            needsLayout = true
        }

        /// Not in `show`, which still runs once for a container being replaced.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let host, host.view.superview !== scaled else { return }
            scaled.addSubview(host.view)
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
