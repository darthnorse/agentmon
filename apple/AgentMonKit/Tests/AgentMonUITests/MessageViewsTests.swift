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

    @Test func ownMessagesAreAtMost82PercentWide() {
        let item = Item(id: "a", kind: .user, text: String(repeating: "word ", count: 100))
        host(EntryView(session: session, entry: .message(item), isBeingWritten: false, look: TextLook(size: 15)))
        let frame = texts[0].convert(texts[0].bounds, to: nil)
        #expect(frame.width <= 500 * 0.82 - 28)
        #expect(frame.width > 340)
        #expect(frame.maxX <= 500 - 14 && frame.maxX > 450)
    }
}
