import AgentMonCore
import Observation
import SwiftUI

enum AppCommand: Equatable {
    case esc, newline, copy, paste
    case newSession, closeTile, nextWaiting, selectTile(Int)
    case toggleSidebar, showGrid, focus, maximize, biggerText, smallerText

    /// Its shortcut types something in a text field: Option+2 is @ on some layouts.
    var belongsToTextFields: Bool {
        switch self {
        case .newline, .selectTile: true
        default: false
        }
    }
}

struct Shortcut {
    let title: String
    let key: String
    let modifiers: EventModifiers
    let command: AppCommand

    /// Caught before the terminal sees them. Everything else, Ctrl+C included, is
    /// left to it.
    static let terminal = [
        Shortcut(title: "Escape", key: ".", modifiers: .command, command: .esc),
        Shortcut(title: "New Line", key: "\r", modifiers: .shift, command: .newline),
        Shortcut(title: "Copy", key: "c", modifiers: .command, command: .copy),
        Shortcut(title: "Paste", key: "v", modifiers: .command, command: .paste),
    ]

    static let all = terminal + [
        Shortcut(title: "New Session", key: "n", modifiers: .command, command: .newSession),
        Shortcut(title: "Close Tile", key: "w", modifiers: .command, command: .closeTile),
        Shortcut(title: "Next Waiting", key: "j", modifiers: .command, command: .nextWaiting),
        Shortcut(title: "Sidebar", key: "s", modifiers: [.control, .command], command: .toggleSidebar),
        Shortcut(title: "Grid", key: "g", modifiers: .command, command: .showGrid),
        Shortcut(title: "Focus", key: "f", modifiers: [.shift, .command], command: .focus),
        Shortcut(title: "Maximize", key: "m", modifiers: [.shift, .command], command: .maximize),
        Shortcut(title: "Bigger Text", key: "+", modifiers: .command, command: .biggerText),
        Shortcut(title: "Smaller Text", key: "-", modifiers: .command, command: .smallerText),
    ] + (1...9).map {
        Shortcut(title: "Session \($0)", key: "\($0)", modifiers: .option, command: .selectTile($0))
    }
}

/// - Parameter digit: The physical key in the digit row, so that Option+1 is the
///   same key on layouts where the row types something else.
func appCommand(digit: Int?, characters: String, modifiers: EventModifiers) -> AppCommand? {
    let modifiers = modifiers.intersection([.shift, .control, .option, .command])
    if modifiers == .option { return digit.map(AppCommand.selectTile) }
    return Shortcut.terminal.first { $0.key == characters && $0.modifiers == modifiers }?.command
}

/// Nil for anything but a web address.
func webLink(_ link: String) -> URL? {
    guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
        return nil
    }
    return url
}

/// Sends the key row, hardware shortcuts and pastes to the active session, if that
/// is a terminal.
@MainActor @Observable final class InputRouter {
    struct PendingPaste {
        let text: String
        let session: TerminalSession

        var question: String {
            let lines = text.split(omittingEmptySubsequences: false) { $0.isNewline }.count
            return "Paste \(text.count) characters in \(lines) \(lines == 1 ? "line" : "lines")?"
        }
    }

    var session: OpenSession? {
        // Or what is typed next would go on to the window that was active before.
        didSet {
            if session?.conversation != nil { TerminalHost.releaseKeyboard(of: self) }
            if let old = oldValue?.conversation, old !== session?.conversation {
                ComposerHost.host(for: old).releaseKeyboard()
            }
        }
    }
    var terminal: TerminalSession? { session?.terminal }
    var pendingPaste: PendingPaste?
    /// What a link says on screen needn't be where it leads.
    var pendingLink: URL?
    @ObservationIgnored var onSelectTile: ((Int) -> Void)?
    /// A terminal took the keyboard.
    @ObservationIgnored var onActivate: ((PaneRef) -> Void)?
    @ObservationIgnored var onFiles: (([IncomingFile], TerminalSession) -> Void)?

    func perform(_ command: AppCommand) {
        switch command {
        case .esc: terminal?.press(.esc)
        case .newline: terminal?.press(.newline)
        case .selectTile(let number): onSelectTile?(number)
        case .copy: copy()
        case .paste: pasteClipboard()
        default: break
        }
    }

    func copy() {
        guard let terminal else { return }
        TerminalHost.host(for: terminal).copySelection()
    }

    func pasteClipboard() { Clipboard.read(onFiles: attach, onText: pasteText()) }

    func attach(_ files: [IncomingFile]) {
        if let terminal { onFiles?(files, terminal) }
    }

    /// Text can take a while to arrive, and another session may be active by then.
    func pasteText() -> @MainActor (String) -> Void {
        { [weak self, terminal] text in
            guard let self, let terminal else { return }
            if needsPasteConfirmation(text) {
                pendingPaste = PendingPaste(text: text, session: terminal)
            } else {
                terminal.sendText(text, submit: false)
            }
        }
    }

    func follow(_ link: String) {
        if let url = webLink(link) { pendingLink = url }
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
