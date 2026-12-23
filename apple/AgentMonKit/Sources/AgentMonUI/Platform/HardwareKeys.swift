import SwiftUI

/// The digit on a key of the top row, by its position on the keyboard.
func digit(macKeyCode: Int) -> Int? {
    [18, 19, 20, 21, 23, 22, 26, 28, 25].firstIndex(of: macKeyCode).map { $0 + 1 }
}

#if os(macOS)
    import AppKit

    /// SwiftTerm's `keyDown` can't be overridden, so shortcuts are caught before
    /// they reach it, and only while a terminal has the keyboard.
    struct HardwareKeys: ViewModifier {
        let router: InputRouter
        @State private var monitor: Any?

        func body(content: Content) -> some View {
            content
                .onAppear {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        guard event.window?.firstResponder is SessionTerminalView,
                            let command = appCommand(
                                digit: digit(macKeyCode: Int(event.keyCode)),
                                characters: event.charactersIgnoringModifiers ?? "",
                                modifiers: event.modifierFlags.swiftUI)
                        else { return event }
                        router.perform(command)
                        return nil
                    }
                }
                .onDisappear {
                    monitor.map(NSEvent.removeMonitor)
                    monitor = nil
                }
        }
    }

    extension NSEvent.ModifierFlags {
        fileprivate var swiftUI: EventModifiers {
            var modifiers: EventModifiers = []
            if contains(.shift) { modifiers.insert(.shift) }
            if contains(.control) { modifiers.insert(.control) }
            if contains(.option) { modifiers.insert(.option) }
            if contains(.command) { modifiers.insert(.command) }
            return modifiers
        }
    }
#else
    import UIKit

    /// On iPhone and iPad the terminal view and the message field catch these
    /// themselves.
    struct HardwareKeys: ViewModifier {
        let router: InputRouter
        func body(content: Content) -> some View { content }
    }

    extension UIKey {
        var appCommand: AppCommand? {
            let position = keyCode.rawValue - UIKeyboardHIDUsage.keyboard1.rawValue
            return AgentMonUI.appCommand(
                digit: (0..<9).contains(position) ? position + 1 : nil,
                characters: charactersIgnoringModifiers, modifiers: modifierFlags.swiftUI)
        }
    }

    extension UIKeyModifierFlags {
        fileprivate var swiftUI: EventModifiers {
            var modifiers: EventModifiers = []
            if contains(.shift) { modifiers.insert(.shift) }
            if contains(.control) { modifiers.insert(.control) }
            if contains(.alternate) { modifiers.insert(.option) }
            if contains(.command) { modifiers.insert(.command) }
            return modifiers
        }
    }
#endif
