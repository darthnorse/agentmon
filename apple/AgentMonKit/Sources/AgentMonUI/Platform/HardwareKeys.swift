import SwiftUI

/// The digit on a key of the top row, by its position on the keyboard.
func digit(macKeyCode: Int) -> Int? {
    [18, 19, 20, 21, 23, 22, 26, 28, 25].firstIndex(of: macKeyCode).map { $0 + 1 }
}

#if os(macOS)
    import AppKit

    /// SwiftTerm's `keyDown` and `becomeFirstResponder` can't be overridden, so
    /// shortcuts are caught before they reach it, and a click that gives a terminal
    /// the keyboard is noticed here.
    struct HardwareKeys: ViewModifier {
        let router: InputRouter
        @State private var monitor: Any?

        func body(content: Content) -> some View {
            content
                .onAppear {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
                        if event.type == .leftMouseDown {
                            DispatchQueue.main.async {
                                (event.window?.firstResponder as? SessionTerminalView)?.onFocus?()
                            }
                            return event
                        }
                        guard
                            let command = appCommand(
                                digit: digit(macKeyCode: Int(event.keyCode)),
                                characters: event.charactersIgnoringModifiers ?? "",
                                modifiers: event.modifierFlags.swiftUI)
                        else { return event }
                        switch event.window?.firstResponder {
                        case is SessionTerminalView: router.perform(command)
                        case let box as MessageTextView where command == .esc: box.onEscape?()
                        // The menus would take it first.
                        case let field as NSTextView where command.belongsToTextFields: field.keyDown(with: event)
                        default: return event
                        }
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
            // The system has already turned ⌘. into this.
            if characters == UIKeyCommand.inputEscape, keyCode != .keyboardEscape { return .esc }
            let position = keyCode.rawValue - UIKeyboardHIDUsage.keyboard1.rawValue
            return AgentMonUI.appCommand(
                digit: (0..<9).contains(position) ? position + 1 : nil,
                characters: charactersIgnoringModifiers, modifiers: modifierFlags.swiftUI)
        }
    }

    private let modifierPairs: [(UIKeyModifierFlags, EventModifiers)] = [
        (.shift, .shift), (.control, .control), (.alternate, .option), (.command, .command),
    ]

    extension UIKeyModifierFlags {
        fileprivate var swiftUI: EventModifiers { EventModifiers(modifierPairs.filter { contains($0.0) }.map(\.1)) }
    }

    extension EventModifiers {
        var uiKit: UIKeyModifierFlags { UIKeyModifierFlags(modifierPairs.filter { contains($0.1) }.map(\.0)) }
    }
#endif
