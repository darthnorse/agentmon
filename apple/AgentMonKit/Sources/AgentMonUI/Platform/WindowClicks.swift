import SwiftUI

struct WindowClick {
    /// Not if it moved or left text selected. On iPhone and iPad, not if it held on text,
    /// which selects a word.
    var isPlain = true
    /// It pressed a button or a link. Never so on the Mac.
    var pressesControl = false
    /// Not on the terminal of an iPhone or iPad, which still waits for a second tap.
    var isOver = true
}

extension View {
    /// Notices a click or tap anywhere in it, which still does what it does there.
    /// - Parameter isWanted: Asked when it begins.
    func onWindowClick(
        isWanted: @escaping () -> Bool = { true }, _ action: @escaping (WindowClick) -> Void
    ) -> some View {
        modifier(WindowClicks(isWanted: isWanted, action: action))
    }

    /// Clicks on it are not noticed by what it covers. On iPhone and iPad that is so anyway.
    func coversWindowClicks() -> some View {
        #if os(macOS)
            background(Cover())
        #else
            self
        #endif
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
        let isWanted: () -> Bool
        let action: (WindowClick) -> Void
        func body(content: Content) -> some View { content.background(ClickArea(isWanted: isWanted, action: action)) }
    }

    private struct Cover: NSViewRepresentable {
        func makeNSView(context: Context) -> CoverView { CoverView() }
        func updateNSView(_ view: CoverView, context: Context) {}
    }

    private final class CoverView: NSView {}

    private struct ClickArea: NSViewRepresentable {
        let isWanted: () -> Bool
        let action: (WindowClick) -> Void
        func makeNSView(context: Context) -> ClickAreaView { ClickAreaView() }
        func updateNSView(_ view: ClickAreaView, context: Context) {
            view.isWanted = isWanted
            view.action = action
        }
    }

    private final class ClickAreaView: NSView {
        var isWanted: () -> Bool = { true }
        var action: ((WindowClick) -> Void)?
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

        private func isCovered(at place: NSPoint) -> Bool {
            window?.contentView?.firstView { $0 is CoverView && $0.bounds.contains($0.convert(place, from: nil)) } != nil
        }

        private func notice(_ event: NSEvent) {
            let place = event.locationInWindow
            if event.type == .leftMouseDown {
                let isHere = event.window === window && visibleRect.contains(convert(place, from: nil))
                pressed = isHere && !isCovered(at: place) && isWanted() ? place : nil
            } else if let start = pressed {
                pressed = nil
                // A selection can end beside its text.
                let hasMoved = hypot(place.x - start.x, place.y - start.y) > 3
                // What is under it has yet to get the event, and can take the keyboard then.
                DispatchQueue.main.async { [weak self] in
                    let text = self?.window?.contentView?.hitTest(place) as? SelectableTextView
                    self?.action?(WindowClick(isPlain: !hasMoved && text?.hasSelection != true))
                }
            }
        }
    }
#else
    import UIKit

    private struct WindowClicks: ViewModifier {
        let isWanted: () -> Bool
        let action: (WindowClick) -> Void
        func body(content: Content) -> some View { content.gesture(WindowTap(isWanted: isWanted, action: action)) }
    }

    private struct WindowTap: UIGestureRecognizerRepresentable {
        let isWanted: () -> Bool
        let action: (WindowClick) -> Void

        func makeCoordinator(converter: CoordinateSpaceConverter) -> Beside { Beside() }

        func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
            let tap = UITapGestureRecognizer()
            tap.cancelsTouchesInView = false
            tap.delegate = context.coordinator
            return tap
        }

        func updateUIGestureRecognizer(_ tap: UITapGestureRecognizer, context: Context) {
            context.coordinator.isWanted = isWanted
        }

        func handleUIGestureRecognizerAction(_ tap: UITapGestureRecognizer, context: Context) {
            guard tap.state == .ended else { return }
            let touched = sequence(first: context.coordinator.view, next: { $0?.superview })
            let isHold = context.coordinator.isHeld && touched.contains { $0 is SelectableTextView }
            // This comes before the text's own double tap, so what is selected now is from an
            // earlier one. Without the keyboard it no longer shows.
            if !isHold { _ = tap.view?.window?.selectedText?.resignFirstResponder() }
            // What a control has of its own for taps, a button of SwiftUI's too, has ended by now.
            let others = context.coordinator.touch?.gestureRecognizers?.filter { $0 !== tap } ?? []
            action(WindowClick(
                isPlain: !isHold,
                pressesControl: others.contains { $0.state == .ended },
                isOver: !touched.contains { $0 is TerminalContainer }))
        }

        final class Beside: NSObject, UIGestureRecognizerDelegate {
            var isWanted: () -> Bool = { true }
            weak var touch: UITouch?
            /// Where it began. After a hold the touch itself no longer knows.
            weak var view: UIView?
            private var start: TimeInterval = 0
            /// As long as the system's text waits before it selects a word.
            var isHeld: Bool { touch.map { $0.timestamp - start >= 0.5 } ?? false }

            func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                self.touch = touch
                view = touch.view
                start = touch.timestamp
                return isWanted()
            }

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
