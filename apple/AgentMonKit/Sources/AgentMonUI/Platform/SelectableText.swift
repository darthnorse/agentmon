import AgentMonCore
import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Text that can be selected and copied, in a view as tall as it is. Its links ask
/// first.
struct SelectableText {
    let text: NSAttributedString
    /// It takes all the width there is, also when its lines are shorter. This saves
    /// laying it out again while it grows.
    var fills = false
    @Environment(InputRouter.self) private var router

    @MainActor private func update(_ view: SelectableTextView) {
        view.onLink = router.follow
        view.show(text)
    }

    @MainActor private func size(_ proposal: ProposedViewSize, _ view: SelectableTextView) -> CGSize {
        let width = proposal.width ?? .infinity
        let size = view.size(within: width)
        return CGSize(width: fills && width.isFinite ? width : size.width, height: size.height)
    }
}

#if os(macOS)
    extension SelectableText: NSViewRepresentable {
        func makeNSView(context: Context) -> SelectableTextView { SelectableTextView() }
        func updateNSView(_ view: SelectableTextView, context: Context) { update(view) }
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: SelectableTextView, context: Context) -> CGSize? {
            size(proposal, nsView)
        }
    }

    final class SelectableTextView: NSTextView {
        fileprivate(set) var shown = NSAttributedString()
        var onLink: ((String) -> Void)?
        fileprivate var measured: [CGFloat: CGSize] = [:]

        convenience init() {
            self.init(usingTextLayoutManager: true)
            isEditable = false
            drawsBackground = false
            textContainerInset = .zero
            isVerticallyResizable = false
            textContainer?.lineFragmentPadding = 0
            textContainer?.widthTracksTextView = false
            linkTextAttributes = [.cursor: NSCursor.pointingHand]
        }

        fileprivate var storage: NSTextStorage { textStorage! }
        fileprivate var container: NSTextContainer { textContainer! }

        fileprivate var selection: NSRange {
            get { selectedRange() }
            set { setSelectedRange(newValue) }
        }

        /// The container does not follow the view, as measuring gives it other widths.
        /// Each of those also leads here, with the size the view has already.
        override func setFrameSize(_ size: NSSize) {
            let isNew = size != frame.size
            super.setFrameSize(size)
            guard isNew else { return }
            textContainer?.size = CGSize(width: size.width, height: .greatestFiniteMagnitude)
        }

        /// Tables are drawn only by the older of the two layouts. Asking for it changes to that.
        fileprivate func prepare(for text: NSAttributedString) {
            guard textLayoutManager != nil else { return }
            text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { style, _, stop in
                guard (style as? NSParagraphStyle)?.textBlocks.isEmpty == false else { return }
                _ = layoutManager
                stop.pointee = true
            }
        }

        fileprivate var used: CGRect {
            if let layout = textLayoutManager { return layout.used }
            layoutManager!.ensureLayout(for: container)
            return layoutManager!.usedRect(for: container)
        }

        override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
            super.writeSelection(to: board, types: types)
                && board.setString(storage.attributedSubstring(from: selection).withTabsInTables, forType: .string)
        }

        /// Every way to open a link leads here.
        override func clicked(onLink link: Any, at index: Int) {
            onLink?((link as? URL)?.absoluteString ?? "\(link)")
        }
    }
