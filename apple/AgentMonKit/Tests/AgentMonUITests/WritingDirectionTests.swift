import Testing

@testable import AgentMonUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

@MainActor @Suite struct WritingDirectionTests {
    private let look = TextLook(size: 15)

    /// Else a line that starts in Hebrew has its parts from right to left.
    @Test func codeReadsFromLeftToRight() throws {
        let line = "ש rm ש ls"
        for text in [look.command(line), look.code(line), look.diff(line)] { try expectInOrder(text) }
    }

    private func expectInOrder(_ text: NSAttributedString, at location: SourceLocation = #_sourceLocation) throws {
        let view = SelectableTextView()
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 100)
        view.show(text)
        _ = view.size(within: 400)
        let layout = try #require(view.textLayoutManager), start = layout.documentRange.location
        var at = 0
        var places: [CGFloat] = []
        for word in text.string.components(separatedBy: " ") {
            let length = (word as NSString).length
            let from = try #require(layout.location(start, offsetBy: at))
            let range = try #require(NSTextRange(location: from, end: layout.location(from, offsetBy: length)))
            layout.enumerateTextSegments(in: range, type: .standard) { _, frame, _, _ in
                places.append(frame.minX)
                return false
            }
            at += length + 1
        }
        #expect(places == places.sorted() && Set(places).count > 1, "\(text.string): \(places)", sourceLocation: location)
    }
}
