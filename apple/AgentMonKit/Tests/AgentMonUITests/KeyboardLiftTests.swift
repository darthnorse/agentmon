import SwiftUI
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@Suite struct KeyboardLiftTests {
    private let phone = CGRect(x: 0, y: 100, width: 400, height: 700)

    @Test func noKeyboard() {
        #expect(keyboardLift(container: phone, keyboard: nil) == 0)
    }

    @Test func coversTheBottom() {
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 500, width: 400, height: 300)) == 300)
    }

    @Test func aContainerAboveTheScreenEdgeLiftsOnlyByTheOverlap() {
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 500, width: 400, height: 350)) == 300)
    }

    @Test(arguments: [
        CGRect(x: 0, y: 300, width: 400, height: 300),
        CGRect(x: 50, y: 500, width: 320, height: 300),
        CGRect(x: 1000, y: 500, width: 400, height: 300),
    ])
    func aFloatingKeyboardOrOneOnAnotherScreenDoesNotLift(_ keyboard: CGRect) {
        #expect(keyboardLift(container: phone, keyboard: keyboard) == 0)
    }

    @Test func aLateShowWithAnOffScreenFrameDoesNotLift() {
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 800, width: 400, height: 300)) == 0)
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 850, width: 400, height: 300)) == 0)
        #expect(keyboardLift(container: phone, keyboard: .zero) == 0)
    }

    @Test func neverLiftsTheContentOffTheTop() {
        #expect(keyboardLift(container: phone, keyboard: CGRect(x: 0, y: 0, width: 400, height: 800)) == 700)
    }
}

#if os(macOS)
    /// A terminal under a header, as in the app, with a keyboard over its lower part.
    @MainActor @Suite final class LiftedTerminalTests {
        private let workspace: Workspace
        private let session: TerminalSession
        private let connection = RecordingConnection()
        private let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 500), styleMask: [], backing: .buffered, defer: true)
        private var host: TerminalHost { TerminalHost.host(for: session) }

        init() throws {
            window.isReleasedWhenClosed = false
            let settings = Settings(UserDefaults(suiteName: UUID().uuidString)!)
            settings.openPanes = [testRef]
            let client = HubClient(
                address: try HubAddress(userInput: "http://localhost:1", allowLocalHTTP: true), tokens: MemoryTokenStore())
            workspace = Workspace(client: client, fleet: Fleet(client: client), states: SessionStates(), settings: settings) { [connection] in
                TerminalSession(ref: $0, connection: connection, snapshot: { Data() }, refresh: {}, onState: { _ in })
            } makeConversation: {
                ConversationSession(ref: $0, connection: RecordingConversation(), refresh: {})
            } onSeen: { _ in }
            workspace.presentation = .wide
            session = try #require(workspace.terminal(for: testRef))
            let router = InputRouter()
            window.contentView = NSHostingView(
                rootView: TerminalPane(workspace: workspace, session: session, settings: settings)
                    .padding(.top, 40)
                    .modifier(LiftedForActive(lift: 300, workspace: workspace))
                    .environment(router))
            window.contentView?.layoutSubtreeIfNeeded()
            host.setGrid(GridSize(cols: 40, rows: Int(440 / host.cellSize.height)))
            window.contentView?.layoutSubtreeIfNeeded()
        }

        private func show(_ output: String) {
            connection.onEvent?(.open)
            connection.onEvent?(.output(Data(output.utf8)))
        }

        @Test func aFullTerminalMovesTheWholeWay() async throws {
            show("\u{1b}[99;1H$ ")
            try await eventually { (170..<200).contains(cursor + host.cellSize.height) }
        }

        @Test func textBelowTheCursorDoesNotPushItOffTheTop() async throws {
            show("\u{1b}[99;1Hstatus\u{1b}[2;1H")
            try await eventually { (0..<30).contains(cursor) }
        }

        @Test func aFileOnItsWayDoesNotPushTheCursorOffTheTop() async throws {
            show("$ ")
            workspace.attach([IncomingFile(data: Data("x".utf8), name: "a.txt")], to: testRef)
            try await eventually { (0..<30).contains(cursor) }
        }

        /// From the top of the window to the top of the cursor's row.
        private var cursor: CGFloat {
            window.contentView?.layoutSubtreeIfNeeded()
            guard let container = host.view.container, let content = window.contentView,
                let screen = host.view.terminalContentSnapshot(region: .viewport)
            else { return -1 }
            let top = content.convert(NSPoint(x: 0, y: container.bounds.maxY), from: container).y
            let row = CGFloat(screen.cursorRow - screen.capturedRange.lowerBound) * host.cellSize.height
            return (content.isFlipped ? top : content.bounds.height - top) + container.distanceFromTop(row, in: host.view)
        }
    }
#endif
