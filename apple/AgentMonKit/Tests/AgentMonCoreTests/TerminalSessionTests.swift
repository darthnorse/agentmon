@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

private let big = GridSize(cols: 200, rows: 50)
private let small = GridSize(cols: 50, rows: 40)

@MainActor @Suite struct TerminalSessionTests {
    @MainActor final class Fixture {
        let connection = RecordingConnection()
        let surface = RecordingSurface()
        var refreshes = 0
        var states: [StateEventFrame] = []
        var snapshots = 0
        var snapshotDelay = Duration.zero
        private(set) var session: TerminalSession!

        init(role: TerminalSession.Role = .active) {
            session = TerminalSession(
                ref: testRef, connection: connection, settle: .milliseconds(40), redraw: .milliseconds(40),
                snapshot: { [weak self] in
                    self?.snapshots += 1
                    try await Task.sleep(for: self?.snapshotDelay ?? .zero)
                    return Data("snapshot".utf8)
                },
                refresh: { [weak self] in self?.refreshes += 1 },
                onState: { [weak self] in self?.states.append($0) })
            session.surface = surface
            session.role = role
        }

        func emit(_ event: ConnectionEvent) { connection.onEvent?(event) }
        func output(_ text: String) { emit(.output(Data(text.utf8))) }

        /// Open, sized by nobody else, and showing `small`.
        func openAlone() async throws {
            session.setWanted(small)
            try await eventually { self.session.shownSize == small }
            emit(.open)
            output("screen")
            session.reported(row(pane: big), requestedAt: Date())
            connection.log = []
            surface.log = []
            refreshes = 0
        }
    }

    @Test func outputDuringARepaintIsKept() async throws {
        let it = Fixture()
        try await it.openAlone()
        it.snapshotDelay = .milliseconds(60)
        it.session.repaint()
        try await eventually { it.snapshots == 1 }
        it.output("late")
        try await eventually { it.surface.log.contains("reset") }
        #expect(it.surface.log == ["late", "reset", "snapshotlate"])
        it.output("later")
        #expect(it.surface.log.last == "later")
    }

    @Test func isDrawnOnceThisConnectionsScreenIsThere() async throws {
        let it = Fixture(role: .watching)
        it.emit(.open)
        #expect(!it.session.isDrawn)
        it.output("question")
        try await eventually { it.session.isDrawn }
        it.emit(.dropped)
        #expect(!it.session.isDrawn)
        it.emit(.open)
        #expect(!it.session.isDrawn)
    }

    @Test func openingResetsBeforeTheFirstOutputAndAsksForSizes() {
        let it = Fixture()
        #expect(it.connection.log == ["open"])
        #expect(it.session.phase == .connecting)
        it.emit(.connecting)
        it.emit(.open)
        #expect(it.session.phase == .live)
        #expect(it.refreshes == 1)
        it.output("one")
        it.output("two")
        #expect(it.surface.log == ["reset", "one", "two"])
        it.emit(.dropped)
        #expect(it.session.phase == .reconnecting)
        it.emit(.connecting)
        #expect(it.session.phase == .reconnecting)
        it.emit(.open)
        it.output("three")
        #expect(it.surface.log.suffix(2) == ["reset", "three"])
    }

    @Test func tooManyTerminalsStaysShownWhileRetrying() {
        let it = Fixture()
        it.emit(.tooMany)
        it.emit(.connecting)
        #expect(it.session.phase == .tooMany)
        it.emit(.open)
        #expect(it.session.phase == .live)
    }

    @Test func fitsOnceAlone() async throws {
        let it = Fixture()
        it.session.setWanted(small)
        try await eventually { it.session.shownSize == small }
        it.emit(.open)
        #expect(it.connection.log == ["open"])
        it.output("screen")
        it.session.reported(row(pane: big), requestedAt: Date())
        #expect(it.connection.log == ["open", "resize 50x40"])
        #expect(it.session.shownSize == small)
        #expect(it.surface.log == ["grid 50x40", "reset", "screen"])
        #expect(it.snapshots == 0)
    }

