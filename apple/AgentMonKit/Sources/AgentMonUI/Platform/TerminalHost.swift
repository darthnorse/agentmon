import AgentMonCore
import SwiftTerm
import SwiftUI

#if os(macOS)
    import AppKit
    typealias PlatformColor = NSColor
    typealias PlatformFont = NSFont
#else
    import UIKit
    typealias PlatformColor = UIColor
    typealias PlatformFont = UIFont
#endif

/// The terminal view behind one session, kept for as long as the session is open.
/// Containers borrow it, so changing layout keeps its contents and scrollback.
@MainActor final class TerminalHost: TerminalSurface {
    static let defaultFontSize: CGFloat = 13

    let view: SessionTerminalView
    private let delegate: Delegate
    private weak var session: TerminalSession?
    private var grid = GridSize(cols: 80, rows: 24)

    /// Where the view sends pastes and shortcuts instead of handling them itself.
    var router: InputRouter? {
        didSet { if router !== oldValue { view.attach(router) } }
    }

    static func host(for session: TerminalSession) -> TerminalHost {
        if let host = session.surface as? TerminalHost { return host }
        let host = TerminalHost(session)
        session.surface = host
        return host
    }

    private init(_ session: TerminalSession) {
        self.session = session
        var options = TerminalOptions.default
        options.scrollback = 5000
        options.kittyClipboardPolicy = []
        // Set by the UI tests.
        if UserDefaults.standard.bool(forKey: "steadyCursor") { options.cursorStyle = .steadyBlock }
        view = SessionTerminalView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 400), font: Self.font(Self.defaultFontSize), options: options)
        delegate = Delegate(session)
        view.terminalDelegate = delegate
        #if os(iOS)
            view.accessibilityIdentifier = "terminal"
        #endif
        apply(.dark)
        setGrid(grid)
    }

    var fontSize = defaultFontSize {
        didSet {
            guard fontSize != oldValue else { return }
            view.font = Self.font(fontSize)
            setGrid(grid)
            // The new font reflowed the text before the frame caught up with it.
            session?.repaint()
        }
    }

    func focus() {
        #if os(macOS)
            view.window?.makeFirstResponder(view)
        #else
            _ = view.becomeFirstResponder()
        #endif
    }

    func copySelection() {
        if view.getSelection()?.isEmpty == false { view.copy(self) }
    }

    var cellSize: CGSize {
        let frame = view.getOptimalFrameSize()
        let grid = view.terminalDimensions
        return CGSize(width: frame.width / CGFloat(grid.cols), height: frame.height / CGFloat(grid.rows))
    }

    func apply(_ theme: TerminalTheme) {
        view.nativeBackgroundColor = theme.background.platform
        view.nativeForegroundColor = theme.foreground.platform
        view.caretColor = theme.foreground.platform
        view.selectedTextBackgroundColor = theme.selection.platform
    }

    private static func font(_ size: CGFloat) -> PlatformFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    // MARK: TerminalSurface

    func reset() { view.resetToInitialState() }
    func feed(_ data: Data) { view.feed(byteArray: ArraySlice(data)) }

    /// The view takes its grid from its frame. Half a point more than the exact
    /// size keeps rounding from losing a column or row.
    func setGrid(_ size: GridSize) {
        grid = size
        let cell = cellSize
        view.frame.size = CGSize(
            width: cell.width * CGFloat(size.cols) + 0.5, height: cell.height * CGFloat(size.rows) + 0.5)
        view.applyFrame()
    }

    var applicationCursor: Bool { view.terminalInputStateSnapshot()?.applicationCursor ?? false }
    var bracketedPaste: Bool { view.terminalInputStateSnapshot()?.bracketedPasteMode ?? false }
}

final class SessionTerminalView: TerminalView {
    private weak var router: InputRouter?

    /// Mouse reports and answers to the program's questions both come through
    /// here; typed input does not. tmux already answers the questions, and with
    /// several devices watching each would type its own answer into the session.
    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        if data.starts(with: Array("\u{1b}[<".utf8)) || data.starts(with: Array("\u{1b}[M".utf8)) {
            super.send(source: source, data: data)
        }
    }

    #if os(macOS)
        fileprivate func attach(_ router: InputRouter?) { self.router = router }
        fileprivate func applyFrame() {}

        override func paste(_ sender: Any) { router?.pasteClipboard() }
    #else
        fileprivate func attach(_ router: InputRouter?) {
            self.router = router
            inputAccessoryView = router.map { KeyboardBar(router: $0, field: self) }
            keyboardAppearance = .dark
        }

        // Output must not be parsed at the old grid while a layout pass is due.
        fileprivate func applyFrame() { layoutIfNeeded() }

        override func paste(_ sender: Any?) { router?.pasteClipboard() }

        @objc var inlinePredictionType: UITextInlinePredictionType { .no }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let command = presses.first?.key?.appCommand {
                router?.perform(command)
            } else {
                super.pressesBegan(presses, with: event)
            }
        }

        /// Listed for the overlay that appears while ⌘ is held.
        override var keyCommands: [UIKeyCommand]? {
            [
                UIKeyCommand(title: "Escape", action: #selector(sendEscape), input: ".", modifierFlags: .command),
                UIKeyCommand(title: "Paste", action: #selector(paste(_:)), input: "v", modifierFlags: .command),
            ] + (super.keyCommands ?? [])
        }

        @objc private func sendEscape() { router?.perform(.esc) }
    #endif
}

extension RGB {
    var platform: PlatformColor {
        PlatformColor(red: red, green: green, blue: blue, alpha: opacity)
    }
}

@MainActor private final class Delegate: TerminalViewDelegate {
    private weak var session: TerminalSession?

    init(_ session: TerminalSession) { self.session = session }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { session?.write(Array(data)) }

    /// The address comes from the program, so only web links open.
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        guard let url = URL(string: request.link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        #if os(macOS)
            NSWorkspace.shared.open(url)
        #else
            UIApplication.shared.open(url)
        #endif
    }

    func bell(source: TerminalView) {}
    func bell(source: TerminalView, style: BellStyle) {}
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
}
