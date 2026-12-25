import AgentMonCore
import SwiftUI

#if os(macOS)
    import AppKit
    typealias PlatformView = NSView
#else
    import UIKit
    typealias PlatformView = UIView
#endif

/// The text view of one conversation's message box, kept for as long as the session
/// is open. Containers borrow it, so changing layout keeps its cursor and undo.
@MainActor final class ComposerHost: TypingHost {
    let textView = MessageTextView()
    /// What the container shows: the text view, on the Mac in a scroll view.
    let view: PlatformView
    var draft: Binding<String>?
    /// The text view's own, when it was last in step with the draft.
    private var text = ""
    /// Made to the draft elsewhere, and kept out of the view while a word is being
    /// composed.
    private var waiting: TextChange?

    static func host(for session: ConversationSession) -> ComposerHost {
        if let host = session.composer as? ComposerHost { return host }
        let host = ComposerHost()
        session.composer = host
        return host
    }

    private init() {
        view = textView.scrollable
        // The system shows its predictions as marked text, and Return would accept
        // one instead of sending.
        textView.inlinePredictionType = .no
        textView.onChange = { [weak self] in self?.sync() }
    }

    var field: MessageTextView { textView }

    /// Brings the draft and the text view in step. Either can have changed since the
    /// last time, or both: a message that was sent leaves the draft while the next is
    /// being typed.
    func sync() {
        guard let draft else { return }
        if draft.wrappedValue != merged { waiting = TextChange(from: text, to: draft.wrappedValue) }
        let typed = textView.text ?? ""
        waiting = waiting?.after(TextChange(from: text, to: typed, startFirst: true))
        text = typed
        if draft.wrappedValue != merged { draft.wrappedValue = merged }
        if let change = waiting, !textView.isComposing {
            text = merged
            waiting = nil
            textView.apply(change)
        }
    }

    private var merged: String { waiting?.applied(to: text) ?? text }
}

/// The one stretch in which a text differs from an earlier one.
struct TextChange {
    /// In the earlier text.
    private(set) var range: NSRange
    let text: String

    /// - Parameter startFirst: Which end to compare first, where the same letters leave
    ///   the place open. What is typed is mostly added at the end, and what is sent
    ///   leaves from the start.
    init(from old: String, to new: String, startFirst: Bool = false) {
        let before = old.unicodeScalars, after = new.unicodeScalars
        let most = min(before.count, after.count)
        var start = zip(before, after).prefix { $0 == $1 }.count
        var end = zip(before.reversed(), after.reversed()).prefix { $0 == $1 }.count
        if startFirst { end = min(end, most - start) } else { start = min(start, most - end) }
        let from = before.index(before.startIndex, offsetBy: start)
        range = NSRange(from..<before.index(before.endIndex, offsetBy: -end), in: old)
        text = String(after.dropFirst(start).dropLast(end))
    }

    /// The same change to a text that has changed otherwise. Nil if both change the
    /// same part.
    func after(_ other: TextChange) -> TextChange? {
        if range.upperBound <= other.range.location { return self }
        guard other.range.upperBound <= range.location else { return nil }
        var moved = self
        moved.range.location += other.added
        return moved
    }

    func applied(to text: String) -> String {
        (text as NSString).replacingCharacters(in: range, with: self.text)
    }

    /// Where a selection is afterwards. One at the place of an insertion follows it.
    func moving(_ selection: NSRange) -> NSRange {
        func moved(_ place: Int) -> Int {
            place >= range.upperBound ? place + added : min(place, range.location)
        }
        let start = moved(selection.location)
        return NSRange(location: start, length: moved(selection.upperBound) - start)
    }

    private var added: Int { text.utf16.count - range.length }
}

/// What a list above the box is used with, beside Return and Esc.
enum ListKey { case up, down, tab }

struct ComposerField {
    let host: ComposerHost
    let draft: Binding<String>
    let label: String
    let identifier: String
    let fontSize: CGFloat
    let onFocus: () -> Void
    let onSend: () -> Void
    let onEscape: () -> Void
    /// False if the key is left to the text view.
    let onListKey: (ListKey) -> Bool
    let onFiles: ([IncomingFile]) -> Void
    @Environment(InputRouter.self) private var router

    @MainActor private func update(_ container: ComposerContainer) {
        let view = host.textView
        view.onFocus = onFocus
        view.onSend = onSend
        view.onEscape = onEscape
        view.onListKey = onListKey
        view.onFiles = onFiles
        view.use(.systemFont(ofSize: fontSize))
        view.name(label, identifier: identifier)
        host.draft = draft
        host.sync()
        container.router = router
        container.show(host)
    }
}

/// Shows a message box's text view while it is in a window itself. Waiting for that
/// moves the view straight from the last one, which keeps the keyboard.
final class ComposerContainer: PlatformView {
    private var host: ComposerHost?
    weak var router: InputRouter?

    func show(_ host: ComposerHost) {
        guard host !== self.host else { return }
        if let old = self.host?.view, old.superview === self { old.removeFromSuperview() }
        self.host = host
        take()
    }