    @Test func aDragSendsOneSize() async throws {
        let it = Fixture()
        try await it.openAlone()
        for cols in 60..<80 { it.session.setWanted(GridSize(cols: cols, rows: 40)) }
        #expect(it.connection.log == [])
        try await eventually { !it.connection.log.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(it.connection.log == ["resize 79x40"])
        #expect(it.surface.log == ["grid 79x40"])
    }

    @Test func aSplitWindowIsNeverResized() async throws {
        let it = Fixture()
        it.session.setWanted(small)
        try await eventually { it.session.shownSize == small }
        it.emit(.open)
        it.session.reported(row(pane: big, panes: 2), requestedAt: Date())
        #expect(it.connection.log == ["open"])
        #expect(it.session.shownSize == big)
        #expect(!it.session.offersFit)
    }

    @Test func anotherDeviceTakingTheSizeRepaintsOnce() async throws {
        let it = Fixture()
        try await it.openAlone()
        it.session.reported(row(pane: big, sizedBy: 2), requestedAt: Date())
        try await eventually { it.surface.log.count == 3 }
        #expect(it.surface.log == ["grid 200x50", "reset", "snapshot"])
        #expect(it.connection.log == [])
        #expect(it.session.offersFit)
        it.session.reported(row(pane: big, sizedBy: 2), requestedAt: Date())
        try await Task.sleep(for: .milliseconds(30))
        #expect(it.snapshots == 1)
    }

    @Test func fittingReconnectsAndSendsTheSizeFirst() async throws {
        let it = Fixture()
        try await it.openAlone()
        it.session.reported(row(pane: big, sizedBy: 2), requestedAt: Date())
        it.session.fit()
        it.emit(.connecting)
        it.emit(.open)
        #expect(it.connection.log == ["reconnect", "resize 50x40"])
        #expect(it.refreshes == 0)
        #expect(it.session.shownSize == small)
    }

    @Test func leavingTheScreenGivesTheSizeBack() async throws {
        for role in [TerminalSession.Role.warm, .watching] {
            let it = Fixture()
            try await it.openAlone()
            it.session.role = role
            #expect(it.connection.log == ["reconnect"])
            it.emit(.open)
            it.session.reported(row(pane: small), requestedAt: Date())
            #expect(it.connection.log == ["reconnect"])
        }
    }

    @Test func aTerminalThatSentNoSizeStaysConnectedWhenItLeaves() {
        let it = Fixture()
        it.emit(.open)
        it.session.role = .warm
        #expect(it.connection.log == ["open"])
        it.session.role = .closed
        #expect(it.connection.log == ["open", "close"])
        it.session.role = .active
        #expect(it.connection.log == ["open", "close", "open"])
    }

    @Test func suspendingClosesUntilResumed() {
        let it = Fixture()
        it.emit(.open)
        it.session.suspend()
        it.session.role = .visible
        #expect(it.connection.log == ["open", "close"])
        it.session.resume()
        #expect(it.connection.log == ["open", "close", "open"])
        it.session.role = .closed
        it.session.suspend()
        it.session.resume()
        #expect(it.connection.log.last == "close")
    }

    @Test func terminalsThatAreNotActiveRedrawInBatches() async throws {
        let it = Fixture(role: .visible)
        it.emit(.open)
        it.output("a")
        it.output("b")
        #expect(it.surface.log == [])
        try await eventually { !it.surface.log.isEmpty }
        #expect(it.surface.log == ["reset", "ab"])
        it.output("c")
        it.session.role = .active
        #expect(it.surface.log == ["reset", "ab", "c"])
        it.output("d")
        #expect(it.surface.log.last == "d")
    }

    @Test func onlyTheActiveTerminalReportsStatus() {
        let it = Fixture()
        let frame = StateEventFrame(server: "s1", target: "default", session: "api", state: .blocked)
        it.emit(.state(frame))
        it.session.role = .visible
        it.emit(.state(frame))
        #expect(it.states == [frame])
    }

    @Test func keysAndText() {
        let it = Fixture()
        it.connection.log = []
        it.session.type("c")
        it.session.ctrlArmed = true
        it.session.type("c")
        #expect(!it.session.ctrlArmed)
        it.session.press(.up)
        it.surface.applicationCursor = true
        it.session.press(.up)
        it.surface.bracketedPaste = true
        it.session.sendText("a", submit: true)
        #expect(it.connection.log == [
            "send [99]", "send [3]", "send [27, 91, 65]", "send [27, 79, 65]",
            "send [27, 91, 50, 48, 48, 126, 97, 27, 91, 50, 48, 49, 126]", "send [13]",
        ])
    }

    @Test func aWatchedTerminalTakesNoInput() {
        let it = Fixture(role: .watching)
        it.connection.log = []
        it.session.press(.enter)
        it.session.type("a")
        it.session.sendText("a", submit: true)
        #expect(it.connection.log == [])
    }

    @Test func anEndedSessionStaysEnded() {
        let it = Fixture()
        it.emit(.open)
        it.session.end()
        #expect(it.session.phase == .ended)
        #expect(it.connection.log == ["open", "close"])
        it.session.role = .visible
        it.session.role = .active
        it.session.suspend()
        it.session.resume()
        it.session.fit()
        it.session.retryNow()
        #expect(it.connection.log == ["open", "close"])
        #expect(it.session.phase == .ended)
    }

    @Test func aWatchedSessionTakesAnswersOnly() async throws {
        let it = Fixture(role: .watching)
        it.connection.onEvent?(.open)
        it.session.type("x")
        it.session.press(.enter)
        it.session.answer(.one)
        #expect(it.connection.sent == [])
        it.output("question")
        try await eventually { it.session.isDrawn }
        it.session.answer(.two)
        it.session.answer(.enter)
        it.session.answer(.esc)
        #expect(it.connection.sent == [0x32, 0x0d, 0x1b])
        #expect(!it.connection.log.contains { $0.hasPrefix("resize") })
        it.connection.onEvent?(.dropped)
        it.session.answer(.one)
        #expect(it.connection.sent == [0x32, 0x0d, 0x1b])
    }

    @Test func aPreviewsSizeIsNeverSent() async throws {
        let it = Fixture(role: .watching)
        it.emit(.open)
        it.session.setWanted(GridSize(cols: 30, rows: 8))
        try await Task.sleep(for: .milliseconds(80))
        it.session.reported(row(pane: big), requestedAt: Date())
        it.session.role = .active
        it.session.setWanted(small)
        try await eventually { it.connection.log.contains("resize 50x40") }
        #expect(it.connection.log == ["open", "resize 50x40"])
    }

    @Test func outputNobodyDrawsIsAskedForAgain() {
        let it = Fixture()
        it.session.surface = nil
        it.emit(.open)
        it.output("one")
        it.session.surface = it.surface
        #expect(it.connection.log == ["open", "reconnect"])
        it.emit(.open)
        it.output("one two")
        #expect(it.surface.log == ["reset", "one two"])
    }
}
