#if os(macOS)
    import AppKit
    import SwiftUI
    import TestSupport

    /// What the tests of hosted views do with a window.
    extension NSWindow {
        static func hosting(_ size: CGSize, styleMask: StyleMask = []) -> NSWindow {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size), styleMask: styleMask, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            // SwiftUI makes accessibility elements only once something like VoiceOver asks.
            NSApplication.shared.perform(
                Selector(("accessibilitySetValue:forAttribute:")), with: true, with: "AXEnhancedUserInterface")
            return window
        }

        func show(_ view: some View) {
            contentView = NSHostingView(rootView: view)
            contentView!.layoutSubtreeIfNeeded()
        }

        /// Without the hidden ones, which a list keeps for later.
        func all<Kind: NSView>(_ kind: Kind.Type, in view: NSView? = nil) -> [Kind] {
            let view = view ?? contentView!
            return view.isHidden ? [] : [view as? Kind].compactMap(\.self) + view.subviews.flatMap { all(kind, in: $0) }
        }

        /// SwiftUI's own elements have the methods of `NSAccessibilityProtocol`, but not the protocol.
        var elements: [AnyObject] {
            func all(_ element: AnyObject) -> [AnyObject] {
                [element] + ((element.accessibilityChildren?() ?? []) ?? []).flatMap { all($0 as AnyObject) }
            }
            return all(contentView!)
        }

        func buttons(_ label: String) -> [AnyObject] {
            elements.filter { $0.accessibilityRole?() == .button && $0.accessibilityLabel?() == label }
        }

        /// SwiftUI has drawn, and drawn again what came of that.
        func settled() async throws {
            var frames: [NSRect] = [], quiet = 0
            try await eventually {
                let now = self.all(NSView.self).map { $0.convert($0.bounds, to: nil) }
                quiet = now == frames ? quiet + 1 : 0
                frames = now
                return quiet == 10
            }
        }

        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }

        private func send(_ type: NSEvent.EventType, _ point: NSPoint) { NSApplication.shared.sendEvent(event(type, point)) }

        func press(_ path: NSPoint..., meanwhile: () -> Void = {}) {
            send(.leftMouseDown, path[0])
            for point in path.dropFirst() { send(.leftMouseDragged, point) }
            meanwhile()
            send(.leftMouseUp, path.last!)
        }
    }
#endif
