import Testing

@testable import AgentMonUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Words of right-to-left languages change places with those around them, without any
/// mark that could be spelled out.
@MainActor @Suite struct WritingDirectionTests {
    private let look = TextLook(size: 15)

    @Test(arguments: ["cat א > ב", "chmod א 777 1 ב", "ש rm ש ls", "א ; ב", "ا && ب", "x א/ב/main.go ב"])
    func whatIsAllowedReadsFromLeftToRight(line: String) throws {
        for text in [look.command(line), look.path(line), look.diff(line), look.diff(line, inFull: true)] {
            try expectInOrder(text)
        }
        try expectInOrder(look.code(line))
        guard case .text(let inline) = blocks("`\(line)`").first else { return }
        try expectInOrder(look.text(inline))
    }

    @Test func aPathDoesToo() throws {
        try expectInOrder(look.path("ש/src/ב/1/main.go"), separator: "/")
    }

    private func expectInOrder(
        _ text: NSAttributedString, separator: String = " ", at location: SourceLocation = #_sourceLocation
    ) throws {
        let view = SelectableTextView()
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 100)
        view.show(text)
        _ = view.size(within: 400)
        let layout = try #require(view.textLayoutManager), start = layout.documentRange.location
        var at = 0
        var places: [CGFloat] = []
        for word in text.string.components(separatedBy: separator) {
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
