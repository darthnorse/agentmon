import AppKit
import SwiftUI
import Testing

@testable import AgentMonUI

@MainActor @Suite struct TextTableTests {
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 700, height: 900), styleMask: [], backing: .buffered, defer: false)
    private let look = TextLook(size: 15)

    init() { window.isReleasedWhenClosed = false }

    private static let table = "| Name | Notes |\n|---|---|\n| **a** | [one](https://a.example) |\n| b | |"

    private func host(_ markdown: String, width: CGFloat = 700) throws -> SelectableTextView {
        window.setContentSize(NSSize(width: width, height: 900))
        let view = NSHostingView(rootView: BlocksView(text: markdown, look: look).environment(InputRouter()))
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        func all(in view: NSView) -> [SelectableTextView] {
            [view as? SelectableTextView].compactMap(\.self) + view.subviews.flatMap(all)
        }
        let texts = all(in: view)
        #expect(texts.count == 1)
        return try #require(texts.first)
    }

    private func copied(_ range: NSRange, of view: SelectableTextView) -> String? {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.setSelectedRange(range)
        view.writeSelection(to: board, types: view.writablePasteboardTypes)
        return board.string(forType: .string)
    }

    private func place(of words: String, in view: SelectableTextView) throws -> NSRect {
        let range = (view.string as NSString).range(of: words)
        try #require(range.location != NSNotFound)
        let layout = try #require(view.layoutManager), container = try #require(view.textContainer)
        return layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
    }

    @Test func itIsCopiedWithTheTextAroundIt() throws {
        let view = try host("Before\n\n\(Self.table)\n\nAfter")
        #expect(copied(NSRange(location: 0, length: view.string.utf16.count), of: view) == "Before\nName\tNotes\na\tone\nb\t\nAfter")
        let part = NSUnionRange((view.string as NSString).range(of: "fore"), (view.string as NSString).range(of: "on"))
        #expect(copied(part, of: view)?.hasPrefix("fore\nName\tNo") == true)
    }

    @Test func textWithoutATableIsCopiedAsItIs() throws {
        let view = try host("One\n\n- two")
        #expect(copied(NSRange(location: 0, length: view.string.utf16.count), of: view) == "One\n•\ttwo")
    }

    @Test func itsCellsStandInRowsAndColumns() throws {
        let view = try host("Before\n\n\(Self.table)\n\nAfter")
        let name = try place(of: "Name", in: view), notes = try place(of: "Notes", in: view)
        let one = try place(of: "one", in: view), after = try place(of: "After", in: view)
        #expect(name.minY == notes.minY && one.minX == notes.minX)
        #expect(notes.minX < 100)
        #expect(try place(of: "Before", in: view).maxY < name.minY && name.maxY < one.minY && one.maxY < after.minY)
        #expect(after.maxY <= view.frame.height + 1)
    }

    @Test(arguments: [300, 500, 1200] as [CGFloat]) func allOfItIsInTheWindow(width: CGFloat) throws {
        let long = String(repeating: "word ", count: 30)
        let view = try host("| A | B | C |\n|---|---|---|\n| short | \(long)end | \(long)last |", width: width)
        #expect(try place(of: "end", in: view).maxX <= width)
        #expect(try place(of: "last", in: view).maxX <= width)
        #expect(try place(of: "last", in: view).maxY <= view.frame.height + 1)
        #expect(try place(of: "short", in: view).height < 25)
    }

    @Test func aRowCanLeaveOutItsCells() throws {
        let view = try host("| A | B | C |\n|---|---|---|\n| 1 |\n\nAfter")
        #expect(copied(NSRange(location: 0, length: view.string.utf16.count), of: view) == "A\tB\tC\n1\t\t\nAfter")
    }

    @Test func aSelectionStaysWhileItAndTextAreAdded() {
        let view = SelectableTextView()
        view.setFrameSize(NSSize(width: 500, height: 100))
        func show(_ after: String) { view.show(look.joined(blocks("Before\n\n\(Self.table)\n\n\(after)"))) }
        view.show(look.joined(blocks("Before")))
        view.setSelectedRange(NSRange(location: 0, length: 6))
        show("Af")
        #expect(view.selectedRange() == NSRange(location: 0, length: 6))
        let range = (view.string as NSString).range(of: "Name\nNotes")
        view.setSelectedRange(range)
        show("After it")
        #expect(view.selectedRange() == range)
        #expect(view.string.hasSuffix("After it"))
    }

    @Test func aLongOneThatGrowsIsQuick() throws {
        let rows = (1...99).map { "| **a\($0)** | some words in it | \(String(repeating: "more ", count: 20)) |\n" }.joined()
        let view = SelectableTextView()
        view.setFrameSize(NSSize(width: 700, height: 100))
        let clock = ContinuousClock()
        var slowest = Duration.zero
        for count in 1...10 {
            let text = "| A | B | C |\n|---|---|---|\n\(rows)\n" + String(repeating: "word ", count: count)
            slowest = max(slowest, clock.measure {
                view.show(look.joined(blocks(text)))
                _ = view.size(within: 700)
            })
        }
        #expect(slowest < .milliseconds(200))
    }
}
