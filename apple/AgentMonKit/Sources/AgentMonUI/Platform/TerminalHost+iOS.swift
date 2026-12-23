#if os(iOS)
    import AgentMonCore
    import SwiftUI
    import UIKit

    /// Only ever shown as a name. Layout depends on space alone.
    @MainActor var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    struct TerminalContainerView: UIViewRepresentable {
        let session: TerminalSession
        let shownSize: GridSize?
        let fontSize: CGFloat
        let theme: TerminalTheme

        func makeUIView(context: Context) -> TerminalContainer { TerminalContainer() }

        func updateUIView(_ container: TerminalContainer, context: Context) {
            let host = TerminalHost.host(for: session)
            host.fontSize = fontSize
            host.apply(theme)
            container.show(host, session)
        }
    }

    /// Shows a terminal at its own size when that fits. When another device has
    /// made it larger it is scaled down to the container's width, and can be
    /// pinched up to its own size and panned.
    final class TerminalContainer: UIView, UIScrollViewDelegate {
        private let scroller = UIScrollView()
        private let scaled = UIView()
        private var host: TerminalHost?
        private var session: TerminalSession?
        private var laidOut: (container: CGSize, content: CGSize) = (.zero, .zero)

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            scroller.delegate = self
            scroller.contentInsetAdjustmentBehavior = .never
            scroller.showsHorizontalScrollIndicator = false
            scroller.showsVerticalScrollIndicator = false
            scroller.bouncesZoom = false
            scroller.maximumZoomScale = 1
            scroller.addSubview(scaled)
            addSubview(scroller)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        func show(_ host: TerminalHost, _ session: TerminalSession) {
            if host !== self.host || host.view.window == nil { scaled.addSubview(host.view) }
            self.host = host
            self.session = session
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let host, let session, host.view.superview === scaled else { return }
            if let fitting = fittingGrid(in: bounds.size, cell: host.cellSize) { session.setWanted(fitting) }
            let content = host.view.frame.size
            guard laidOut != (bounds.size, content) else { return }
            laidOut = (bounds.size, content)

            let scale = terminalScale(content: content, viewWidth: bounds.width)
            scroller.frame = bounds
            scroller.minimumZoomScale = 1
            scroller.zoomScale = 1
            scaled.frame = CGRect(origin: .zero, size: content)
            scroller.contentSize = content
            scroller.minimumZoomScale = scale
            scroller.zoomScale = scale
            scroller.isScrollEnabled = scale < 1
            scroller.pinchGestureRecognizer?.isEnabled = scale < 1
            pinToBottom()
        }

        private func pinToBottom() {
            let spare = bounds.height - scroller.contentSize.height
            scroller.contentInset.top = max(0, spare)
            scroller.contentOffset = CGPoint(x: 0, y: -spare)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { scaled }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            scroller.contentInset.top = max(0, bounds.height - scroller.contentSize.height)
        }
    }
#endif