    private func take() {
        guard window != nil, let host else { return }
        if host.view.superview !== self {
            host.view.frame = bounds
            #if os(macOS)
                host.view.autoresizingMask = [.width, .height]
            #else
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            #endif
            addSubview(host.view)
        }
        router?.arrived(host)
    }

    #if os(macOS)
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            take()
        }

        /// The grid hides some of the tiles out of sight, which lose the keyboard too.
        override func viewDidUnhide() {
            super.viewDidUnhide()
            take()
        }
    #else
        override func didMoveToWindow() {
            super.didMoveToWindow()
            take()
        }
    #endif
}

extension MessageTextView {
    private static let minHeight: CGFloat = 44
    private static let maxLines: CGFloat = 6
    /// What a text view leaves beside its text.
    static let sideInset: CGFloat = 5

    static func inset(_ font: PlatformFont) -> CGFloat { max(11, (minHeight - font.lineHeight) / 2) }

    static func height(lines: CGFloat, _ font: PlatformFont) -> CGFloat {
        max(minHeight, (font.lineHeight * lines + 2 * inset(font)).rounded(.up))
    }

    /// As tall as its text, from one line to six.
    func size(_ proposal: ProposedViewSize) -> CGSize? {
        guard let font, let width = proposal.width, width.isFinite else { return nil }
        let text = text ?? ""
        // An empty last line would not count.
        let used = ((text.isEmpty || text.last?.isNewline == true ? text + " " : text) as NSString).boundingRect(
            with: CGSize(width: width - 2 * Self.sideInset, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
        let height = (used.height + 2 * Self.inset(font)).rounded(.up)
        let limit = Self.height(lines: Self.maxLines, font)
        #if os(iOS)
            isScrollEnabled = height > limit
        #endif
        return CGSize(width: width, height: min(max(height, Self.height(lines: 1, font)), limit))
    }
}

#if os(macOS)
    extension ComposerField: NSViewRepresentable {
        func makeNSView(context: Context) -> ComposerContainer { ComposerContainer() }
        func updateNSView(_ container: ComposerContainer, context: Context) { update(container) }
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: ComposerContainer, context: Context) -> CGSize? {
            host.textView.size(proposal)
        }
    }

    final class MessageTextView: NSTextView {
        var onChange: (() -> Void)?
        var onSend: (() -> Void)?
        var onEscape: (() -> Void)?
        var onListKey: ((ListKey) -> Bool)?
        var onFiles: (([IncomingFile]) -> Void)?
        var onFocus: (() -> Void)?
        /// The window's own would undo what was typed into another box.
        private let edits = UndoManager()
        private var isFinishingWord = false

        convenience init() {
            self.init(usingTextLayoutManager: true)
            isRichText = false
            allowsUndo = true
            drawsBackground = false
            // They would change commands and code.
            isAutomaticQuoteSubstitutionEnabled = false
            isAutomaticDashSubstitutionEnabled = false
            textColor = NSColor(Palette.text)
            insertionPointColor = NSColor(Palette.text)
            // Of what it takes back itself it says nothing.
            for change in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(undone), name: change, object: edits)
            }
        }

        @objc private func undone() { onChange?() }

        var scrollable: NSView {
            let scroller = NSScrollView()
            scroller.drawsBackground = false
            scroller.hasVerticalScroller = true
            scroller.autohidesScrollers = true
            isVerticallyResizable = true
            autoresizingMask = .width
            maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            scroller.documentView = self
            return scroller
        }

        var text: String? { string }
        var isComposing: Bool { hasMarkedText() }

        func finishComposing() {
            guard hasMarkedText() else { return }
            inputContext?.discardMarkedText()
            unmarkText()
        }

        func use(_ font: NSFont) {
            guard font != self.font else { return }
            self.font = font
            textContainerInset = NSSize(width: 0, height: Self.inset(font))
        }

        func name(_ label: String, identifier: String) {
            setAccessibilityLabel(label)
            setAccessibilityIdentifier(identifier)
        }

        func apply(_ change: TextChange) {
            breakUndoCoalescing()
            textStorage?.replaceCharacters(
                in: change.range, with: NSAttributedString(string: change.text, attributes: typingAttributes))
            // They name places in the text as it was.
            edits.removeAllActions()
        }

        func moveToEnd() { setSelectedRange(NSRange(location: string.utf16.count, length: 0)) }

        override var undoManager: UndoManager? { edits }

        // The window answers the menu otherwise, and only knows its own.

        @objc func undo(_ sender: Any?) { edits.undo() }
        @objc func redo(_ sender: Any?) { edits.redo() }

        override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
            switch item.action {
            case #selector(undo): edits.canUndo
            case #selector(redo): edits.canRedo
            default: super.validateUserInterfaceItem(item)
            }
        }

        override func didChangeText() {
            super.didChangeText()
            onChange?()
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onFocus?()
            return true
        }

        override func keyDown(with event: NSEvent) {
            let isReturn = event.specialKey == .carriageReturn || event.specialKey == .enter
            let isPlain = event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])
            if hasMarkedText() {
                isFinishingWord = isReturn
                super.keyDown(with: event)
                isFinishingWord = false
            } else if isReturn, isPlain {
                onSend?()
            } else if event.charactersIgnoringModifiers == "\u{1b}", isPlain {
                onEscape?()
            } else if isPlain, let key = event.listKey, onListKey?(key) == true {
                return
            } else {
                super.keyDown(with: event)
            }
        }

        /// Some input methods finish the word and pass the key on.
        override func insertNewline(_ sender: Any?) {
            if isFinishingWord { finishComposing() } else { super.insertNewline(sender) }
        }

        // Pasting and dropping both ask for these types and then read one.

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.fileURL, .png, .tiff, .string] }

        override var acceptableDragTypes: [NSPasteboard.PasteboardType] { readablePasteboardTypes }

        override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            let files = Clipboard.files(on: board)
            guard !files.isEmpty else { return super.readSelection(from: board, type: .string) }
            onFiles?(files)
            return true
        }
    }

    extension NSEvent {
        fileprivate var listKey: ListKey? {
            switch specialKey {
            case .upArrow: .up
            case .downArrow: .down
            case .tab: .tab
            default: nil
            }
        }
    }

    extension NSFont {
        var lineHeight: CGFloat { (ascender - descender + leading).rounded(.up) }
    }
