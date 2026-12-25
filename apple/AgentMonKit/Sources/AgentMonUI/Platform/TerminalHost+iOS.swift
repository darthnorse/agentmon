#if os(iOS)
    import AgentMonCore
    import SwiftUI
    import UIKit

    extension TerminalContainerView: UIViewRepresentable {
        func makeUIView(context: Context) -> TerminalContainer { TerminalContainer() }
        func updateUIView(_ container: TerminalContainer, context: Context) { update(container) }
    }

    /// Shows a terminal at its own size when that fits. When another device has
    /// made it larger it is scaled down to the container's width, and can be
    /// pinched up to its own size and panned.
    final class TerminalContainer: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        private let scroller = UIScrollView()
        let scaled = UIView()
        var host: TerminalHost?
        var session: TerminalSession?
        private let single = UITapGestureRecognizer()
        private let double = UITapGestureRecognizer()
        private var wasActive = false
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

            // SwiftTerm gives the tap to a program that tracks the mouse and then
            // never shows the keyboard, so take the focus here as well. `focusActive`
            // does not open an on-screen one.
            let tap = UITapGestureRecognizer(target: self, action: #selector(focusTerminal))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            addGestureRecognizer(tap)

            double.numberOfTapsRequired = 2
            for use in [single, double] {
                use.addTarget(self, action: #selector(useSession))
                use.cancelsTouchesInView = false
                use.delegate = self
                addGestureRecognizer(use)
            }
        }

        @objc private func focusTerminal() { host?.focus() }

        /// Two taps select a word, which a new size would clear, but can also be what made
        /// the session the active one.
        @objc private func useSession(_ tap: UITapGestureRecognizer) {
            if tap === single || !wasActive { session?.use() }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if touch.tapCount == 1 { wasActive = session?.role == .active }
            return true
        }

        /// SwiftTerm tells a program of a tap only once it is not the first of two. That
        /// names a place in the old picture, so the size must not change before.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer
        ) -> Bool {
            recognizer === single && (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            take()
        }

        func layOutAgain() { setNeedsLayout() }

        func distanceFromTop(_ y: CGFloat, in view: UIView) -> CGFloat {
            convert(CGPoint(x: 0, y: view.bounds.minY + y), from: view).y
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
            scroller.isScrollEnabled = scale < 1 || content.height > bounds.height + 1
            scroller.pinchGestureRecognizer?.isEnabled = scale < 1
            pinToBottom()
            host.codeMoved()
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

        func scrollViewDidScroll(_ scrollView: UIScrollView) { host?.codeMoved() }
    }
#endif
