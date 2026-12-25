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
        func output(_ text: String) { emit(.message(.output(Data(text.utf8)))) }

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

        /// Drawn at `big`, which another device has set.
        func openShared() async throws {
            session.setWanted(small)
            try await eventually { self.session.shownSize == small }
            emit(.open)
            session.reported(row(pane: big, sizedBy: 1), requestedAt: Date())
            output("old")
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
        it.session.use()
        it.session.reported(row(pane: big, sizedBy: 1, panes: 2), requestedAt: Date())
        #expect(it.connection.log == ["open"])
    }

    @Test func anotherDeviceTakingTheSizeRepaintsOnce() async throws {
        let it = Fixture()
        try await it.openAlone()
        it.session.reported(row(pane: big, sizedBy: 2), requestedAt: Date())
        try await eventually { it.surface.log.count == 3 }
        #expect(it.surface.log == ["grid 200x50", "reset", "snapshot"])
        #expect(it.connection.log == [])
        it.session.reported(row(pane: big, sizedBy: 2), requestedAt: Date())
        try await Task.sleep(for: .milliseconds(30))
        #expect(it.snapshots == 1)
    }

    @Test func usingItTakesTheSizeOverANewConnection() async throws {
        let it = Fixture()
        try await it.openShared()
        it.session.use()
        it.session.use()
        #expect(it.connection.log == ["hand over"])
        #expect(it.session.phase == .live)
        it.emit(.open)
        #expect(it.connection.log == ["hand over", "resize 50x40"])
        #expect(it.refreshes == 0)
    }

    @Test func theOldPictureGoesOnUntilTheNewOneIsThere() async throws {
        let it = Fixture()
        try await it.openShared()
        it.session.use()
        it.output("more")
        it.emit(.open)
        #expect(it.surface.log == ["more"])
        #expect(it.session.shownSize == big)
        it.output("new")
        #expect(it.surface.log == ["more", "reset", "grid 50x40", "new"])
        #expect(it.session.shownSize == small)
    }

    /// The connection keeps what comes after the handover for the new one.
    @Test func theFirstKeyFollowsTheHandover() async throws {
        let it = Fixture()
        try await it.openShared()
        it.session.type("a")
        #expect(it.session.typePath("b"))
        #expect(it.connection.log == ["hand over", "send [97]", "send [98, 32]"])
    }

    @Test func aFailedHandoverIsNotRepeatedWithoutTheOwner() async throws {
        let it = Fixture()
        try await it.openShared()
        it.session.use()
        it.connection.keepOld?()
        #expect(it.session.phase == .live && it.session.shownSize == big)
        it.session.reported(row(pane: big, sizedBy: 1), requestedAt: Date())
        it.emit(.dropped)
        it.emit(.open)
        it.session.reported(row(pane: big, sizedBy: 1), requestedAt: Date())
        #expect(it.connection.log == ["hand over"])
        it.session.use()
        #expect(it.connection.log == ["hand over", "hand over"])
    }

    @Test func anUnattendedRetryDoesNotTakeTheSize() async throws {
        let it = Fixture()
        try await it.openShared()
        it.session.use()
        for failure in [ConnectionEvent.dropped, .tooMany] { it.emit(failure) }
        it.emit(.open)
        #expect(it.connection.log == ["hand over"])
    }

    @Test func anActWhileItsOwnConnectionReopensCounts() async throws {
        func losesIt(_ it: Fixture) { it.emit(.dropped) }
        func leaves(_ it: Fixture) {
            it.session.role = .warm
            it.session.role = .active
            it.session.setWanted(small)
        }
        for away in [losesIt, leaves] {
            let it = Fixture()
            try await it.openAlone()
            away(it)
            it.session.use()
            it.emit(.connecting)
            it.emit(.open)
            it.session.reported(row(pane: big, sizedBy: 1), requestedAt: Date())
            try await eventually { it.connection.log.last == "hand over" }
        }
    }

    /// As with tmux's `pane-border-status` and `pane-scrollbars`.
    @Test(arguments: [(50, 39), (49, 40), (45, 39)]) func aPaneThatNeverFitsIsTakenOnce(cols: Int, rows: Int) async throws {
        let it = Fixture()
        try await it.openShared()
        it.session.use()
        it.emit(.open)
        for _ in 1...3 {
            it.session.reported(row(pane: GridSize(cols: cols, rows: rows), sizedBy: 2), requestedAt: Date())
            it.session.type("a")
        }
        #expect(it.connection.log.count { $0 == "hand over" } == 1)
        it.session.reported(row(pane: big, sizedBy: 2), requestedAt: Date())
        it.session.type("a")
        #expect(it.connection.log.count { $0 == "hand over" } == 2)
    }

    @Test func aMouseReportDoesNotTakeTheSize() async throws {
        let it = Fixture()
        try await it.openShared()
        let press = Array("\u{1b}[<0;5;5M".utf8)
        it.session.write(press)
        #expect(it.connection.log == ["send \(press)"])
    }

    @Test func onlyTheActiveSessionTakesTheSize() async throws {
        for role in [TerminalSession.Role.visible, .watching, .warm, .closed] {
            let it = Fixture()
            try await it.openShared()
            it.session.role = role
            it.connection.log = []
            it.session.use()
            #expect(it.connection.log == [])
        }
        let it = Fixture()
        it.emit(.open)
        it.session.setWanted(small)
        it.session.use()
        it.session.role = .visible
        try await eventually { it.session.shownSize == small }
        it.session.reported(row(pane: big, sizedBy: 1), requestedAt: Date())
        #expect(it.connection.log == ["open"])
    }

    @Test func anOldActDoesNotTakeTheSizeBackFromTheDeviceInUse() async throws {
        let it = Fixture()
        try await it.openAlone()
        it.session.type("a")
        it.session.use()
        #expect(it.refreshes == 0)
        for _ in 1...2 { it.session.reported(row(pane: big, sizedBy: 2), requestedAt: Date()) }
        #expect(it.connection.log == ["send [97]"])
        it.session.type("b")
        #expect(it.connection.log == ["send [97]", "hand over", "send [98]"])
    }

    @Test func comingBackTakesASizeThatWasGivenUp() async throws {
        let it = Fixture()
        try await it.openAlone()
        it.session.suspend()
        it.session.resume()
        it.session.use()
        it.emit(.open)
        it.session.reported(row(pane: big, sizedBy: 1), requestedAt: Date())
        #expect(it.connection.log == ["close", "open", "hand over"])
    }

    @Test func nothingButTheOwnerTakesTheSize() async throws {
        let it = Fixture()
        try await it.openShared()
        for _ in 1...3 {
            it.session.reported(row(pane: big, sizedBy: 1), requestedAt: Date())
            it.emit(.dropped)
            it.session.retryNow()
            it.emit(.open)
            it.output("screen")
        }
        it.session.reported(row(pane: big, sizedBy: 1), requestedAt: Date())
        #expect(it.connection.log == ["retry", "retry", "retry"])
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
        it.emit(.message(.state(frame)))
        it.session.role = .visible
        it.emit(.message(.state(frame)))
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
        it.session.sendText("a")
        #expect(it.connection.log == [
            "send [99]", "send [3]", "send [27, 91, 65]", "send [27, 79, 65]",
            "send [27, 91, 50, 48, 48, 126, 97, 27, 91, 50, 48, 49, 126]",
        ])
    }

    @Test func aWatchedTerminalTakesNoInput() {
        let it = Fixture(role: .watching)
        it.connection.log = []
        it.session.press(.enter)
        it.session.type("a")
        it.session.sendText("a")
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
        it.session.use()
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
