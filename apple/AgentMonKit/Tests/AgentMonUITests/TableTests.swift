import SwiftUI
import Testing

@testable import AgentMonUI

@MainActor @Observable private final class Reply {
    var text: String
    var size: CGFloat

    init(_ text: String, size: CGFloat = 15) {
        self.text = text
        self.size = size
    }
}

/// As on iPhone and iPad. On a Mac a table is part of the text.
private struct ReplyView: View {
    let reply: Reply

    var body: some View {
        let blocks = blocks(reply.text, isBeingWritten: true)
        ScrollView {
            ForEach(Array(blocks.enumerated()), id: \.offset) { BlockView(block: $1, look: TextLook(size: reply.size)) }
        }
        .environment(InputRouter())
    }
}

@MainActor @Suite(.serialized) struct TableTests {
    /// An iPhone, one of two windows on an iPad, and one alone.
    nonisolated private static let widths: [CGFloat] = [370, 633, 1290]
    nonisolated private static let table = """
        | Since noon 03-14 | North | South |
        |---|---|---|
        | Times it was late | **0** | 22 (17 of them on 03-16) |
        | Total time lost | **0** | about 18 min (16 of them on 03-16) |
        | Longest wait | **none** | 6 min 40 s, on 03-16 at 18:38 |
        | Seen right now | **19.6 ms** | 31.2 ms |

        """
    private let screen = ListScreen()

    /// Each cell is as wide as its text, up to the limit, and nothing is cut off.
    private func expectAllOfIt(
        _ reply: Reply, isComplete: Bool = true, _ comment: Comment, at location: SourceLocation = #_sourceLocation
    ) throws {
        screen.layOut()
        guard case .table(let rows) = blocks(reply.text, isBeingWritten: true).last else {
            return #expect(!isComplete, comment, sourceLocation: location)
        }
        // Each line is a row, but for the one below the header.
        if isComplete { #expect(rows.count == reply.text.split(separator: "\n").count - 1, comment, sourceLocation: location) }
        let texts = rows.joined().filter { !$0.characters.isEmpty }
        let table = try #require(screen.view(of: texts.count), comment, sourceLocation: location)
        let look = TextLook(size: reply.size)
        for (text, cell) in zip(texts, table.subviews) {
            let width = look.plain(String(text.characters)).size().width, limit = reply.size * 22
            #expect(cell.frame.width >= min(width.rounded(.down), limit * 0.7), comment, sourceLocation: location)
            #expect(cell.frame.height >= (width / limit).rounded(.up) * reply.size, comment, sourceLocation: location)
            #expect(table.bounds.insetBy(dx: -1, dy: -1).contains(cell.frame), comment, sourceLocation: location)
        }
        let isWhole = sequence(first: table, next: \.superview).allSatisfy { $0.frame.height >= table.subviews.last!.frame.maxY }
        #expect(isWhole, comment, sourceLocation: location)
    }

    @Test(arguments: widths, [15, 17, 24]) func allOfItIsShown(width: CGFloat, size: CGFloat) throws {
        let reply = Reply(Self.table, size: size)
        screen.resize(width: width, height: 900)
        screen.show(ReplyView(reply: reply))
        try expectAllOfIt(reply, "")
    }

    @Test(arguments: widths) func soItIsWithCellsThatWrapAndManyColumns(width: CGFloat) throws {
        let long = String(repeating: "word ", count: 30)
        let reply = Reply(
            """
            | A | B | C | D | E |
            |---|---|---|---|---|
            | one | \(long) | two | \(long)\(long) | three |
            | a | b | c | d | e |

            """)
        screen.resize(width: width, height: 900)
        screen.show(ReplyView(reply: reply))
        try expectAllOfIt(reply, "")
    }

    @Test(arguments: widths) func soItIsWhileItIsWritten(width: CGFloat) async throws {
        let reply = Reply("")
        screen.resize(width: width, height: 900)
        screen.show(ReplyView(reply: reply))
        for count in stride(from: 40, through: Self.table.count, by: 9) {
            reply.text = String(Self.table.prefix(count))
            try await Task.sleep(for: .milliseconds(5))
            try expectAllOfIt(reply, isComplete: false, "\(count)")
        }
        reply.text = Self.table
        try await Task.sleep(for: .milliseconds(5))
        try expectAllOfIt(reply, "")
    }

    @Test func soItIsInAnotherWidthOrSize() async throws {
        let reply = Reply(Self.table)
        screen.resize(width: 1290, height: 900)
        screen.show(ReplyView(reply: reply))
        for (width, size) in [(633, 15), (370, 15), (633, 15), (633, 24), (370, 17), (1290, 15)] as [(CGFloat, CGFloat)] {
            screen.resize(width: width, height: 900)
            reply.size = size
            try await Task.sleep(for: .milliseconds(20))
            try expectAllOfIt(reply, "\(width), \(size)")
        }
    }
}
