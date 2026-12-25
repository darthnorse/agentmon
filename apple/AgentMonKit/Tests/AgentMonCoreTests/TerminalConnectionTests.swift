@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

@MainActor @Suite struct TerminalConnectionTests {
    @MainActor final class Log {
        var events: [ConnectionEvent] = []
        var output: Data {
            events.reduce(into: Data()) { if case .message(.output(let data)) = $1 { $0 += data } }
        }
        func count(_ event: ConnectionEvent) -> Int { events.count { $0 == event } }
    }

    private let ref = PaneRef(serverID: "s1", target: "", paneID: "%12")

    private func connection(
        _ client: HubClient, _ log: Log, delay: @escaping (Int) -> Duration = { _ in .milliseconds(10) },
        pingEvery: Duration = .seconds(15), pongWithin: Duration = .seconds(10)
    ) -> TerminalConnection {
        let connection = TerminalConnection(
            ref: ref, client: client, delay: delay, pingEvery: pingEvery, pongWithin: pongWithin)
        connection.onEvent = { log.events.append($0) }
        return connection
    }

    @Test func asksForThePaneWithTheSignIn() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        #expect(socket.request.path == "/api/v1/servers/s1/panes/%2512/io?restore=1&target=")
        #expect(socket.request.headers["cookie"] == "agentmon_session=T0")
        #expect(socket.request.headers["origin"] == nil)
        try await eventually { log.events == [.connecting, .open] }
    }

    @Test func aLargeFirstFrameArrivesWhole() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        let screen = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        try await hub.nextConnection().sendBinary(screen)
        try await eventually { log.events.last == .message(.output(screen)) }
    }

    @Test func textFramesAreNeverOutput() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        socket.sendText(#"{"t":"state","state":"blocked","session":"api"}"#)
        socket.sendText(#"{"type":"error","code":"x","message":"y"}"#)
        socket.sendText("nonsense")
        socket.sendBinary(Data("end".utf8))
        try await eventually { log.output == Data("end".utf8) }
        #expect(log.events == [
            .connecting, .open,
            .message(.state(StateEventFrame(server: "s1", target: "", session: "api", state: .blocked))),
            .message(.output(Data("end".utf8))),
        ])
    }

    @Test func sendsSizesAsTextAndKeysAsBinary() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        try await eventually { log.count(.open) == 1 }
        connection.resize(GridSize(cols: 80, rows: 24))
        connection.send([Array("hi".utf8), [0x0d]])
        try await eventually { socket.frames.count == 3 }
        #expect(socket.frames == [
            .text(#"{"type":"resize","cols":80,"rows":24}"#), .binary(Array("hi".utf8)), .binary([0x0d]),
        ])
    }

    @Test func keysPressedWhileDisconnectedAreDropped() async throws {
        let hub = try await FakeHub(.refuse(502))
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.send([[0x61]])
        connection.open()
        connection.send([[0x62]])
        let socket = try await hub.nextConnection()
        try await eventually { log.count(.open) == 1 }
        connection.send([[0x63]])
        try await eventually { !socket.frames.isEmpty }
        #expect(socket.frames == [.binary([0x63])])
    }

    @Test func reconnectsWithBackoffThatResetsOnceOpen() async throws {
        let hub = try await FakeHub(.refuse(502), .refuse(502), .accept)
        defer { hub.stop() }
        let log = Log()
        var attempts: [Int] = []
        let connection = connection(hub.client(), log, delay: {
            attempts.append($0)
            return .milliseconds(5)
        })
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        try await eventually { log.count(.open) == 1 }
        socket.drop()
        _ = try await hub.nextConnection()
        try await eventually { log.count(.open) == 2 }
        #expect(attempts == [0, 1, 0])
        #expect(log.count(.dropped) == 3)
    }

    @Test func retryNowOnlySkipsAWait() async throws {
        let hub = try await FakeHub(.refuse(502))
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log, delay: { _ in .seconds(60) })
        defer { connection.close() }
        connection.open()
        try await eventually { log.count(.dropped) == 1 }
        connection.retryNow()
        let socket = try await hub.nextConnection()
        try await eventually { log.count(.open) == 1 }
        connection.retryNow()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!socket.isClosed)
        #expect(hub.requests.count == 2)
    }

    /// The host drops the keys it has yet to pass on when a connection ends.
    @Test func reconnectingKeepsTheOldConnectionUntilTheNewOneIsThere() async throws {
        let hub = try await FakeHub(.accept, .refuse(502), .accept, .accept, .ignore)
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        let first = try await hub.nextConnection()
        try await eventually { log.count(.open) == 1 }
        connection.send([[0x61]])
        connection.reconnect()
        connection.send([[0x62]])
        first.sendBinary(Data("late".utf8))
        let second = try await hub.nextConnection()
        try await eventually { log.count(.open) == 2 && first.isClosed }
        #expect(first.frames == [.binary([0x61]), .binary([0x62])])

        connection.reconnect()
        let third = try await hub.nextConnection()
        try await eventually { log.count(.open) == 3 && second.isClosed }
        connection.send([[0x63]])
        try await eventually { third.frames == [.binary([0x63])] }
        #expect(log.output.isEmpty)

        connection.reconnect()
        try await eventually { hub.requests.count == 5 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!third.isClosed)
        connection.close()
        try await eventually { third.isClosed }
    }

    @Test func closingStaysClosed() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        connection.open()
        let socket = try await hub.nextConnection()
        try await eventually { log.count(.open) == 1 }
        connection.close()
        try await eventually { socket.isClosed }
        try await Task.sleep(for: .milliseconds(100))
        #expect(hub.requests.count == 1)
        #expect(log.events == [.connecting, .open])
    }

    @Test func reconnectStartsOver() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        let first = try await hub.nextConnection()
        try await eventually { log.count(.open) == 1 }
        connection.reconnect()
        let second = try await hub.nextConnection()
        try await eventually { first.isClosed && log.count(.open) == 2 }
        connection.send([[0x61]])
        try await eventually { second.frames == [.binary([0x61])] }
        #expect(log.count(.dropped) == 0)
    }

    @Test func tooManyTerminalsKeepsTrying() async throws {
        let hub = try await FakeHub(.refuse(429), .refuse(429))
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        _ = try await hub.nextConnection()
        #expect(log.count(.tooMany) == 2)
        #expect(log.count(.dropped) == 0)
    }

    @Test func anExpiredSignInStops() async throws {
        let hub = try await FakeHub(.refuse(401))
        defer { hub.stop() }
        let log = Log()
        let client = hub.client()
        let connection = connection(client, log)
        connection.open()
        try await eventually { log.count(.unauthorized) == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(hub.requests.count == 1)
        #expect(await !client.isSignedIn)
    }

    @Test func aHubThatStopsAnsweringCountsAsDropped() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(
            hub.client(), log, pingEvery: .milliseconds(100), pongWithin: .milliseconds(200))
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        try await Task.sleep(for: .milliseconds(600))
        #expect(log.count(.dropped) == 0)
        socket.ignorePings()
        try await eventually { log.count(.dropped) == 1 }
    }

    @Test func aSnapshotIsTheFirstScreenAndNothingElse() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let client = hub.client()
        async let screen = TerminalConnection.snapshot(of: ref, client: client)
        let socket = try await hub.nextConnection()
        socket.sendText(#"{"t":"state","state":"idle","session":"api"}"#)
        socket.sendBinary(Data("screen".utf8))
        socket.sendBinary(Data("later".utf8))
        #expect(try await screen == Data("screen".utf8))
        try await eventually { socket.isClosed }
        #expect(socket.frames.isEmpty)
    }
}
