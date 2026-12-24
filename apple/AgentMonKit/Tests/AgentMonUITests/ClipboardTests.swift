#if os(macOS)
import AppKit
import Testing

@testable import AgentMonUI

@MainActor @Suite struct ClipboardTests {
    private let board = NSPasteboard(name: .init(UUID().uuidString))

    @Test func aFileCopiedInFinderIsSentNotItsName() {
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString("file:///tmp/a%20b.txt", forType: .fileURL)
        item.setString("a b.txt", forType: .string)
        board.writeObjects([item])
        #expect(Clipboard.files(on: board).map(\.name) == ["a b.txt"])
    }

    @Test func aCopiedImageIsAFileButTextIsNot() throws {
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        board.clearContents()
        board.setData(image.tiffRepresentation, forType: .tiff)
        #expect(Clipboard.files(on: board).map(\.name) == ["image.png"])
        board.setString("text", forType: .string)
        #expect(Clipboard.files(on: board).isEmpty)
    }
}
#endif
