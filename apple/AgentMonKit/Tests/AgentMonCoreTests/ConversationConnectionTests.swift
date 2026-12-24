@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

private let ref = PaneRef(serverID: "s1", target: "", paneID: "%12")

@MainActor @Suite struct ConversationConnectionTests {
    @MainActor final class Log {
        var events: [ConversationEvent] = []
        var messages: [IncomingMessage] {
            events.compactMap { if case .message(let message) = $0 { message } else { nil } }
        }
    }

    private func connection(_ client: HubClient, _ log: Log) -> ConversationConnection {
        let connection = ConversationConnection(ref: ref, client: client, delay: { _ in .milliseconds(10) })
        connection.onEvent = { log.events.append($0) }
        return connection
    }

    @Test func messagesArriveInOrderWithoutTheUnknown() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        socket.sendText(#"{"t":"new"}"#)
        socket.sendText("nonsense")
        socket.sendBinary(Data("binary".utf8))
        socket.sendText(#"{"t":"text","id":"1","text":"a"}"#)
        socket.sendText(#"{"t":"refused","id":"","reason":"No"}"#)
        try await eventually { log.messages.count == 2 }
        #expect(log.events == [
            .connecting, .open, .message(.text(id: "1", "a")), .message(.refused(id: "", reason: "No")),
        ])
    }

    @Test func aLargeMessageArrivesWhole() async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.open()
        let text = String(repeating: "a", count: 3_000_000)
        try await hub.nextConnection().sendText(#"{"t":"text","id":"1","text":"\#(text)"}"#)
        try await eventually { log.messages == [.text(id: "1", text)] }
    }

    @Test func messagesWrittenWhileDisconnectedAreDropped() async throws {
        let hub = try await FakeHub(.refuse(502))
        defer { hub.stop() }
        let log = Log()
        let connection = connection(hub.client(), log)
        defer { connection.close() }
        connection.send(OutgoingMessage(.send, id: "1", text: "before"))
        connection.open()
        connection.send(OutgoingMessage(.send, id: "2", text: "too early"))
        let socket = try await hub.nextConnection()
        try await eventually { log.events.last == .open }
        connection.send(OutgoingMessage(.stop))
        try await eventually { !socket.frames.isEmpty }
        #expect(socket.frames == [.text(#"{"t":"stop"}"#)])
    }
}

/// What the connections to a terminal and to a conversation have in common.
@MainActor @Suite struct PaneSocketTests {
    enum Address: String, CaseIterable {
        case terminal = "io?restore=1&target="
        case conversation = "conversation?target="
    }

    enum Event { case connecting, open, content, dropped, tooMany, unauthorized }

    @MainActor final class Connection {
        private(set) var events: [Event] = []
        private let terminal: TerminalConnection?
        private let conversation: ConversationConnection?

        init(
            _ address: Address, _ client: HubClient, delay: @escaping (Int) -> Duration = { _ in .milliseconds(10) },
            pingEvery: Duration = .seconds(15), pongWithin: Duration = .seconds(10)
        ) {
            switch address {
            case .terminal:
                terminal = TerminalConnection(
                    ref: ref, client: client, delay: delay, pingEvery: pingEvery, pongWithin: pongWithin)
                conversation = nil
            case .conversation:
                terminal = nil
                conversation = ConversationConnection(
                    ref: ref, client: client, delay: delay, pingEvery: pingEvery, pongWithin: pongWithin)
            }
            terminal?.onEvent = { [weak self] in
                let event: Event = switch $0 {
                case .connecting: .connecting
                case .open: .open
                case .output, .state: .content
                case .dropped: .dropped
                case .tooMany: .tooMany
                case .unauthorized: .unauthorized
                }
                self?.events.append(event)
            }
            conversation?.onEvent = { [weak self] in
                let event: Event = switch $0 {
                case .connecting: .connecting
                case .open: .open
                case .message: .content
                case .dropped: .dropped
                case .tooMany: .tooMany
                case .unauthorized: .unauthorized
                }
                self?.events.append(event)
            }
        }

