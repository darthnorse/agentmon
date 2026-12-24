#if os(macOS)
import AppKit
import SwiftTerm
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite final class CopyButtonTests {
    private let session = TerminalSession(
        ref: testRef, connection: RecordingConnection(), settle: .zero,
        snapshot: { Data() }, refresh: {}, onState: { _ in })
    private let container = TerminalContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [], backing: .buffered, defer: false)
    private lazy var host = TerminalHost.host(for: session)
    private var line: CGFloat { host.cellSize.height }
    private var scale: CGFloat { container.scaled.frame.width / container.scaled.bounds.width }

    /// Where a row on screen ends. The terminal stands at the bottom of its container.
    private func bottom(ofRow row: CGFloat) -> CGFloat {
        600 - container.scaled.frame.height + row * host.cellSize.height * scale
    }

    /// A reply with a code block of this many lines, then the prompt.
    private func show(lines: Int, rows: Int = 24, cols: Int = 80) {
        window.contentView!.addSubview(container)
        host.setGrid(GridSize(cols: cols, rows: rows))
        container.show(host, session)
        container.layoutSubtreeIfNeeded()
        host.findsCode = true
        let code = (1...lines).map { "  \u{1b}[38;5;153mline \($0)\u{1b}[39m" }.joined(separator: "\r\n")
        host.feed(Data("⏺ Run this:\r\n\r\n\(code)\r\n\r\n  That is all.\r\n\r\n❯ ".utf8))
        host.findCode()
    }

    private func text(_ lines: ClosedRange<Int>) -> String { lines.map { "line \($0)" }.joined(separator: "\n") }

    @Test func aButtonSitsAtItsBlocksFirstLine() {
        show(lines: 2)
        #expect(host.code.map(\.block.text) == [text(1...2)])
        #expect(abs(host.code[0].first - bottom(ofRow: 3)) < 1)
    }

    @Test func offMeansNone() {
        show(lines: 2)
        host.findsCode = false
        #expect(host.code.isEmpty)
        host.findCode()
        #expect(host.code.isEmpty)
    }

    @Test func aBlockTallerThanTheScreenIsWhole() {
        show(lines: 60)
        #expect(host.code.map(\.block.text) == [text(1...60)])
        #expect(abs(host.code[0].first - bottom(ofRow: 1)) < 1)
    }

    @Test func aSelectionIsLeftAlone() {
        show(lines: 2)
        host.view.selectAll(nil)
        host.findCode()
        #expect(host.code.isEmpty)
        host.view.selectNone()
        host.findCode()
        #expect(host.code.count == 1)
    }

    @Test func positionsFollowTheScale() {
        show(lines: 2, cols: 200)
        #expect(scale < 1)
        #expect(abs(host.code[0].first - bottom(ofRow: 3)) < 1)
    }

    @Test func buttonsKeepClearOfEachOtherAndTheEdges() {
        func code(_ id: Int, _ first: CGFloat, _ last: CGFloat) -> TerminalHost.Code {
            .init(block: CodeBlock(rows: id..<id + 1, text: ""), first: first, last: last)
        }
        func tops(_ code: TerminalHost.Code..., from top: CGFloat = 0) -> [Int: CGFloat] {
            buttonTops(code, height: 26, from: top, to: 200)
        }
        #expect(tops(code(1, 50, 80), code(2, 120, 120)) == [1: 24, 2: 94])
        #expect(tops(code(1, 16, 80)) == [1: 0])
        #expect(tops(code(1, 16, 80), from: 48) == [1: 48])
        #expect(tops(code(1, 16, 32), from: 48) == [:])
        #expect(tops(code(1, 50, 50), code(2, 64, 90)) == [1: 24, 2: 68])
        #expect(tops(code(1, 210, 260)) == [:])
    }

    @Test func buttonsMoveWithTheText() async throws {
        show(lines: 2)
        let place = host.code[0].first
        host.feed(Data(String(repeating: "\r\n", count: 18).utf8))
        try await eventually { self.host.code[0].first < place - self.line }
        host.view.scrollUp(lines: 2)
        try await eventually { self.host.code[0].first == place }
    }

    @Test func outputIsSearchedOnceItSettles() async throws {
        show(lines: 2)
        host.feed(Data("\r\n\r\n⏺ And:\r\n\r\n  \u{1b}[36mecho\u{1b}[39m hi\r\n\r\n❯ ".utf8))
        #expect(host.code.count == 1)
        try await eventually { self.host.code.count == 2 }
    }
}
#endif
