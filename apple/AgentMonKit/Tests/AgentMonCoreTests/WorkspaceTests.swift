@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

private func ref(_ number: Int, server: String = "s1") -> PaneRef {
    PaneRef(serverID: server, target: "default", paneID: "%\(number)")
}

@MainActor @Suite struct WorkspaceTests {
    @MainActor final class Fixture {
        let hub = StubHub()
        let settings: Settings
        let states: SessionStates
        let clock = Clock()
        let fleet: Fleet
        var connections: [PaneRef: RecordingConnection] = [:]
        var conversations: [PaneRef: RecordingConversation] = [:]
        var seen: [String] = []
        private(set) var workspace: Workspace!

        final class Clock { var now = Date(timeIntervalSince1970: 0) }

        init(_ presentation: Presentation = .wide, defaults: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!) throws {
            settings = Settings(defaults)
            let clock = clock
            states = SessionStates { clock.now }
            hub.set("servers", .json(#"""
                [{"id":"s1","name":"one","labels":[],"enabled":true},{"id":"s2","name":"two","labels":[],"enabled":true}]
                """#))
            hub.set("servers/s1/sessions", listing((1...6).map { ("session\($0)", "%\($0)") }))
            let client = try hub.client()
            fleet = Fleet(client: client)
            workspace = Workspace(client: client, fleet: fleet, states: states, settings: settings) { [weak self] ref in
                let connection = RecordingConnection()
                self?.connections[ref] = connection
                return TerminalSession(
                    ref: ref, connection: connection, settle: .zero, snapshot: { Data() }, refresh: {}, onState: { _ in })
            } makeConversation: { [weak self] ref in
                let connection = RecordingConversation()
                self?.conversations[ref] = connection
                return ConversationSession(ref: ref, connection: connection, refresh: {})
            } onSeen: { [weak self] in self?.seen.append($0.session) }
            workspace.presentation = presentation
        }

        func open(_ numbers: Int...) { for number in numbers { workspace.openSession(ref(number)) } }
        var roles: [TerminalSession.Role] { workspace.open.map { workspace.session(for: $0).base.role } }

        func status(_ number: Int, _ state: SessionState, at time: TimeInterval = 0) {
            clock.now = Date(timeIntervalSince1970: time)
            states.apply(.change(StateEventFrame(server: "s1", target: "default", session: "session\(number)", state: state)))
        }
    }

    @Test(arguments: [("claude", true, true), ("claude", false, false), ("codex", true, false), ("bash", true, false)])
    func onlyClaudesCodeIsCopied(command: String, isOn: Bool, expected: Bool) async throws {
        let it = try Fixture()
        it.hub.set("servers/s1/sessions", listing([("api", "%1")], command: command))
        it.settings.codeBlockButtons = isOn
        await it.fleet.refresh()
        #expect(it.workspace.copiesCode(in: ref(1)) == expected)
        #expect(!it.workspace.copiesCode(in: ref(2)))
    }

    @Test func openingTwiceOnlyActivates() throws {
        let it = try Fixture()
        it.open(1, 2, 1)
        #expect(it.workspace.open == [ref(1), ref(2)])
        #expect(it.workspace.active == ref(1))
    }

    @Test func closingActivatesTheRightNeighbourElseTheLeft() throws {
        let it = try Fixture()
        it.open(1, 2, 3)
        it.workspace.activate(ref(2))
        it.workspace.close(ref(2))
        #expect(it.workspace.active == ref(3))
        it.workspace.close(ref(3))
        #expect(it.workspace.active == ref(1))
        #expect(it.connections[ref(3)]?.log.last == "close")
        it.workspace.close(ref(1))
        #expect(it.workspace.active == nil)
        #expect(it.workspace.open == [])
    }

    @Test func closingAnotherKeepsTheActiveOne() throws {
        let it = try Fixture()
        it.open(1, 2)
        it.workspace.close(ref(1))
        #expect(it.workspace.active == ref(2))
    }

    @Test func theListSurvivesARelaunchAndDraftsDoNot() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let first = try Fixture(defaults: defaults)
        first.open(1, 2, 3)
        first.workspace.move(ref(3), to: 0)
        first.workspace.drafts[ref(1)] = Draft(text: "half")
        let second = try Fixture(defaults: defaults)
        #expect(second.workspace.open == [ref(3), ref(1), ref(2)])
        #expect(second.workspace.active == ref(3))
        #expect(second.workspace.drafts.isEmpty)
    }

    @Test func aRestoredPaneWaitsForItsServer() async throws {
        let it = try Fixture()
        it.workspace.openSession(ref(1, server: "s2"))
        it.open(1, 9)
        await it.fleet.refresh()
        #expect(it.workspace.terminal(for: ref(1, server: "s2"))?.phase == .connecting)
        #expect(it.workspace.terminal(for: ref(1))?.phase == .connecting)
        #expect(it.workspace.drafts.isEmpty)
        #expect(it.workspace.terminal(for: ref(9))?.phase == .ended)
        #expect(it.workspace.open.count == 3)
    }

    @Test func aReplacedSessionIsAnnounced() throws {
        let it = try Fixture()
        it.open(1)
        it.workspace.session(for: ref(1)).base.end()
        let changes = countChanges { _ = it.workspace.active }
        it.open(1)
        #expect(changes() == 1)
        #expect(it.workspace.active == ref(1))
    }

    @Test func aNewSessionDoesNotInheritTheStatusOfAnOldOne() async throws {
        let it = try Fixture()
        await it.fleet.refresh()
        it.states.isConnected = true
        it.status(1, .blocked)
        it.status(2, .blocked)
        #expect(it.workspace.longestBlocked?.ref == ref(1))
        it.hub.set("servers/s1/sessions", listing([("session2", "%2")]))
        await it.fleet.refresh()
        it.hub.set("servers/s1/sessions", listing([("session1", "%7"), ("session2", "%2")]))
        await it.fleet.refresh()
        #expect(it.workspace.longestBlocked?.ref == ref(2))
    }

    @Test func aRenameKeepsTheEntry() async throws {
        let it = try Fixture()
        it.open(1)
        await it.fleet.refresh()
        #expect(it.fleet.row(for: ref(1))?.session.name == "session1")
        #expect(it.seen == ["session1"])
        it.hub.set("servers/s1/sessions", listing([("renamed", "%1")]))
        await it.fleet.refresh()
        #expect(it.workspace.open == [ref(1)])
        #expect(it.fleet.row(for: ref(1))?.session.name == "renamed")
        it.states.apply(.change(StateEventFrame(server: "s1", target: "default", session: "renamed", state: .done)))
        #expect(it.states.state(of: SessionKey(serverID: "s1", target: "default", session: "renamed"), listed: nil) == .idle)
    }

    @Test func leavingTheGridAndComingBackRestoresIt() throws {
        let it = try Fixture()
        it.open(1, 2, 3)
        it.workspace.activate(ref(1))
        it.workspace.show(ref(3), as: .maximized)
        #expect(it.workspace.arrangement == .maximized)
        #expect(it.workspace.active == ref(3))
        #expect(it.roles == [.visible, .visible, .active])
        let calls = it.workspace.activeTileCalls
        it.workspace.showGrid()
        #expect(it.workspace.open == [ref(1), ref(2), ref(3)])
        #expect(it.workspace.active == ref(1))
        #expect(it.workspace.activeTileCalls > calls, "the active one is in sight")
        #expect(it.roles == [.active, .visible, .visible])
    }

    @Test func theLayoutIsChosenForTheActiveSession() throws {
        let it = try Fixture()
        for arrangement in [Arrangement.focus, .maximized] {
            it.workspace.arrange(as: arrangement)
            #expect(it.workspace.arrangement == .grid, "nothing is open")
        }
        it.open(1, 2, 3)
        it.workspace.activate(ref(2))
        for arrangement in [Arrangement.maximized, .focus, .maximized, .grid, .grid] {
            it.workspace.arrange(as: arrangement)
            #expect(it.workspace.arrangement == arrangement && it.workspace.active == ref(2))
        }
        it.workspace.presentation = .narrowHome
        it.workspace.arrange(as: .focus)
        #expect(it.workspace.arrangement == .grid, "no session is shown")
    }

    @Test func oneWindowIsAllThereIsToSee() throws {
        let it = try Fixture()
        it.open(1)
        #expect(it.workspace.showsOneWindow)
        #expect(!it.workspace.showsOneConversation, "a terminal")
        it.open(2)
        #expect(!it.workspace.showsOneWindow)
        it.workspace.show(ref(1), as: .maximized)
        #expect(it.workspace.showsOneWindow)
        it.workspace.show(ref(1), as: .focus)
        #expect(!it.workspace.showsOneWindow, "the others are in the rail")
        it.workspace.close(ref(2))
        #expect(it.workspace.showsOneWindow)
        it.open(2)
        it.workspace.presentation = .narrowSession
        #expect(it.workspace.showsOneWindow)
    }

    @Test func theSameSessionsStayWhileOneIsMaximizedAndAlone() throws {
        let it = try Fixture()
        it.open(1, 2)
        let first = it.workspace.session(for: ref(1)).base
        it.workspace.show(ref(1), as: .maximized)
        it.workspace.showGrid()
        it.workspace.close(ref(2))
        it.open(2)
        #expect(it.workspace.session(for: ref(1)).base === first)
        #expect(it.roles == [.visible, .active])
    }

    @Test func focusSwapsWithTheRail() throws {
        let it = try Fixture()
        it.open(1, 2, 3)
        it.workspace.show(ref(1), as: .focus)
        #expect(it.roles == [.active, .watching, .watching])
        it.workspace.activate(ref(2))
        #expect(it.workspace.arrangement == .focus)
        #expect(it.roles == [.watching, .active, .watching])
        #expect(it.workspace.open == [ref(1), ref(2), ref(3)])
    }

    @Test func narrowKeepsTheFourMostRecentConnected() throws {
        let it = try Fixture(.narrowSession)
        it.open(1, 2, 3, 4, 5, 6)
        #expect(it.roles == [.closed, .closed, .warm, .warm, .warm, .active])
        it.workspace.activate(ref(1))
        #expect(it.roles == [.active, .closed, .closed, .warm, .warm, .warm])
    }

    @Test func homeHoldsNoSize() throws {
        let it = try Fixture(.narrowSession)
        it.open(1, 2, 3, 4, 5)
        it.workspace.presentation = .narrowHome
        #expect(it.roles == [.closed, .closed, .warm, .warm, .warm])
        #expect(it.workspace.active == ref(5))
    }

    @Test func openingFromHomeShowsIt() throws {
        let it = try Fixture(.narrowHome)
        it.open(1)
        #expect(it.workspace.presentation == .narrowSession)
    }

    @Test func closingTheLastTabGoesHome() throws {
        let it = try Fixture(.narrowSession)
        it.open(1, 2)
        it.workspace.close(ref(2))
        #expect(it.workspace.presentation == .narrowSession)
        #expect(it.workspace.active == ref(1))
        it.workspace.close(ref(1))
        #expect(it.workspace.presentation == .narrowHome)
    }

    @Test func thePreviewWatchesWithoutOpening() throws {
        let it = try Fixture(.narrowSession)
        it.open(1, 2, 3, 4)
        it.workspace.presentation = .narrowHome
        it.workspace.preview = ref(6)
        #expect(it.workspace.terminal(for: ref(6))?.role == .watching)
        #expect(it.workspace.open == [ref(1), ref(2), ref(3), ref(4)])
        #expect(it.workspace.active == ref(4))
        #expect(it.connections.values.count { $0.log.last == "open" } == 4)

        it.workspace.preview = ref(4)
        #expect(it.connections[ref(6)]?.log == ["open", "close"])
        #expect(it.roles == [.closed, .warm, .warm, .watching])
        it.workspace.preview = nil
        #expect(it.roles == [.closed, .warm, .warm, .warm])
    }

    @Test func thePreviewEndsWithHome() throws {
        let it = try Fixture(.narrowHome)
        it.workspace.preview = ref(6)
        it.open(1)
        #expect(it.connections[ref(6)]?.log == ["open", "close"])
        it.workspace.presentation = .narrowHome
        it.open(6)
        #expect(it.workspace.terminal(for: ref(6))?.role == .active)
    }

    @Test func swipingGoesToTheNeighbour() throws {
        let it = try Fixture(.narrowSession)
        it.open(1, 2, 3)
        it.workspace.activateNeighbour(-1)
        #expect(it.workspace.active == ref(2))
        it.workspace.activateNeighbour(1)
        it.workspace.activateNeighbour(1)
        #expect(it.workspace.active == ref(3))
    }

    @Test func foldingKeepsTheSameSessions() throws {
        let it = try Fixture()
        it.open(1, 2)
        it.workspace.drafts[ref(2)] = Draft(text: "half")
        let sessions = it.workspace.open.map { it.workspace.session(for: $0) }
        for presentation in [Presentation.narrowSession, .wide, .narrowSession, .wide] {
            it.workspace.presentation = presentation
        }
        #expect(zip(sessions, it.workspace.open).allSatisfy { $0.id == it.workspace.session(for: $1).id })
        #expect(it.workspace.active == ref(2))
        #expect(it.workspace.drafts[ref(2)]?.text == "half")
        #expect(it.connections[ref(1)]?.log == ["open"])
        #expect(it.connections[ref(2)]?.log == ["open"])
    }

    @Test func theLayoutFollowsTheSpace() throws {
        let it = try Fixture(.narrowHome)
        it.workspace.fit(isWide: false)
        #expect(it.workspace.presentation == .narrowHome)
        it.workspace.fit(isWide: true)
        #expect(it.workspace.presentation == .wide)
        it.workspace.fit(isWide: false)
        #expect(it.workspace.presentation == .narrowHome)
        it.workspace.fit(isWide: true)
        it.open(1)
        it.workspace.fit(isWide: false)
        #expect(it.workspace.presentation == .narrowSession)
    }

    @Test func tilesArePickedByNumber() throws {
        let it = try Fixture()
        it.open(1, 2, 3)
        it.workspace.selectTile(1)
        #expect(it.workspace.active == ref(1))
        let calls = it.workspace.activeTileCalls
        it.workspace.selectTile(1)
        #expect(it.workspace.activeTileCalls > calls, "it can be out of sight")
        it.workspace.activate(ref(2))
        #expect(it.workspace.activeTileCalls == calls + 1, "a click moves nothing")
        it.workspace.activate(ref(1))
        it.workspace.selectTile(9)
        #expect(it.workspace.active == ref(1))
    }

    @Test func closingTheActiveTileBringsTheNextOneIntoSight() throws {
        let it = try Fixture()
        it.open(1, 2, 3)
        let calls = it.workspace.activeTileCalls
        it.workspace.close(ref(1))
        #expect(it.workspace.activeTileCalls == calls, "the active one is still there")
        it.workspace.close(ref(3))
        #expect(it.workspace.active == ref(2))
        #expect(it.workspace.activeTileCalls > calls)
    }

    @Test func theLongestBlockedIsTheEarliest() async throws {
        let it = try Fixture()
        await it.fleet.refresh()
        #expect(it.workspace.longestBlocked == nil)
        it.states.isConnected = true
        it.status(2, .blocked, at: 20)
        it.status(4, .blocked, at: 10)
        it.status(5, .working, at: 5)
        #expect(it.workspace.longestBlocked?.session.name == "session4")
    }

    @Test func theHomeListShowsNoSession() throws {
        let it = try Fixture(.narrowSession)
        it.open(1)
        #expect(it.workspace.shown == ref(1))
        it.workspace.presentation = .narrowHome
        #expect(it.workspace.shown == nil)
        #expect(it.workspace.active == ref(1))
    }

    @Test func theNextWaitingGoesRound() async throws {
        let it = try Fixture()
        await it.fleet.refresh()
        it.states.isConnected = true
        it.status(2, .blocked, at: 20)
        it.status(4, .blocked, at: 10)
        let names = (1...3).map { _ in
            let next = it.workspace.nextBlocked
            next.map { it.workspace.openSession($0.ref) }
            return next?.session.name
        }
        #expect(names == ["session4", "session2", "session4"])
        it.workspace.presentation = .narrowHome
        #expect(it.workspace.nextBlocked?.session.name == "session4")
    }

    @Test func onlyASessionBeingLookedAtCountsAsSeen() async throws {
        let it = try Fixture(.narrowSession)
        it.open(1)
        it.workspace.presentation = .narrowHome
        await it.fleet.refresh()
        #expect(it.seen == [])
        it.workspace.presentation = .narrowSession
        #expect(it.seen == ["session1"])
        it.workspace.isInFront = false
        it.status(1, .done)
        #expect(it.states.state(of: SessionKey(serverID: "s1", target: "default", session: "session1"), listed: nil) == .done)
        it.workspace.isInFront = true
        #expect(it.seen == ["session1", "session1"])
    }

    @Test func theBackgroundClosesEveryTerminal() throws {
        let it = try Fixture()
        it.open(1, 2)
        it.workspace.suspend()
        #expect(it.connections.values.allSatisfy { $0.log == ["open", "close"] })
        it.workspace.resume()
        #expect(it.connections.values.allSatisfy { $0.log == ["open", "close", "open"] })
        it.workspace.closeAll()
        #expect(it.connections.values.allSatisfy { $0.log.last == "close" })
        #expect(it.workspace.activeSession == nil)
        #expect(it.settings.openPanes == [ref(1), ref(2)])
    }

    @Test func anIdUsedAgainOpensTheNewSession() async throws {
        let it = try Fixture()
        await it.fleet.refresh()
        it.open(1)
        it.hub.set("servers/s1/sessions", .json("[]"))
        await it.fleet.refresh()
        #expect(it.workspace.terminal(for: ref(1))?.phase == .ended)
        it.workspace.drafts[ref(1)] = Draft(text: "for the old one")
        it.hub.set("servers/s1/sessions", listing([("again", "%1")]))
        await it.fleet.refresh()
        it.open(1)
        #expect(it.workspace.terminal(for: ref(1))?.phase == .connecting)
        #expect(it.workspace.drafts.isEmpty)
        #expect(it.connections[ref(1)]?.log == ["open"])
    }

    // MARK: Taking the size

    /// Sessions that another device has sized, connected and laid out.
    private func shared(_ presentation: Presentation = .wide, open numbers: Int...) async throws -> Fixture {
        let it = try Fixture(presentation)
        it.hub.set("servers/s1/sessions", .json("[" + (1...6).map {
            #"{"name":"session\#($0)","target":"default","cwd":"/","command":"bash","state":"idle","sizedBy":1,"#
                + #""windows":[{"panes":[{"id":"%\#($0)","command":"bash","cwd":"/","width":200,"height":50}]}]}"#
        }.joined(separator: ",") + "]"))
        await it.fleet.refresh()
        for number in numbers {
            it.open(number)
            it.connections[ref(number)]?.onEvent?(.open)
        }
        // What opening claimed is not what these tests are about.
        it.workspace.activate(ref(numbers[0]), takesSize: false)
        await layOut(it)
        for connection in it.connections.values { connection.log = [] }
        return it
    }

    private func layOut(_ it: Fixture) async {
        for open in it.workspace.open { it.workspace.terminal(for: open)?.setWanted(GridSize(cols: 50, rows: 40)) }
        await it.fleet.refresh(serverID: "s1")
    }

    /// Those that took their size since the last call.
    private func taken(_ it: Fixture) -> [PaneRef] {
        defer { for connection in it.connections.values { connection.log = [] } }
        return it.workspace.open.filter { it.connections[$0]!.log.contains("hand over") }
    }

    private func onlyTaken(_ number: Int, _ it: Fixture) async throws -> Bool {
        try await eventually { it.connections[ref(number)]!.log.contains("hand over") }
        return taken(it) == [ref(number)]
    }

    @Test func openingASessionTakesItsSizeOnceItIsListed() async throws {
        let it = try await shared(open: 1)
        #expect(taken(it) == [])
        it.open(2)
        it.connections[ref(2)]?.onEvent?(.open)
        await layOut(it)
        #expect(try await onlyTaken(2, it))
        await it.fleet.refresh(serverID: "s1")
        #expect(taken(it) == [])
    }

    @Test func onlyTheWindowThatBecomesActiveTakesItsSize() async throws {
        let it = try await shared(open: 1, 2, 3)
        it.workspace.activate(ref(2), takesSize: false)
        #expect(taken(it) == [])
        it.workspace.activate(ref(2))
        #expect(try await onlyTaken(2, it))
        it.workspace.show(ref(3), as: .focus)
        #expect(try await onlyTaken(3, it))
    }

    @Test func comingToTheFrontTakesTheActiveSessionsSize() async throws {
        let it = try await shared(open: 1, 2)
        it.workspace.isInFront = false
        it.workspace.activate(ref(2))
        it.workspace.activate(ref(1))
        #expect(taken(it) == [])
        it.workspace.isInFront = true
        #expect(try await onlyTaken(1, it))
    }

    @Test func comingBackFromTheBackgroundTakesTheSizeOnceItIsListed() async throws {
        let it = try await shared(.narrowSession, open: 1, 2)
        it.workspace.suspend()
        it.workspace.resume()
        for number in 1...2 { it.connections[ref(number)]?.onEvent?(.open) }
        #expect(taken(it) == [])
        await layOut(it)
        #expect(try await onlyTaken(1, it))
    }

    @Test func aTabOutOfSightKeepsItsSizeUntilItIsShown() async throws {
        let it = try await shared(.narrowSession, open: 1, 2)
        it.workspace.presentation = .narrowHome
        it.workspace.suspend()
        it.workspace.resume()
        for number in 1...2 { it.connections[ref(number)]?.onEvent?(.open) }
        await layOut(it)
        #expect(taken(it) == [])
        it.workspace.openSession(ref(1))
        await layOut(it)
        #expect(try await onlyTaken(1, it))
    }
}