        func open() { terminal?.open(); conversation?.open() }
        func close() { terminal?.close(); conversation?.close() }
        func retryNow() { terminal?.retryNow(); conversation?.retryNow() }
        func count(_ event: Event) -> Int { events.count { $0 == event } }
    }

    @Test(arguments: Address.allCases)
    func asksForThePaneWithTheSignIn(_ address: Address) async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let connection = Connection(address, hub.client())
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        #expect(socket.request.path == "/api/v1/servers/s1/panes/%2512/\(address.rawValue)")
        #expect(socket.request.headers["cookie"] == "agentmon_session=T0")
        #expect(socket.request.headers["origin"] == nil)
        try await eventually { connection.events == [.connecting, .open] }
    }

    @Test(arguments: Address.allCases)
    func reconnectsWithBackoffThatResetsOnceOpen(_ address: Address) async throws {
        let hub = try await FakeHub(.refuse(502), .refuse(502), .accept)
        defer { hub.stop() }
        var attempts: [Int] = []
        let connection = Connection(address, hub.client(), delay: {
            attempts.append($0)
            return .milliseconds(5)
        })
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        try await eventually { connection.count(.open) == 1 }
        socket.drop()
        _ = try await hub.nextConnection()
        try await eventually { connection.count(.open) == 2 }
        #expect(attempts == [0, 1, 0])
        #expect(connection.count(.dropped) == 3)
    }

    @Test(arguments: Address.allCases)
    func retryNowOnlySkipsAWait(_ address: Address) async throws {
        let hub = try await FakeHub(.refuse(502))
        defer { hub.stop() }
        let connection = Connection(address, hub.client(), delay: { _ in .seconds(60) })
        defer { connection.close() }
        connection.open()
        try await eventually { connection.count(.dropped) == 1 }
        connection.retryNow()
        let socket = try await hub.nextConnection()
        try await eventually { connection.count(.open) == 1 }
        connection.retryNow()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!socket.isClosed)
        #expect(hub.requests.count == 2)
    }

    @Test(arguments: Address.allCases)
    func closingStaysClosed(_ address: Address) async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let connection = Connection(address, hub.client())
        connection.open()
        let socket = try await hub.nextConnection()
        try await eventually { connection.count(.open) == 1 }
        connection.close()
        try await eventually { socket.isClosed }
        try await Task.sleep(for: .milliseconds(100))
        #expect(hub.requests.count == 1)
        #expect(connection.events == [.connecting, .open])
    }

    @Test(arguments: Address.allCases)
    func tooManyOpenKeepsTrying(_ address: Address) async throws {
        let hub = try await FakeHub(.refuse(429), .refuse(429))
        defer { hub.stop() }
        let connection = Connection(address, hub.client())
        defer { connection.close() }
        connection.open()
        _ = try await hub.nextConnection()
        #expect(connection.count(.tooMany) == 2)
        #expect(connection.count(.dropped) == 0)
    }

    @Test(arguments: Address.allCases)
    func anExpiredSignInStops(_ address: Address) async throws {
        let hub = try await FakeHub(.refuse(401))
        defer { hub.stop() }
        let client = hub.client()
        let connection = Connection(address, client)
        connection.open()
        try await eventually { connection.count(.unauthorized) == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(hub.requests.count == 1)
        #expect(await !client.isSignedIn)
    }

    @Test(arguments: Address.allCases)
    func aHubThatStopsAnsweringCountsAsDropped(_ address: Address) async throws {
        let hub = try await FakeHub()
        defer { hub.stop() }
        let connection = Connection(
            address, hub.client(), pingEvery: .milliseconds(100), pongWithin: .milliseconds(200))
        defer { connection.close() }
        connection.open()
        let socket = try await hub.nextConnection()
        try await Task.sleep(for: .milliseconds(600))
        #expect(connection.count(.dropped) == 0)
        socket.ignorePings()
        try await eventually { connection.count(.dropped) == 1 }
    }
}
