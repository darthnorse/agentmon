#if os(macOS)
import AppKit
import SwiftUI
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite struct SelectableTextTests {
    private let view = SelectableTextView()
    private let look = TextLook(size: 15)

    init() { view.setFrameSize(NSSize(width: 300, height: 100)) }

    private func show(_ markdown: String) {
        guard case .text(let text) = blocks(markdown).last else { return }
        view.show(look.text(text))
    }

    private var selected: String { (view.string as NSString).substring(with: view.selectedRange()) }

    @Test func aSelectionStaysWhileTextIsAddedBelowIt() {
        show("Some **bold** words.\n\nAnd mo")
        view.setSelectedRange(NSRange(location: 5, length: 10))
        #expect(selected == "bold words")
        for more in ["And more", "And more *emph", "And more *emphasis* 👩‍👩‍👧", "And more.\n\n- a list"] {
            show("Some **bold** words.\n\n" + more)
            #expect(selected == "bold words")
        }
        #expect(view.string == "Some bold words.\nAnd more.\n•\ta list")
        #expect(view.textStorage!.isEqual(to: view.shown))
    }

    @Test func soDoesOneInTheLineThatGrows() {
        show("Some words")
        view.setSelectedRange(NSRange(location: 0, length: 10))
        show("Some words are more")
        #expect(selected == "Some words")
        show("**Some words** are more")
        #expect(selected == "Some words")
    }

    @Test func itIsAsTallAsItsText() {
        show("One")
        let line = view.size(within: 300)
        #expect(line.width > 20 && line.width < 60)
        #expect(line.height >= 15 && line.height < 30)
        show(String(repeating: "word ", count: 100))
        let narrow = view.size(within: 150), wide = view.size(within: 300)
        #expect(narrow.width <= 150 && narrow.height > wide.height * 1.7)
        #expect(view.size(within: .infinity).height == line.height)
        #expect(view.textContainer?.size.width == 300)
    }

    /// Else a line that starts in Hebrew has its parts from right to left.
    @Test func aCommandReadsFromLeftToRight() throws {
        view.show(look.command("ש rm ש ls"))
        _ = view.size(within: 300)
        let layout = try #require(view.textLayoutManager), start = layout.documentRange.location
        func left(_ word: String) throws -> CGFloat {
            let at = (view.string as NSString).range(of: word)
            let from = try #require(layout.location(start, offsetBy: at.location))
            let range = try #require(NSTextRange(location: from, end: layout.location(from, offsetBy: at.length)))
            var left = CGFloat.nan
            layout.enumerateTextSegments(in: range, type: .standard) { _, frame, _, _ in
                left = frame.minX
                return false
            }
            return left
        }
        #expect(try left("rm") < left("ls"))
    }

    @Test func itCannotBeChanged() {
        #expect(!view.isEditable && view.isSelectable)
    }

    @Test func aLinkIsPassedOnAndNotOpened() {
        var followed: [String] = []
        view.onLink = { followed.append($0) }
        show("[a](https://a.example/x)")
        view.clicked(onLink: view.textStorage!.attribute(.link, at: 0, effectiveRange: nil)!, at: 0)
        #expect(followed == ["https://a.example/x"])
    }

    @Test func theLookFollowsTheMarks() {
        show("# Big\n\n**b** `c` *i*\n\n- x")
        func font(_ at: Int) -> NSFont { view.textStorage!.attribute(.font, at: at, effectiveRange: nil) as! NSFont }
        #expect(font(0).pointSize == 21)
        #expect(font(4).fontDescriptor.symbolicTraits.contains(.bold))
        #expect(font(6).isFixedPitch)
        #expect(font(8).fontDescriptor.symbolicTraits.contains(.italic))
    }

    @Test func aHugeLineIsShortened() {
        let line = String(repeating: "x", count: 1 << 20)
        for text in [look.code(line), look.diff("+" + line), look.table([[AttributedString(line)]])] {
            #expect(text.length < 10_000)
            #expect(text.string.hasSuffix(" more characters)"))
        }
        #expect(look.code("a\n\(line)\r\nb").string.hasPrefix("a\nxxx"))
        #expect(look.code("a\n\(line)\r\nb").string.hasSuffix(" more characters)\nb"))
        let zalgo = "e" + String(repeating: "\u{301}", count: 1 << 20)
        #expect(look.code(zalgo).length < 10_000)
        let lines = String(repeating: "a line of the usual length\n", count: 1000)
        #expect(look.code(lines).string == lines)
        #expect(look.plain(line).string == line)
    }

    @Test func soAreVeryManyLines() {
        let lines = String(repeating: "\n", count: 100_000)
        for text in [look.code(lines).string, look.diff(lines).string] {
            #expect(text.hasSuffix(" more lines)"))
            #expect(text.utf8.count < 10_000)
        }
    }

    @Test(arguments: ["\n", "\r\n"])
    func changedLinesStandOut(newline: String) {
        let diff = look.diff(["@@ -1,2 +1,2 @@", " a", "-b", "+c"].joined(separator: newline))
        let colors = ["@", "a", "b", "c"].map {
            diff.attribute(.foregroundColor, at: (diff.string as NSString).range(of: $0).location, effectiveRange: nil) as! NSColor
        }
        #expect(colors[0] == colors[1])
        #expect(colors[2] != colors[1] && colors[2] == colors[3])
    }
}

