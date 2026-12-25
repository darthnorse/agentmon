import AgentMonCore

#if os(macOS)
    import AppKit
#else
    import GameController
    import UIKit
#endif

/// Keeps a view that is typed into: a terminal or a message box.
@MainActor protocol TypingHost: AnyObject {
    associatedtype Field: PlatformView
    var field: Field { get }
}

extension OpenSession {
    var host: any TypingHost {
        switch self {
        case .terminal(let session): TerminalHost.host(for: session)
        case .conversation(let session): ComposerHost.host(for: session)
        }
    }
}

extension TypingHost {
    var isInWindow: Bool { field.window != nil }

    #if os(macOS)
        var isFocused: Bool { field.window?.firstResponder === field }
        var isKeyboardFree: Bool { field.window.map { $0.firstResponder === $0 } ?? false }
        /// A sheet is a window of its own there, with its own keyboard focus.
        var isCovered: Bool { false }
        var hasCover: Bool { false }
        /// Does nothing while it is in no window.
        func focus() { field.window?.makeFirstResponder(field) }
        /// Takes the keyboard from whatever has it in the same window.
        func clearKeyboard() { field.window?.makeFirstResponder(nil) }
    #else
        var isFocused: Bool { field.isFirstResponder }
        var isKeyboardFree: Bool { field.window.map { !$0.holdsKeyboard } ?? false }

        private var cover: UIViewController? { field.window?.rootViewController?.presentedViewController }
        /// A sheet or an alert is in front, and keeps the keyboard.
        var isCovered: Bool { cover.map { !$0.isBeingDismissed } ?? false }
        /// Also while it closes, when the system gives the keyboard back to where it was.
        var hasCover: Bool { cover != nil }

        /// Does nothing while it is in no window.
        func focus() { _ = field.becomeFirstResponder() }
        /// Takes the keyboard from whatever has it in the same window, but for a sheet.
        func clearKeyboard() { if !isCovered { field.window?.endEditing(true) } }
    #endif
}

#if os(macOS)
    let hasHardwareKeyboard = true
#else
    extension UIView {
        fileprivate var holdsKeyboard: Bool {
            isFirstResponder && self is UITextInput || subviews.contains(where: \.holdsKeyboard)
        }
    }

    @MainActor var hasHardwareKeyboard: Bool {
        #if targetEnvironment(simulator)
            // There the Mac's keyboard always counts as one.
            UserDefaults.standard.bool(forKey: "hardwareKeyboard")
        #else
            GCKeyboard.coalesced != nil
        #endif
    }
#endif
