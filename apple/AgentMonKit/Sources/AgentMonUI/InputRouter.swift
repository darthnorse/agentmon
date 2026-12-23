import AgentMonCore
import Observation
import SwiftUI

enum AppCommand: Equatable {
    case esc, newline, selectTile(Int), copy, paste
}

struct Shortcut {
    let title: String
    let key: String
    let modifiers: EventModifiers
    let command: AppCommand

    /// Everything else, Ctrl+C included, is left to the terminal.
    static let all = [
        Shortcut(title: "Escape", key: ".", modifiers: .command, command: .esc),
        Shortcut(title: "New Line", key: "\r", modifiers: .shift, command: .newline),
        Shortcut(title: "Copy", key: "c", modifiers: .command, command: .copy),
        Shortcut(title: "Paste", key: "v", modifiers: .command, command: .paste),
    ]
}

/// - Parameter digit: The physical key in the digit row, so that Option+1 is the
///   same key on layouts where the row types something else.
func appCommand(digit: Int?, characters: String, modifiers: EventModifiers) -> AppCommand? {
    let modifiers = modifiers.intersection([.shift, .control, .option, .command])
    if modifiers == .option { return digit.map(AppCommand.selectTile) }
    return Shortcut.all.first { $0.key == characters && $0.modifiers == modifiers }?.command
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
    /// A link whose text may say one thing and lead to another.
    var pendingLink: URL?
    @ObservationIgnored var onSelectTile: ((Int) -> Void)?
    /// A terminal took the keyboard.
    @ObservationIgnored var onActivate: ((PaneRef) -> Void)?
    @ObservationIgnored var onFiles: (([IncomingFile], TerminalSession) -> Void)?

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

    func pasteClipboard() { Clipboard.read(onFiles: attach, onText: pasteText()) }

    func attach(_ files: [IncomingFile]) {
        if let session { onFiles?(files, session) }
    }

    /// Text can take a while to arrive, and another session may be active by then.
    func pasteText() -> @MainActor (String) -> Void {
        { [weak self, session] text in
            guard let self, let session else { return }
            if needsPasteConfirmation(text) {
                pendingPaste = PendingPaste(text: text, session: session)
            } else {
                session.sendText(text, submit: false)
            }
        }
    }

    /// - Parameter isHidden: The program chose the address, which needn't be the
    ///   text on screen.
    func follow(_ link: String, isHidden: Bool) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        if isHidden { pendingLink = url } else { openInBrowser(url) }
    }

    func confirmPaste() {
        guard let paste = pendingPaste else { return }
        pendingPaste = nil
        paste.session.sendText(paste.text, submit: false)
    }
}

extension View {
    func confirmations(_ router: InputRouter) -> some View {
        @Bindable var router = router
        return alert(
            router.pendingPaste?.question ?? "",
            isPresented: Binding(showing: $router.pendingPaste)
        ) {
            Button("Paste") { router.confirmPaste() }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            "Open this link?",
            isPresented: Binding(showing: $router.pendingLink),
            presenting: router.pendingLink
        ) { url in
            Button("Open") { openInBrowser(url) }
            Button("Cancel", role: .cancel) {}
        } message: { url in
            Text(url.absoluteString)
        }
    }
}

extension View {
    func onFileDrop(_ take: @escaping ([IncomingFile]) -> Void) -> some View {
        onDrop(of: [.item], isTargeted: nil) { items in
            let files = items.compactMap(IncomingFile.init(provider:))
            if !files.isEmpty { take(files) }
            return !files.isEmpty
        }
    }
}

extension Binding where Value == Bool {
    /// True while there is something to show. Dismissing it takes that away.
    @MainActor init<Item: Sendable>(showing item: Binding<Item?>) {
        self.init { item.wrappedValue != nil } set: { if !$0 { item.wrappedValue = nil } }
    }
}