#else
    extension ComposerField: UIViewRepresentable {
        func makeUIView(context: Context) -> ComposerContainer { ComposerContainer() }
        func updateUIView(_ container: ComposerContainer, context: Context) { update(container) }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerContainer, context: Context) -> CGSize? {
            host.textView.size(proposal)
        }
    }

    final class MessageTextView: UITextView, UITextViewDelegate {
        var onChange: (() -> Void)?
        var onSend: (() -> Void)?
        var onEscape: (() -> Void)?
        var onListKey: ((ListKey) -> Bool)?
        var onFiles: (([IncomingFile]) -> Void)?
        var onFocus: (() -> Void)?

        init() {
            super.init(frame: .zero, textContainer: nil)
            delegate = self
            textColor = UIColor(Palette.text)
            backgroundColor = .clear
            keyboardAppearance = .dark
            // They would change commands and code.
            smartQuotesType = .no
            smartDashesType = .no
            // The system's own shortcuts, which a hardware keyboard would bring up here.
            inputAssistantItem.leadingBarButtonGroups = []
            inputAssistantItem.trailingBarButtonGroups = []
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        var scrollable: UIView { self }
        var isComposing: Bool { markedTextRange != nil }
        func finishComposing() { unmarkText() }

        func use(_ font: UIFont) {
            if font != self.font { self.font = font }
            let inset = Self.inset(font)
            textContainerInset = UIEdgeInsets(top: inset, left: 0, bottom: inset, right: 0)
        }

        func name(_ label: String, identifier: String) {
            accessibilityLabel = label
            accessibilityIdentifier = identifier
        }

        func apply(_ change: TextChange) {
            guard let start = position(from: beginningOfDocument, offset: change.range.location),
                let end = position(from: start, offset: change.range.length),
                let range = textRange(from: start, to: end)
            else { return }
            let selection = change.moving(selectedRange)
            replace(range, withText: change.text)
            selectedRange = selection
            // They name places in the text as it was.
            undoManager?.removeAllActions()
        }

        func moveToEnd() { selectedRange = NSRange(location: text.utf16.count, length: 0) }

        func textViewDidChange(_: UITextView) { onChange?() }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            onFocus?()
            return true
        }

        /// Asking what is there, unlike reading it, needs no permission.
        private var hasFiles: Bool { !UIPasteboard.general.hasStrings && UIPasteboard.general.numberOfItems > 0 }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            action == #selector(paste(_:)) && hasFiles || super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if hasFiles, let onFiles {
                Clipboard.read(onFiles: onFiles, onText: { _ in })
            } else {
                super.paste(sender)
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard let key = presses.first?.key, !isComposing else { return super.pressesBegan(presses, with: event) }
            let isPlain = key.modifierFlags.isDisjoint(with: [.control, .alternate, .command])
            switch key.appCommand {
            case .esc: onEscape?()
            case nil where key.keyCode == .keyboardEscape: onEscape?()
            case nil where key.charactersIgnoringModifiers == "\r" && isPlain: onSend?()
            case nil where key.listKey.map { onListKey?($0) == true } == true: break
            default: super.pressesBegan(presses, with: event)
            }
        }
    }

    extension UIKey {
        fileprivate var listKey: ListKey? {
            guard modifierFlags.isDisjoint(with: [.shift, .control, .alternate, .command]) else { return nil }
            return switch keyCode {
            case .keyboardUpArrow: .up
            case .keyboardDownArrow: .down
            case .keyboardTab: .tab
            default: nil
            }
        }
    }
#endif
