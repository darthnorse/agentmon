@testable import AgentMonCore
import Foundation
import Observation
import Synchronization
import Testing
import TestSupport

@MainActor @Suite struct FleetTests {
    typealias Reply = StubURLProtocol.Reply

    private static func sessions(_ list: (name: String, pane: String)..., server: String = "s1", delay: TimeInterval = 0) -> Reply {
        let sessions = list.map {
            #"{"name":"\#($0.name)","server":"\#(server)","target":"default","cwd":"/","command":"bash","#
                + #""windows":[{"id":"@1","index":"0","name":"w","panes":[{"id":"\#($0.pane)","command":"bash","cwd":"/","width":200,"height":50}]}]}"#
        }
        return Reply(body: "[\(sessions.joined(separator: ","))]", delay: delay)
    }

    private static let twoServers = Reply.json(
        #"[{"id":"s1","name":"one","labels":[],"enabled":true},{"id":"s2","name":"two","labels":[],"enabled":true}]"#)

    private func start() async throws -> (StubHub, Fleet) {
        let hub = StubHub()
        hub.set("servers", Self.twoServers)
        hub.set("servers/s1/sessions", Self.sessions(("a", "%1"), ("b", "%2")))
        hub.set("servers/s2/sessions", Self.sessions(("c", "%1"), server: "s2"))
        let fleet = Fleet(client: try hub.client())
        await fleet.refresh()
        return (hub, fleet)
    }

    private func track(_ fleet: Fleet, _ ref: PaneRef = testRef) -> (TerminalSession, RecordingConnection) {
        let connection = RecordingConnection()
        let session = TerminalSession(
            ref: ref, connection: connection, snapshot: { Data() }, refresh: {}, onState: { _ in })
        session.role = .active
        fleet.track(session)
        return (session, connection)
    }

    @Test func listsEverySession() async throws {
        let (_, fleet) = try await start()
        #expect(fleet.servers.map(\.id) == ["s1", "s2"])
        #expect(fleet.rows.map(\.session.name) == ["a", "b", "c"])
        #expect(!fleet.isOffline)
    }

    @Test func aHostThatFailsKeepsItsSessions() async throws {
        let (hub, fleet) = try await start()
        let (session, _) = track(fleet)
        hub.set("servers/s1/sessions", .json(#"{"error":"agent unavailable"}"#, status: 502))
        hub.set("servers/s2/sessions", .json("[]"))
        await fleet.refresh()
        #expect(fleet.rows.map(\.session.name) == ["a", "b"])
        #expect(session.phase != .ended)
        #expect(!fleet.isOffline)
    }

    @Test func aPaneMissingFromAFreshListHasEnded() async throws {
        let (hub, fleet) = try await start()
        let (session, connection) = track(fleet)
        hub.set("servers/s1/sessions", Self.sessions(("b", "%2")))
        await fleet.refresh(serverID: "s1")
        #expect(session.phase == .ended)
        #expect(connection.log == ["open", "close"])
    }

    @Test func aServerThatIsGoneEndsItsSessions() async throws {
        let (hub, fleet) = try await start()
        let (session, _) = track(fleet, PaneRef(serverID: "s2", target: "default", paneID: "%1"))
        hub.set("servers", .json(#"[{"id":"s1","name":"one","labels":[],"enabled":true}]"#))
        await fleet.refresh()
        #expect(session.phase == .ended)
        #expect(fleet.rows.map(\.session.name) == ["a", "b"])
    }

    @Test func aRenameKeepsThePane() async throws {
        let (hub, fleet) = try await start()
        let (session, _) = track(fleet)
        hub.set("servers/s1/sessions", Self.sessions(("renamed", "%1")))
        await fleet.refresh()
        #expect(fleet.row(for: testRef)?.session.name == "renamed")
        #expect(session.phase != .ended)
    }

    @Test func aPaneThatIsNotTheFirstIsStillFound() async throws {
        let (hub, fleet) = try await start()
        let (session, _) = track(fleet)
        hub.set("servers/s1/sessions", .json(#"""
            [{"name":"a","server":"s1","target":"default","cwd":"/","command":"bash","windows":[
              {"id":"@1","index":"0","name":"w","panes":[{"id":"%7","command":"bash","cwd":"/"},{"id":"%1","command":"codex","cwd":"/"}]}]}]
            """#))
        await fleet.refresh()
        #expect(session.phase != .ended)
        #expect(fleet.row(for: testRef)?.provider == .codex)
        #expect(fleet.row(for: testRef)?.paneCount == 2)
    }

    @Test func offlineKeepsTheList() async throws {
        let (hub, fleet) = try await start()
        let (session, _) = track(fleet)
        hub.set("servers", .init(failure: .notConnectedToInternet))
        await fleet.refresh()
        #expect(fleet.isOffline)
        #expect(fleet.rows.count == 3)
        #expect(session.phase != .ended)
        hub.set("servers", Self.twoServers)
        await fleet.refresh()
        #expect(!fleet.isOffline)
    }

    @Test func anExpiredSignInIsReported() async throws {
        let (hub, fleet) = try await start()
        var signedOut = 0
        fleet.onUnauthorized = { signedOut += 1 }
        hub.set("servers", .json(#"{"error":"unauthorized"}"#, status: 401))
        await fleet.refresh()
        #expect(signedOut == 1)
        #expect(!fleet.isOffline)
    }

    @Test func aSlowOlderListNeverReplacesANewerOne() async throws {
        let (hub, fleet) = try await start()
        hub.set("servers/s1/sessions", Self.sessions(("a", "%1"), delay: 0.3))
        async let slow: Void = fleet.refresh(serverID: "s1")
        try await Task.sleep(for: .milliseconds(100))
        hub.set("servers/s1/sessions", Self.sessions(("a", "%1"), ("new", "%9")))
        await fleet.refresh(serverID: "s1")
        let (session, _) = track(fleet, PaneRef(serverID: "s1", target: "default", paneID: "%9"))
        await slow
        #expect(session.phase != .ended)
        #expect(fleet.rows.map(\.session.name) == ["a", "new", "c"])
    }

    @Test func aTrackedSessionStartsAtTheKnownSize() async throws {
        let (_, fleet) = try await start()
        let (session, _) = track(fleet)
        #expect(session.shownSize == GridSize(cols: 200, rows: 50))
        #expect(!session.offersFit)
    }

    @Test func refreshesWhileRunning() async throws {
        let (hub, fleet) = try await start()
        fleet.start(every: .milliseconds(20))
        hub.set("servers/s2/sessions", .json("[]"))
        try await eventually { fleet.rows.count == 2 }
        fleet.stop()
        hub.set("servers/s1/sessions", .json("[]"))
        try await Task.sleep(for: .milliseconds(80))
        #expect(fleet.rows.count == 2)
    }

    @Test func anOldServerListDoesNotReplaceANewerOne() async throws {
        let (hub, fleet) = try await start()
        let one = #"{"id":"s1","name":"one","labels":[],"enabled":true}"#
        var old = StubURLProtocol.Reply.json("[\(one)]")
        old.delay = 0.3
        hub.set("servers", old)
        let before = hub.received.count
        let first = Task { await fleet.refresh() }
        try await eventually { hub.received.count > before }
        hub.set("servers", .json(#"[\#(one),{"id":"s2","name":"two","labels":[],"enabled":true}]"#))
        await fleet.refresh()
        await first.value
        #expect(fleet.servers.map(\.id) == ["s1", "s2"])
    }

    @Test func anUnchangedListRedrawsNothing() async throws {
        let (hub, fleet) = try await start()
        let changes = Mutex(0)
        func watch() {
            withObservationTracking { _ = (fleet.rows, fleet.isOffline) } onChange: { changes.withLock { $0 += 1 } }
        }
        watch()
        await fleet.refresh()
        #expect(changes.withLock { $0 } == 0)
        hub.set("servers/s1/sessions", Self.sessions(("a", "%1")))
        await fleet.refresh()
        #expect(changes.withLock { $0 } == 1)
    }
}
