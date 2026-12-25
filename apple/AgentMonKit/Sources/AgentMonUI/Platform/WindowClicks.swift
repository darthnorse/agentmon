import SwiftUI

extension View {
    /// Notices a click or tap anywhere in it, which still does what it does there. On the
    /// Mac it is not a plain one if it moved or left text selected.
    func onWindowClick(_ action: @escaping (_ isPlain: Bool) -> Void) -> some View {
        modifier(WindowClicks(action: action))
    }
}

extension PlatformView {
    /// Itself, or the first one inside it.
    func firstView(where matches: (PlatformView) -> Bool) -> PlatformView? {
        if matches(self) { return self }
        for view in subviews {
            if let found = view.firstView(where: matches) { return found }
        }
        return nil
    }
}

#if os(macOS)
    import AppKit

    private struct WindowClicks: ViewModifier {
        let action: (Bool) -> Void
        func body(content: Content) -> some View { content.background(ClickArea(action: action)) }
    }

    private struct ClickArea: NSViewRepresentable {
        let action: (Bool) -> Void
        func makeNSView(context: Context) -> ClickAreaView { ClickAreaView() }
        func updateNSView(_ view: ClickAreaView, context: Context) { view.action = action }
    }

    private final class ClickAreaView: NSView {
        var action: ((Bool) -> Void)?
        private var monitor: Any?
        private var pressed: NSPoint?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
                [weak self] in
                self?.notice($0)
                return $0
            }
        }

        private func notice(_ event: NSEvent) {
            let place = event.locationInWindow
            if event.type == .leftMouseDown {
                pressed = event.window === window && visibleRect.contains(convert(place, from: nil)) ? place : nil
            } else if let start = pressed {
                pressed = nil
                // A selection can end beside its text.
                let hasMoved = hypot(place.x - start.x, place.y - start.y) > 3
                // What is under it has yet to get the event, and can take the keyboard then.
                DispatchQueue.main.async { [weak self] in
                    let text = self?.window?.contentView?.hitTest(place) as? SelectableTextView
                    self?.action?(!hasMoved && text?.hasSelection != true)
                }
            }
        }
    }
#else
    import UIKit

    private struct WindowClicks: ViewModifier {
        let action: (Bool) -> Void
        func body(content: Content) -> some View { content.gesture(WindowTap(action: action)) }
    }

    private struct WindowTap: UIGestureRecognizerRepresentable {
        let action: (Bool) -> Void

        func makeCoordinator(converter: CoordinateSpaceConverter) -> Beside { Beside() }

        func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
            let tap = UITapGestureRecognizer()
            tap.cancelsTouchesInView = false
            tap.delegate = context.coordinator
            return tap
        }

        func handleUIGestureRecognizerAction(_ tap: UITapGestureRecognizer, context: Context) {
            guard tap.state == .ended else { return }
            // This comes before the text's own double tap, so what is selected now is from an
            // earlier one. Without the keyboard it no longer shows.
            _ = tap.view?.window?.selectedText?.resignFirstResponder()
            action(true)
        }

        final class Beside: NSObject, UIGestureRecognizerDelegate {
            func gestureRecognizer(
                _: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
            ) -> Bool { true }
        }
    }

    extension UIView {
        /// Message text has the keyboard only while some of it is selected.
        fileprivate var selectedText: SelectableTextView? {
            firstView { $0 is SelectableTextView && $0.isFirstResponder } as? SelectableTextView
        }
    }
#endif
