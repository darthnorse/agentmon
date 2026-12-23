import AgentMonCore
import Observation
import SwiftUI

enum AppCommand: Equatable {
    case esc, newline, selectTile(Int), copy, paste
}

/// The key presses the app acts on itself. Everything else, Ctrl+C included, is
/// left to the terminal.
///
/// - Parameter digit: The physical key in the digit row, so that Option+1 is the
///   same key on layouts where the row types something else.
func appCommand(digit: Int?, characters: String, modifiers: EventModifiers) -> AppCommand? {
    switch (modifiers.intersection([.shift, .control, .option, .command]), characters) {
    case (.shift, "\r"): .newline
    case (.command, "."): .esc
    case (.command, "c"): .copy
    case (.command, "v"): .paste
    case (.option, _): digit.map(AppCommand.selectTile)
    default: nil
    }
}

/// Sends the key row, hardware shortcuts and pastes to the active session.
@MainActor @Observable final class InputRouter {
    struct PendingPaste {
        let text: String
        let session: TerminalSession

        var question: String {
            let lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }.count
            return "Paste \(text.count) characters in \(lines) \(lines == 1 ? "line" : "lines")?"
        }
    }

    var session: TerminalSession?
    var pendingPaste: PendingPaste?
    @ObservationIgnored var onSelectTile: ((Int) -> Void)?

    func perform(_ command: AppCommand) {
        switch command {
        case .esc: session?.press(.esc)
        case .newline: session?.press(.newline)
        case .selectTile(let number): onSelectTile?(number)
        case .copy: copy()
        case .paste: pasteClipboard()
        }
    }

    func copy() {
        guard let session else { return }
        TerminalHost.host(for: session).copySelection()
    }

    func pasteClipboard() {
        if let text = Clipboard.text { paste(text) }
    }

    func paste(_ text: String) {
        guard let session else { return }
        if needsPasteConfirmation(text) {
            pendingPaste = PendingPaste(text: text, session: session)
        } else {
            session.sendText(text, submit: false)
        }
    }

    func confirmPaste() {
        guard let paste = pendingPaste else { return }
        pendingPaste = nil
        paste.session.sendText(paste.text, submit: false)
    }
}

extension View {
    func pasteConfirmation(_ router: InputRouter) -> some View {
        alert(
            router.pendingPaste?.question ?? "",
            isPresented: Binding { router.pendingPaste != nil } set: { if !$0 { router.pendingPaste = nil } }
        ) {
            Button("Paste") { router.confirmPaste() }
            Button("Cancel", role: .cancel) {}
        }
    }
}
