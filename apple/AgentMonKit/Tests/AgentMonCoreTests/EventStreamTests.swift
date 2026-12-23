@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

private func frame(_ session: String, _ state: SessionState) -> StateEventFrame {
    StateEventFrame(server: "s", target: "t", session: session, state: state)
}

private func json(_ session: String, _ state: String) -> String {
    #"{"server":"s","target":"t","session":"\#(session)","state":"\#(state)"}"#
}

@Suite struct EventParserTests {
    private func parse(_ text: String) -> [HubEvent] {
        var parser = EventParser()
        return text.utf8.compactMap { parser.push($0) }
    }

    @Test func snapshotsAndChanges() {
        let events = parse("event: snapshot\ndata: [\(json("a", "blocked"))]\n\n: ping\n\nevent: state\ndata: \(json("a", "done"))\n\n")
        #expect(events == [.snapshot([frame("a", .blocked)]), .change(frame("a", .done))])
    }

    @Test func carriageReturnsAreAccepted() {
        #expect(parse("event: state\r\ndata: \(json("a", "idle"))\r\n\r\n") == [.change(frame("a", .idle))])
    }

    @Test func anythingElseIsSkipped() {
        let events = parse("event: board\ndata: {}\n\nevent: state\ndata: {nope\n\ndata: \(json("a", "idle"))\n\nevent: state\ndata: \(json("b", "idle"))\n\n")
        #expect(events == [.change(frame("b", .idle))])
    }

    @Test func charactersSplitAcrossBytesSurvive() {
        #expect(parse("event: state\ndata: \(json("é🙂", "idle"))\n\n") == [.change(frame("é🙂", .idle))])
    }
}

@Test func backoffGrowsToTenSeconds() {
    #expect(backoff(attempt: 0) == .milliseconds(1200))
    #expect(backoff(attempt: 1) == .milliseconds(2400))
    #expect(backoff(attempt: 2) == .milliseconds(4800))
    #expect(backoff(attempt: 3) == .milliseconds(9600))
    #expect(backoff(attempt: 4) == .seconds(10))
    #expect(backoff(attempt: 5000) == .seconds(10))
}

@MainActor @Suite struct EventStreamTests {
    @MainActor final class Log {
        var events: [HubEvent] = []
        var connected: [Bool] = []
        var signedOut = 0
    }

    private func stream(
        _ client: HubClient, _ log: Log, silence: TimeInterval = 60, delay: Duration = .milliseconds(10)
    ) -> EventStream {
        EventStream(
            client: client, silence: silence, delay: { _ in delay },
            onEvent: { log.events.append($0) },
            onConnected: { log.connected.append($0) },
            onUnauthorized: { log.signedOut += 1 })
    }

    @Test func deliversEventsAndReconnectsAfterADrop() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let stream = stream(hub.client(), log)
        defer { stream.stop() }
        stream.start(background: false)

        let first = try await hub.nextConnection()
        #expect(first.request.path == "/api/v1/events")
        #expect(first.request.headers["cookie"] == "agentmon_session=T0")
        first.send("event: snapshot\ndata: []\n\n")
        try await eventually { log.events == [.snapshot([])] }
        first.drop()

        let second = try await hub.nextConnection()
        second.send("event: state\ndata: \(json("a", "blocked"))\n\n")
        try await eventually { log.events.count == 2 }
        #expect(log.connected == [true, false, true])
    }

    @Test func retryNowSkipsTheWait() async throws {
        let hub = try await FakeHub(.refuse(502))
        defer { hub.stop() }
        let log = Log()
        let stream = stream(hub.client(), log, delay: .seconds(60))
        defer { stream.stop() }
        stream.start(background: false)
        try await eventually { log.connected == [false] }
        stream.retryNow()
        _ = try await hub.nextConnection()
    }

    @Test func silenceCountsAsADrop() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let stream = stream(hub.client(), log, silence: 0.5)
        defer { stream.stop() }
        stream.start(background: false)
        _ = try await hub.nextConnection()
        _ = try await hub.nextConnection()
        #expect(log.connected.prefix(2) == [true, false])
    }

    @Test func anExpiredSignInStopsTheStream() async throws {
        let hub = try await FakeHub(.refuse(401))
        defer { hub.stop() }
        let log = Log()
        let client = hub.client()
        let stream = stream(client, log)
        stream.start(background: false)
        try await eventually { log.signedOut == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(hub.requests.count == 1)
        #expect(await !client.isSignedIn)
    }

    @Test func switchingToBackgroundOpensTheNewStreamFirst() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let stream = stream(hub.client(), log)
        defer { stream.stop() }
        stream.start(background: false)
        let first = try await hub.nextConnection()
        try await eventually { log.connected == [true] }

        stream.start(background: true)
        let second = try await hub.nextConnection()
        #expect(second.request.path == "/api/v1/events?background=1")
        try await eventually { first.isClosed }
        #expect(!second.isClosed)
        #expect(!log.connected.contains(false))

        stream.start(background: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(hub.requests.count == 2)
    }

    @Test func stoppingClosesTheConnection() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let stream = stream(hub.client(), log)
        stream.start(background: false)
        let connection = try await hub.nextConnection()
        stream.stop()
        try await eventually { connection.isClosed }
        try await Task.sleep(for: .milliseconds(50))
        #expect(hub.requests.count == 1)
    }
}
