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

struct TerminalContainerView {
    let session: TerminalSession
    /// Not read: a new size has to lay the container out again.
    let shownSize: GridSize?
    let isActive: Bool
    let fontSize: CGFloat
    let theme: TerminalTheme
    let router: InputRouter

    @MainActor func update(_ container: TerminalContainer) {
        let host = TerminalHost.host(for: session)
        host.fontSize = fontSize
        host.apply(theme)
        host.router = router
        container.show(host, session)

        let becameActive = isActive && !container.isActive
        container.isActive = isActive
        // The view has no window until this update is over.
        if becameActive, TerminalHost.followsActive { DispatchQueue.main.async { host.focus() } }
    }
}

extension TerminalContainer {
    func show(_ host: TerminalHost, _ session: TerminalSession) {
        if host !== self.host { scaled.addSubview(host.view) }
        self.host = host
        self.session = session
        layOutAgain()
    }

    /// For when it has moved to a window. Not in `show`, which still runs once for
    /// a container being replaced.
    func takeTerminalBack() {
        guard window != nil, let host, host.view.superview !== scaled else { return }
        scaled.addSubview(host.view)
        layOutAgain()
    }
}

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
        view.onFocus = { [weak self] in
            if let self, let session = self.session { router?.onActivate?(session.ref) }
        }
        delegate.onLink = { [weak self] in self?.router?.follow($0.link, isHidden: $0.isExplicit) }
        view.installColors(TerminalTheme.ansi.map {
            SwiftTerm.Color(red8: UInt16($0 >> 16), green8: UInt16($0 >> 8 & 0xff), blue8: UInt16($0 & 0xff))
        })
        apply(.dark)
        setGrid(grid)
    }

    /// Whether the keyboard moves along to the session made active. On iPhone and
    /// iPad only when it was already typing into a terminal.
    static var followsActive: Bool {
        #if os(macOS)
            true
        #else
            SessionTerminalView.typing != nil
        #endif
    }

    static func lineHeight(_ fontSize: CGFloat) -> CGFloat {
        let font = font(fontSize) as CTFont
        return (CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)).rounded(.up)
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

    /// Whether what is written goes straight into the terminal. The Mac has no
    /// message box.
    var takesTyping: Bool {
        #if os(macOS)
            true
        #else
            SessionTerminalView.typing === view
        #endif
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

    var question: Question { Question(view.terminalContentSnapshot(region: .viewport)?.rows.map(\.text) ?? []) }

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
    var onFocus: (() -> Void)?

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

        static private(set) weak var typing: SessionTerminalView?

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            Self.typing = self
            onFocus?()
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            if Self.typing === self { Self.typing = nil }
            return true
        }

        @objc var inlinePredictionType: UITextInlinePredictionType { .no }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            if let command = presses.first?.key?.appCommand, command != .paste {
                router?.perform(command)
            } else {
                super.pressesBegan(presses, with: event)
            }
        }

        /// Listed for the overlay that appears while ⌘ is held.
        override var keyCommands: [UIKeyCommand]? {
            Shortcut.all.enumerated().map {
                // The system lets only its own paste action read the clipboard.
                let action = $1.command == .paste ? #selector(paste(_:)) : #selector(performShortcut)
                let command = UIKeyCommand(
                    title: $1.title, action: action, input: $1.key,
                    modifierFlags: $1.modifiers.uiKit, propertyList: $0)
                command.wantsPriorityOverSystemBehavior = true
                return command
            } + (super.keyCommands ?? [])
        }

        @objc private func performShortcut(_ sender: UIKeyCommand) {
            if let index = sender.propertyList as? Int { router?.perform(Shortcut.all[index].command) }
        }
    #endif
}

extension RGB {
    var platform: PlatformColor {
        PlatformColor(red: red, green: green, blue: blue, alpha: opacity)
    }
}

@MainActor private final class Delegate: TerminalViewDelegate {
    private weak var session: TerminalSession?
    var onLink: ((TerminalLinkRequest) -> Void)?

    init(_ session: TerminalSession) { self.session = session }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { session?.write(Array(data)) }

    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        onLink?(request)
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
