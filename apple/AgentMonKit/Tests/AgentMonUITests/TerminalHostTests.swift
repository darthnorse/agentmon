#if os(macOS)
import AppKit
@testable import SwiftTerm
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite final class TerminalHostTests {
    private var sessions: [TerminalSession] = []

    private func open(_ size: GridSize = GridSize(cols: 80, rows: 24)) -> (TerminalHost, TerminalSession, RecordingConnection) {
        let keys = RecordingConnection()
        let session = TerminalSession(
            ref: testRef, connection: keys, settle: .zero,
            snapshot: { Data() }, refresh: {}, onState: { _ in })
        sessions.append(session)
        let host = TerminalHost.host(for: session)
        session.role = .active
        keys.onEvent?(.open)
        host.setGrid(size)
        return (host, session, keys)
    }

    private func feed(_ host: TerminalHost, _ text: String) { host.feed(Data(text.utf8)) }

    private func text(_ host: TerminalHost) -> [String] {
        host.view.terminalContentSnapshot(region: .all)!.rows
            .map { $0.text.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    @Test(arguments: [(80, 24), (200, 50), (53, 41)], [9, 13, 17])
    func theGridIsExactlyWhatWasAsked(_ size: (cols: Int, rows: Int), _ fontSize: Int) {
        let (host, _, _) = open(GridSize(cols: 10, rows: 10))
        host.fontSize = CGFloat(fontSize)
        #expect(host.view.terminalDimensions == TerminalDimensions(cols: 10, rows: 10))
        host.setGrid(GridSize(cols: size.cols, rows: size.rows))
        host.view.layoutSubtreeIfNeeded()
        #expect(host.view.terminalDimensions == TerminalDimensions(cols: size.cols, rows: size.rows))
    }

    @Test func neverAnswersTheProgramsQuestions() async throws {
        let (host, _, keys) = open()
        feed(host, "\u{1b}[c\u{1b}[>c\u{1b}[6n\u{1b}]11;?\u{7}\u{1b}[?1004h")
        try await Task.sleep(for: .milliseconds(100))
        #expect(keys.sent == [])
        host.view.insertText("a", replacementRange: NSRange())
        #expect(keys.sent == [0x61])
    }

    @Test func wheelReportsFollowMouseMode() async throws {
        let (host, _, keys) = open()
        let window = NSWindow(contentRect: host.view.frame, styleMask: [], backing: .buffered, defer: false)
        window.contentView!.addSubview(host.view)
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0)!
        // It starts with the keys held down on this Mac, and Shift and Option scroll here.
        event.flags = []
        let wheel = NSEvent(cgEvent: event)!
        host.view.scrollWheel(with: wheel)
        try await Task.sleep(for: .milliseconds(100))
        #expect(keys.sent == [])
        feed(host, "\u{1b}[?1002h\u{1b}[?1006h")
        host.view.scrollWheel(with: wheel)
        try await eventually { String(decoding: keys.sent, as: UTF8.self).hasPrefix("\u{1b}[<64;") }
    }

    @Test func typedTextReachesTheSession() {
        let (host, session, keys) = open()
        host.view.insertText("a", replacementRange: NSRange())
        session.ctrlArmed = true
        host.view.insertText("c", replacementRange: NSRange())
        #expect(keys.sent == [0x61, 0x03])
        #expect(!session.ctrlArmed)
    }

    @Test func readsTheProgramsKeyModes() {
        let (host, _, _) = open()
        #expect(!host.applicationCursor && !host.bracketedPaste)
        feed(host, "\u{1b}[?1h\u{1b}[?2004h")
        #expect(host.applicationCursor && host.bracketedPaste)
        host.reset()
        #expect(!host.applicationCursor && !host.bracketedPaste)
        #expect(host.view.terminalDimensions == TerminalDimensions(cols: 80, rows: 24))
    }

    @Test func movingBetweenContainersKeepsTheContents() {
        let (host, session, _) = open()
        let lines = (1...100).map { "line \($0)" }
        feed(host, lines.joined(separator: "\r\n"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [], backing: .buffered, defer: true)
        let first = TerminalContainer(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let second = TerminalContainer(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        for container in [first, second] { window.contentView?.addSubview(container) }
        first.show(host, session)
        second.show(host, session)
        #expect(host.view.isDescendant(of: second))
        #expect(!host.view.isDescendant(of: first))
        first.layoutSubtreeIfNeeded()
        second.layoutSubtreeIfNeeded()
        #expect(host.view.isDescendant(of: second))
        #expect(text(host) == lines)
    }

    /// SwiftUI updates the old container once more after making the new one.
    @Test func theTerminalStaysWithTheContainerThatReplacesAnother() {
        let (host, session, _) = open()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [], backing: .buffered, defer: true)
        let old = TerminalContainer(), new = TerminalContainer()
        window.contentView?.addSubview(old)
        old.show(host, session)
        new.show(host, session)
        old.show(host, session)
        window.contentView?.addSubview(new)
        old.removeFromSuperview()
        #expect(host.view.isDescendant(of: new))

        window.contentView?.addSubview(old)
        #expect(host.view.isDescendant(of: old), "back on screen, as after scrolling")
    }

    @Test func aResetWhileScrolledUpFollowsTheOutputAgain() {
        let (host, _, _) = open()
        let lines = (1...100).map { "line \($0)" }.joined(separator: "\r\n")
        feed(host, lines)
        host.view.scroll(toPosition: 0)
        host.reset()
        feed(host, lines)
        #expect(host.view.terminalContentSnapshot(region: .viewport)?.rows.last?.text.hasPrefix("line 100") == true)
    }

    @Test func aColourRedefinedAsTheBackgroundStillShows() throws {
        let (host, _, _) = open()
        feed(host, "\u{1b}[?25l\u{1b}]4;2;rgb:11/14/18\u{7}\u{1b}[32mHIDDEN")
        let view = host.view
        _ = view.prepareFrame(viewState: try #require(view.captureFrameViewState()))
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        // The background alone is 0.07.
        #expect((0..<100).contains { x in (0..<40).contains { picture.colorAt(x: x, y: $0)!.brightnessComponent > 0.12 } })
    }

    @Test func theContainerAsksForWhatFits() async throws {
        let (host, session, keys) = open()
        let container = TerminalContainer(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [], backing: .buffered, defer: true)
        window.contentView?.addSubview(container)
        container.show(host, session)
        container.layoutSubtreeIfNeeded()
        session.reported(row(pane: GridSize(cols: 80, rows: 24)), requestedAt: Date())
        let fitting = try #require(fittingGrid(in: CGSize(width: 600, height: 400), cell: host.cellSize))
        try await eventually { keys.log == ["open", "resize \(fitting.cols)x\(fitting.rows)"] }
    }

    @Test func theRoomBelowTheTextEndsAtTheLastLineOrTheCursor() {
        let (host, session, _) = open(GridSize(cols: 40, rows: 20))
        let row = host.cellSize.height
        let frame = NSRect(x: 0, y: 0, width: host.view.frame.width, height: row * 20)
        let container = TerminalContainer(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: [], backing: .buffered, defer: true)
        window.contentView?.addSubview(container)
        container.show(host, session)
        container.layoutSubtreeIfNeeded()
        func rows() -> Int { Int((host.roomBelowText / row).rounded()) }
        feed(host, "$ ")
        #expect(rows() == 19)
        feed(host, "cat\r\n\r\n")
        #expect(rows() == 17, "the cursor")
        feed(host, "\u{1b}[20;1Hstatus\u{1b}[H")
        #expect(rows() == 0, "a line below the cursor")
        feed(host, "\u{1b}[2J" + (1...50).map { "line \($0)" }.joined(separator: "\r\n"))
        #expect(rows() == 0, "more than fits")
    }

    @Test func aSessionSizedElsewhereIsScaledToTheWidthAndPinnedToTheBottom() {
        let (host, session, _) = open(GridSize(cols: 200, rows: 50))
        let container = TerminalContainer(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [], backing: .buffered, defer: true)
        window.contentView?.addSubview(container)
        container.show(host, session)
        container.layoutSubtreeIfNeeded()
        let shown = host.view.convert(host.view.bounds, to: container)
        #expect(abs(shown.width - 600) < 1)
        #expect(abs(shown.minY) < 1)
        #expect(host.view.terminalDimensions == TerminalDimensions(cols: 200, rows: 50))
    }
}

@Suite struct TerminalSizeTests {
    private let cell = CGSize(width: 8, height: 16)

    @Test func fitting() {
        #expect(fittingGrid(in: CGSize(width: 807, height: 405), cell: cell) == GridSize(cols: 100, rows: 25))
        #expect(fittingGrid(in: CGSize(width: 160, height: 80), cell: cell) == GridSize(cols: 20, rows: 5))
        for size in [CGSize.zero, CGSize(width: 159, height: 400), CGSize(width: 800, height: 79)] {
            #expect(fittingGrid(in: size, cell: cell) == nil)
        }
        #expect(fittingGrid(in: CGSize(width: 800, height: 400), cell: .zero) == nil)
    }

    @Test func scaling() {
        #expect(terminalScale(content: CGSize(width: 1600, height: 800), viewWidth: 400) == 0.25)
        #expect(terminalScale(content: CGSize(width: 200, height: 800), viewWidth: 400) == 1)
        #expect(terminalScale(content: .zero, viewWidth: 400) == 1)
        #expect(terminalScale(content: CGSize(width: 200, height: 800), viewWidth: 0) == 1)
    }
}
#endif
