public typealias ConversationEvent = PaneEvent<IncomingMessage>

@MainActor public protocol ConversationConnecting: AnyObject {
    var onEvent: ((ConversationEvent) -> Void)? { get set }
    func open()
    func close()
    /// Cuts short a wait to reconnect. Does nothing while connected.
    func retryNow()
    /// Drops the message while disconnected.
    func send(_ message: OutgoingMessage)
}

/// One pane's conversation, reopened whenever it drops.
@MainActor public final class ConversationConnection: ConversationConnecting {
    public var onEvent: ((ConversationEvent) -> Void)? {
        get { socket.onEvent }
        set { socket.onEvent = newValue }
    }

    private let socket: PaneSocket<IncomingMessage>

    public init(
        ref: PaneRef, client: HubClient, delay: @escaping (Int) -> Duration = backoff,
        pingEvery: Duration = .seconds(15), pongWithin: Duration = .seconds(10)
    ) {
        socket = PaneSocket(
            PaneAddress(ref: ref, name: "conversation"), client: client, delay: delay, pingEvery: pingEvery,
            pongWithin: pongWithin
        ) { if case .string(let text) = $0 { IncomingMessage(text) } else { nil } }
    }

    public func open() { socket.open() }
    public func close() { socket.close() }
    public func retryNow() { socket.retryNow() }
    public func send(_ message: OutgoingMessage) { socket.send(.string(message.json)) }
}