@MainActor @Observable private final class Growing {
    var text = "One."
    var isBeingWritten = true
}

private struct GrowingText: View {
    let model: Growing
    var body: some View {
        AgentText(text: model.text, isBeingWritten: model.isBeingWritten, look: TextLook(size: 15))
    }
}

@MainActor @Suite final class MessageViewsTests {
    private let connection = RecordingConversation()
    private lazy var session = ConversationSession(ref: testRef, connection: connection, refresh: {})
    private let router = InputRouter()
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 500, height: 900), styleMask: [], backing: .buffered, defer: false)

    init() { window.isReleasedWhenClosed = false }

    private func host(_ view: some View) {
        window.contentView = NSHostingView(rootView: view.environment(router))
        window.contentView!.layoutSubtreeIfNeeded()
    }

    private var texts: [SelectableTextView] {
        func all(in view: NSView) -> [SelectableTextView] {
            [view as? SelectableTextView].compactMap(\.self) + view.subviews.flatMap(all)
        }
        return all(in: window.contentView!)
    }

    @Test func textThatIsThereAlreadyIsWhole() {
        let text = String(repeating: "word ", count: 200)
        host(AgentText(text: text, isBeingWritten: true, look: TextLook(size: 15)))
        #expect(texts.map(\.string) == [text.trimmingCharacters(in: .whitespaces)])
    }

    @Test func whatIsAddedAppearsBitByBitAndAFinishedTextAtOnce() async throws {
        let model = Growing()
        host(GrowingText(model: model))
        try await Task.sleep(for: .milliseconds(50))
        model.text = "One." + String(repeating: "x", count: 3000)
        var lengths: Set<Int> = []
        try await eventually {
            lengths.insert(self.texts[0].string.count)
            return self.texts[0].string == model.text
        }
        #expect(lengths.count > 2)

        model.text += String(repeating: "y", count: 3000)
        model.isBeingWritten = false
        try await eventually { self.texts[0].string == model.text }
    }

    @Test func textAndCodeAreSelectable() {
        host(BlocksView(text: "Hi\n\n```\ncode\n```\n\nBye", look: TextLook(size: 15)))
        #expect(texts.map(\.string) == ["Hi", "code", "Bye"])
        #expect(texts.allSatisfy { $0.frame.height > 10 && $0.frame.width > 5 })
    }

    @Test func aNoticeIsOnOneLineWithItsSymbol() {
        let notice = NSHostingView(rootView: Notice(text: "Claude ended", look: TextLook(size: 15)).environment(router))
        #expect(notice.fittingSize.height < 22)
    }

    @Test func ownMessagesAreAtMost82PercentWide() {
        let item = Item(id: "a", kind: .user, text: String(repeating: "word ", count: 100))
        host(EntryView(session: session, entry: .message(item), isBeingWritten: false, look: TextLook(size: 15)))
        let frame = texts[0].convert(texts[0].bounds, to: nil)
        #expect(frame.width <= 500 * 0.82 - 28)
        #expect(frame.width > 340)
        #expect(frame.maxX <= 500 - 14 && frame.maxX > 450)
    }
    private func table(rows: Int) -> String {
        "| A | B |\n|---|---|\n" + (1...rows).map { "| **a\($0)** | [b](https://b.example) |\n" }.joined()
    }

    @Test func aLongTableIsOneText() throws {
        host(BlocksView(text: table(rows: 3), look: TextLook(size: 15)))
        #expect(texts.isEmpty)
        let wide = "| A | B | C | D |\n|---|---|---|---|\n" + String(repeating: "| a | b | c | d |\n", count: 16)
        host(BlocksView(text: wide, look: TextLook(size: 15)))
        #expect(texts.isEmpty)
        host(BlocksView(text: table(rows: 300), look: TextLook(size: 15)))
        let text = try #require(texts.first)
        #expect(texts.count == 1)
        #expect(text.string.hasPrefix("A\tB\na1\tb\na2\tb\n"))
        #expect(text.string.hasSuffix("a300\tb"))
        #expect(text.frame.height > 300 * 15)
        #expect(text.textStorage!.attribute(.link, at: 7, effectiveRange: nil) as? URL == URL(string: "https://b.example"))
    }

    @Test func itsColumnsAreAsWideAsTheirWidestCell() throws {
        let look = TextLook(size: 15)
        let table = look.table([["a", "b"], ["a much longer cell", "b"]].map { $0.map { AttributedString($0) } })
        let style = try #require(table.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.tabStops[0].location > look.plain("a much longer cell").size().width)
    }

    @Test func onlyWholeOutputHasACopyButton() {
        func widths(cut: Bool) -> [CGFloat] {
            var step = Item.Step(verb: .edit, title: "make", state: .done)
            step.output = "one"
            step.changes = [.init(path: "a", diff: "+a")]
            step.cut = cut
            host(StepView(session: session, id: "a", step: step, look: TextLook(size: 15)))
            return texts.compactMap { $0.enclosingScrollView?.frame.width }
        }
        #expect(widths(cut: false) == [436, 436])
        #expect(widths(cut: true) == [472, 472])
    }
}
#endif