#else
    extension SelectableText: UIViewRepresentable {
        func makeUIView(context: Context) -> SelectableTextView { SelectableTextView() }
        func updateUIView(_ view: SelectableTextView, context: Context) { update(view) }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableTextView, context: Context) -> CGSize? {
            size(proposal, uiView)
        }
    }

    /// The text view makes it as tall as itself, and a new height has all of the text
    /// laid out again, for each word that is added.
    private final class EndlessContainer: NSTextContainer {
        override var size: CGSize {
            get { super.size }
            set { if newValue.width != size.width { super.size = CGSize(width: newValue.width, height: 1e7) } }
        }
    }

    final class SelectableTextView: UITextView, UITextViewDelegate {
        fileprivate(set) var shown = NSAttributedString()
        var onLink: ((String) -> Void)?
        fileprivate var measured: [CGFloat: CGSize] = [:]

        convenience init() {
            let container = EndlessContainer(size: .zero)
            let layout = NSTextLayoutManager()
            layout.textContainer = container
            let storage = NSTextContentStorage()
            storage.addTextLayoutManager(layout)
            // `init(usingTextLayoutManager:)` leaves the properties above without a value.
            self.init(frame: .zero, textContainer: container)
            isEditable = false
            isScrollEnabled = false
            backgroundColor = nil
            textContainerInset = .zero
            textContainer.lineFragmentPadding = 0
            linkTextAttributes = [:]
            delegate = self
            ignoreSingleTaps()
        }

        /// One would take the keyboard from the message box, a moment after the tap gave it
        /// that. Refusing to become the first responder instead would end the double tap too,
        /// which asks before it selects.
        private func ignoreSingleTaps() {
            gestureRecognizers?.first { $0.name == "UITextInteractionNameSingleTap" }?.isEnabled = false
        }

        /// The system has made new gesture recognizers by then.
        override func resignFirstResponder() -> Bool {
            defer { ignoreSingleTaps() }
            return super.resignFirstResponder()
        }

        fileprivate var storage: NSTextStorage { textStorage }
        fileprivate var container: NSTextContainer { textContainer }
        fileprivate var used: CGRect { textLayoutManager?.used ?? .zero }
        fileprivate func prepare(for text: NSAttributedString) {}

        fileprivate var selection: NSRange {
            get { selectedRange }
            set { selectedRange = newValue }
        }

        func textView(_: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = item.content else { return defaultAction }
            return UIAction { [weak self] _ in self?.onLink?(url.absoluteString) }
        }

        /// The system's own menu loads the page to show a preview.
        func textView(
            _: UITextView, menuConfigurationFor item: UITextItem, defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? { nil }
    }
#endif

extension SelectableTextView {
    var hasSelection: Bool { selection.length > 0 }

    func size(within width: CGFloat) -> CGSize {
        if let size = measured[width] { return size }
        container.size = CGSize(width: min(width, 1e7), height: .greatestFiniteMagnitude)
        let used = used
        if frame.width > 0 { container.size.width = frame.width }
        let size = CGSize(width: used.maxX.rounded(.up), height: used.maxY.rounded(.up))
        measured[width] = size
        return size
    }

    /// Changes only what follows the part that stays, so that a selection there stays.
    func show(_ new: NSAttributedString) {
        guard !new.isEqual(to: shown) else { return }
        prepare(for: new)
        let words = (shown.string as NSString).commonPrefix(with: new.string, options: .literal).utf16.count
        let kept = shown.lengthAlike(new, upTo: words)
        let before = selection
        storage.replaceCharacters(
            in: NSRange(location: kept, length: shown.length - kept),
            with: new.attributedSubstring(from: NSRange(location: kept, length: new.length - kept)))
        shown = new
        measured = [:]
        if before.upperBound <= words, selection != before { selection = before }
    }
}

extension NSTextLayoutManager {
    fileprivate var used: CGRect {
        ensureLayout(for: documentRange)
        return usageBoundsForTextContainer
    }
}

extension NSAttributedString {
    /// How much of the start looks the same in both, of a length that reads the same.
    fileprivate func lengthAlike(_ other: NSAttributedString, upTo length: Int) -> Int {
        var at = 0
        while at < length {
            var here = NSRange(), there = NSRange()
            let look = attributes(at: at, effectiveRange: &here) as NSDictionary
            guard look.isEqual(other.attributes(at: at, effectiveRange: &there)) else { break }
            at = min(here.upperBound, there.upperBound)
        }
        return min(at, length)
    }
}

// MARK: Looks

private func shortened(_ text: String) -> String {
    let lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
    if lines.count <= mostLines, lines.allSatisfy({ $0.count <= mostInLine }) { return text }
    var shown = lines.prefix(mostLines).map { line in
        let all = Substring(line).unicodeScalars
        let start = all.prefix(mostInLine)
        return String(start) + more(all[start.endIndex...].count, "characters")
    }
    if lines.count > mostLines { shown.append(more(lines.count - mostLines, "lines")) }
    return shown.joined(separator: "\n")
}

private func shortened(_ cell: AttributedString, to limit: Int) -> AttributedString {
    let all = cell.unicodeScalars
    guard let end = all.index(all.startIndex, offsetBy: limit, limitedBy: all.endIndex), end < all.endIndex else { return cell }
    return AttributedString(cell[..<end]) + AttributedString(more(all[end...].count, "characters"))
}

private func more(_ count: Int, _ what: String) -> String { count == 0 ? "" : "… (\(count.formatted()) more \(what))" }

/// How the text of a conversation is drawn at the size that was chosen for it.
struct TextLook: Hashable {
    let size: CGFloat

    static let columnGap: CGFloat = 18

    private var indent: CGFloat { (size * 1.5).rounded() }

    func text(_ text: AttributedString, isBold: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in text.runs {
            var intent = run.inlinePresentationIntent ?? []
            if isBold { intent.insert(.stronglyEmphasized) }
            result.append(
                NSAttributedString(
                    string: String(text[run.range].characters),
                    attributes: attributes(run[LineKey.self] ?? Line(), intent, run.link)))
        }
        return result
    }

    func plain(_ text: String, _ color: Color = Palette.text) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: [
                .font: PlatformFont.systemFont(ofSize: size), .foregroundColor: PlatformColor(color),
                .paragraphStyle: style(Line()),
            ])
    }

    func height(ofLines count: Int) -> CGFloat {
        plain(String(repeating: "\n", count: count - 1)).size().height.rounded(.up)
    }

    func code(_ text: String, _ color: Color = Palette.code) -> NSAttributedString {
        NSAttributedString(string: shortened(text), attributes: codeAttributes(color))
    }

    /// All of it, as it is what the owner allows.
    func command(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text.unhidden(), attributes: codeAttributes(Palette.code))
    }

    /// Its columns are tab stops. A cell does not wrap.
    func table(_ rows: [[AttributedString]]) -> NSAttributedString {
        let cells = rows.enumerated().map { row, cells in
            cells.map { text(shortened($0, to: mostInLine / cells.count), isBold: row == 0) }
        }
        var widths: [CGFloat] = []
        for row in cells {
            for (column, cell) in row.enumerated() {
                if column == widths.count { widths.append(0) }
                widths[column] = max(widths[column], cell.size().width.rounded(.up))
            }
        }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = (size * 0.45).rounded()
        var end: CGFloat = 0
        style.tabStops = widths.map { width in
            end += width + TextLook.columnGap
            return NSTextTab(textAlignment: .left, location: end)
        }

        let result = NSMutableAttributedString()
        for (row, cells) in cells.enumerated() {
            if row > 0 { result.append(NSAttributedString(string: "\n")) }
            for (column, cell) in cells.enumerated() {
                if column > 0 { result.append(NSAttributedString(string: "\t")) }
                result.append(cell)
            }
        }
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
        return result
    }

    /// The changed lines stand out from those around them, without colour, which
    /// means status.
    func diff(_ text: String, inFull: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for line in (inFull ? text.unhidden() : shortened(text.unhidden())).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let isChanged = line.first == "+" || line.first == "-"
            result.append(
                NSAttributedString(
                    string: (result.length == 0 ? "" : "\n") + line,
                    attributes: codeAttributes(isChanged ? Palette.text : Palette.secondaryText)))
        }
        return result
    }

    private func codeAttributes(_ color: Color) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = (size * 0.2).rounded()
        style.baseWritingDirection = .leftToRight
        return [.font: codeFont(size - 2), .foregroundColor: PlatformColor(color), .paragraphStyle: style]
    }

    private func codeFont(_ size: CGFloat, _ weight: PlatformFont.Weight = .regular) -> PlatformFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    private func attributes(
        _ line: Line, _ intent: InlinePresentationIntent, _ link: URL?
    ) -> [NSAttributedString.Key: Any] {
        let size = (size * headingScale(line.heading)).rounded()
        let isBold = line.heading > 0 || intent.contains(.stronglyEmphasized)
        let weight: PlatformFont.Weight = isBold ? .semibold : .regular
        var font = intent.contains(.code) ? codeFont(size - 1, weight) : .systemFont(ofSize: size, weight: weight)
        if intent.contains(.emphasized) { font = font.italic }

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: style(line),
            .foregroundColor: PlatformColor(line.isQuote ? Palette.secondaryText : Palette.text),
        ]
        if intent.contains(.code) { attributes[.backgroundColor] = PlatformColor(Palette.selected) }
        if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let link {
            attributes[.link] = link
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        return attributes
    }

    private func headingScale(_ level: Int) -> CGFloat {
        switch level {
        case 1: 1.4
        case 2: 1.2
        case 3: 1.07
        default: 1
        }
    }

    private func style(_ line: Line) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = (size * 0.2).rounded()
        style.headIndent = CGFloat(line.indent) * indent
        style.firstLineHeadIndent = style.headIndent - (line.hasMarker ? indent : 0)
        style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
        style.defaultTabInterval = indent
        style.paragraphSpacingBefore =
            switch line.gap {
            case .none: 0
            case .item: (size * 0.25).rounded()
            case .paragraph: (size * (line.heading > 0 ? 1.1 : 0.7)).rounded()
            }
        return style
    }
}

extension PlatformFont {
    fileprivate var italic: PlatformFont {
        #if os(macOS)
            NSFont(
                descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.italic)), size: pointSize)
                ?? self
        #else
            fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.traitItalic))
                .map { UIFont(descriptor: $0, size: pointSize) } ?? self
        #endif
    }
}
