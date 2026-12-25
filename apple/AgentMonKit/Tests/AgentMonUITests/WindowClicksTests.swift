import SwiftUI
import Testing

@testable import AgentMonUI

@MainActor @Suite struct WindowClicksTests {
    /// A search that doubles its work at each level would freeze the app at the depth of a
    /// real window.
    @Test func aViewDeepInsideIsFoundInOneVisitEach() {
        let views = (0...20).map { _ in PlatformView() }
        for (outer, inner) in zip(views, views.dropFirst()) { outer.addSubview(inner) }
        var visits = 0
        let found = views[0].firstView {
            visits += 1
            return $0 === views.last
        }
        #expect(found === views.last)
        #expect(visits == views.count)
    }

    #if os(macOS)
        /// - Returns: whether it was a plain click, or nil if none was noticed.
        private func press(from start: NSPoint, to end: NSPoint) async throws -> Bool? {
            var isPlain: Bool?
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Color.red.onWindowClick { isPlain = $0 })
            window.contentView!.layoutSubtreeIfNeeded()
            for (type, place) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseUp, end)] {
                NSApplication.shared.sendEvent(
                    NSEvent.mouseEvent(
                        with: type, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(50))
            return isPlain
        }

        /// It selects text, also when it is released beside that.
        @Test func aPressThatMovedIsNoPlainClick() async throws {
            let start = NSPoint(x: 100, y: 100)
            #expect(try await press(from: start, to: start) == true)
            #expect(try await press(from: start, to: NSPoint(x: 102, y: 101)) == true)
            #expect(try await press(from: start, to: NSPoint(x: 100, y: 90)) == false)
            #expect(try await press(from: start, to: NSPoint(x: 300, y: 100)) == false)
        }
    #endif
}
