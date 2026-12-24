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
        let scaled = NSView()
        var host: TerminalHost?
        var session: TerminalSession?

        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = true
            addSubview(scaled)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            take()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            take()
        }

        func layOutAgain() { needsLayout = true }

        func distanceFromTop(_ y: CGFloat, in view: NSView) -> CGFloat {
            bounds.height - convert(NSPoint(x: 0, y: view.bounds.maxY - y), from: view).y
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
            host.codeMoved()
        }
    }
#endif
