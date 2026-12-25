@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

@MainActor @Suite struct TerminalConnectionTests {
    @MainActor final class Log {
        var events: [ConnectionEvent] = []
        /// How many handovers left the old connection in place.
        var kept = 0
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

    // MARK: Handing over

    /// Connected, with the given answers to the connections that follow.
    private func opened(_ answers: FakeHub.Answer..., on log: Log) async throws -> (FakeHub, TerminalConnection, FakeConnection) {
        let hub = try await FakeHub(answers: [.accept] + answers)
        let connection = connection(hub.client(), log)
        connection.open()
        let first = try await hub.nextConnection()
        try await eventually { log.count(.open) == 1 }
        return (hub, connection, first)
    }

    private func keys(_ text: String) -> [FakeConnection.Frame] { text.utf8.map { .binary([$0]) } }

    private func type(_ text: String, _ connection: TerminalConnection) { connection.send(text.utf8.map { [$0] }) }

    /// The host drops the keys it has yet to pass on when a connection ends.
    @Test func theOldConnectionStaysUntilTheNewOneIsOpen() async throws {
        let log = Log()
        let (hub, connection, old) = try await opened(.ignore, on: log)
        defer { hub.stop() }
        type("a", connection)
        connection.handOver { log.kept += 1 }
        type("b", connection)
        try await eventually { hub.requests.count == 2 }
        old.sendBinary(Data("still drawn".utf8))
        try await eventually { log.output == Data("still drawn".utf8) }
        #expect(!old.isClosed && old.frames == keys("a"))
        connection.close()
        try await eventually { old.isClosed }
        #expect(log.events == [.connecting, .open, .message(.output(Data("still drawn".utf8)))])
    }

    @Test func theNewConnectionGetsWhatWasTypedAfterTheSize() async throws {
        let log = Log()
        let (hub, connection, old) = try await opened(on: log)
        defer { hub.stop(); connection.close() }
        connection.onEvent = {
            log.events.append($0)
            if $0 == .open { connection.resize(GridSize(cols: 50, rows: 40)) }
        }
        connection.handOver { log.kept += 1 }
        type("ab", connection)
        connection.handOver { log.kept += 1 }
        type("c", connection)
        let new = try await hub.nextConnection()
        try await eventually { log.count(.open) == 2 && old.isClosed }
        type("d", connection)
        try await eventually { new.frames.count == 5 }
        #expect(new.frames == [.text(#"{"type":"resize","cols":50,"rows":40}"#)] + keys("abcd"))
        #expect(old.frames == [] && log.kept == 0 && hub.requests.count == 2)
        #expect(log.events == [.connecting, .open, .open])
    }

    @Test(arguments: [401, 429, 502]) func theOldConnectionGoesOnIfTheNewOneIsRefused(status: Int) async throws {
        let log = Log()
        let (hub, connection, old) = try await opened(.refuse(status), on: log)
        defer { hub.stop(); connection.close() }
        connection.handOver { log.kept += 1 }
        type("ab", connection)
        try await eventually { log.kept == 1 }
        type("c", connection)
        try await eventually { old.frames.count == 3 }
        try await Task.sleep(for: .milliseconds(60))
        #expect(old.frames == keys("abc") && !old.isClosed)
        #expect(hub.requests.count == 2 && log.events == [.connecting, .open])
    }

    @Test func theNewConnectionGoesOnIfTheOldOneDrops() async throws {
        let log = Log()
        let (hub, connection, old) = try await opened(on: log)
        defer { hub.stop(); connection.close() }
        old.drop()
        connection.handOver { log.kept += 1 }
        type("ab", connection)
        let new = try await hub.nextConnection()
        try await eventually { new.frames == keys("ab") }
        #expect(log.kept == 0)
    }

    /// Old keys in an agent are worse than lost ones.
    @Test func whatWasTypedIsLostIfNeitherConnectionLives() async throws {
        let log = Log()
        let (hub, connection, old) = try await opened(.hold(502), .accept, on: log)
        defer { hub.stop(); connection.close() }
        connection.handOver { log.kept += 1 }
        type("ab", connection)
        try await eventually { hub.requests.count == 2 }
        old.drop()
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.count(.dropped) == 0)
        hub.releaseHeld()
        let new = try await hub.nextConnection()
        try await eventually { log.count(.open) == 2 }
        type("c", connection)
        try await eventually { !new.frames.isEmpty }
        #expect(new.frames == keys("c") && log.kept == 0)
        #expect(log.count(.dropped) == 1)
    }

    /// It names a place in the picture that is still there.
    @Test func aMouseReportGoesToTheOldConnection() async throws {
        let log = Log()
        let (hub, connection, old) = try await opened(.ignore, on: log)
        defer { hub.stop(); connection.close() }
        let press = Array("\u{1b}[<0;5;5M".utf8)
        connection.handOver { log.kept += 1 }
        connection.send([press, [0x61]])
        try await eventually { !old.frames.isEmpty }
        #expect(old.frames == [.binary(press)])
    }

    /// The old one can hold the size, which goes back as soon as it ends.
    @Test func reconnectingDuringAHandoverEndsTheOldConnectionAndKeepsTheKeys() async throws {
        let log = Log()
        let (hub, connection, old) = try await opened(.hold(nil), on: log)
        defer { hub.stop(); connection.close() }
        connection.handOver { log.kept += 1 }
        type("a", connection)
        try await eventually { hub.requests.count == 2 }
        connection.reconnect()
        try await eventually { old.isClosed }
        #expect(log.count(.open) == 1)
        connection.handOver { log.kept += 1 }
        type("b", connection)
        hub.releaseHeld()
        let new = try await hub.nextConnection()
        try await eventually { new.frames == keys("ab") }
        #expect(hub.requests.count == 2)
    }

    @Test func reconnectingEndsTheOldConnectionAtOnce() async throws {
        let log = Log()
        let (hub, connection, old) = try await opened(.ignore, on: log)
        defer { hub.stop(); connection.close() }
        connection.reconnect()
        try await eventually { hub.requests.count == 2 && old.isClosed }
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
