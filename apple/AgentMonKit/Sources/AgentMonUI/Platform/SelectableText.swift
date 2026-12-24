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
        private var measured: [CGFloat: CGSize] = [:]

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

        fileprivate var selection: NSRange {
            get { selectedRange() }
            set { setSelectedRange(newValue) }
        }

        fileprivate func changed() { measured = [:] }

        /// The container does not follow the view, as measuring gives it other widths.
        /// Each of those also leads here, with the size the view has already.
        override func setFrameSize(_ size: NSSize) {
            let isNew = size != frame.size
            super.setFrameSize(size)
            guard isNew else { return }
            textContainer?.size = CGSize(width: size.width, height: .greatestFiniteMagnitude)
        }

        func size(within width: CGFloat) -> CGSize {
            if let size = measured[width] { return size }
            guard let container = textContainer, let layout = textLayoutManager else { return .zero }
            container.size = CGSize(width: min(width, 1e7), height: .greatestFiniteMagnitude)
            layout.ensureLayout(for: layout.documentRange)
            let used = layout.usageBoundsForTextContainer
            if frame.width > 0 { container.size.width = frame.width }
            let size = CGSize(width: used.maxX.rounded(.up), height: used.maxY.rounded(.up))
            measured[width] = size
            return size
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

    final class SelectableTextView: UITextView, UITextViewDelegate {
        fileprivate(set) var shown = NSAttributedString()
        var onLink: ((String) -> Void)?

        convenience init() {
            // `init(usingTextLayoutManager:)` leaves the properties above without a value.
            self.init(frame: .zero, textContainer: nil)
            isEditable = false
            isScrollEnabled = false
            backgroundColor = nil
            textContainerInset = .zero
            textContainer.lineFragmentPadding = 0
            linkTextAttributes = [:]
            delegate = self
        }

        fileprivate var storage: NSTextStorage { textStorage }

        fileprivate var selection: NSRange {
            get { selectedRange }
            set { selectedRange = newValue }
        }

        fileprivate func changed() {}

        func size(within width: CGFloat) -> CGSize {
            let size = sizeThatFits(CGSize(width: min(width, 1e7), height: .greatestFiniteMagnitude))
            return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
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
    /// Changes only what follows the part that stays, so that a selection there stays.
    func show(_ new: NSAttributedString) {
        guard !new.isEqual(to: shown) else { return }
        let words = (shown.string as NSString).commonPrefix(with: new.string, options: .literal).utf16.count
        let kept = shown.lengthAlike(new, upTo: words)
        let before = selection
        storage.replaceCharacters(
            in: NSRange(location: kept, length: shown.length - kept),
            with: new.attributedSubstring(from: NSRange(location: kept, length: new.length - kept)))
        shown = new
        changed()
        if before.upperBound <= words, selection != before { selection = before }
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

/// How the text of a conversation is drawn at the size that was chosen for it.
struct TextLook: Hashable {
    let size: CGFloat

    private var indent: CGFloat { (size * 1.5).rounded() }

    func text(_ text: AttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in text.runs {
            result.append(
                NSAttributedString(
                    string: String(text[run.range].characters),
                    attributes: attributes(run[LineKey.self] ?? Line(), run.inlinePresentationIntent ?? [], run.link)))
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

    func code(_ text: String, _ color: Color = Palette.code) -> NSAttributedString {
        NSAttributedString(string: text, attributes: codeAttributes(color))
    }

    /// The changed lines stand out from those around them, without colour, which
    /// means status.
    func diff(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let isChanged = line.first == "+" || line.first == "-"
            result.append(code((result.length == 0 ? "" : "\n") + line, isChanged ? Palette.text : Palette.secondaryText))
        }
        return result
    }

    private func codeAttributes(_ color: Color) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = (size * 0.2).rounded()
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
