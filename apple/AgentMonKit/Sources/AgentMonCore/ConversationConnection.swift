public enum ConversationEvent: Equatable, Sendable {
    case connecting, open, message(IncomingMessage)
    case dropped, tooMany, unauthorized
}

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
    public var onEvent: ((ConversationEvent) -> Void)?

    private let socket: PaneSocket

    public init(
        ref: PaneRef, client: HubClient, delay: @escaping (Int) -> Duration = backoff,
        pingEvery: Duration = .seconds(15), pongWithin: Duration = .seconds(10)
    ) {
        socket = PaneSocket(
            PaneAddress(ref: ref, name: "conversation"), client: client, delay: delay, pingEvery: pingEvery,
            pongWithin: pongWithin)
        socket.onEvent = { [weak self] in self?.handle($0) }
    }

    public func open() { socket.open() }
    public func close() { socket.close() }
    public func retryNow() { socket.retryNow() }
    public func send(_ message: OutgoingMessage) { socket.send(.string(message.json)) }

    private func handle(_ event: PaneSocket.Event) {
        switch event {
        case .connecting: onEvent?(.connecting)
        case .open: onEvent?(.open)
        case .text(let text): IncomingMessage(text).map { onEvent?(.message($0)) }
        case .data: break
        case .dropped: onEvent?(.dropped)
        case .tooMany: onEvent?(.tooMany)
        case .unauthorized: onEvent?(.unauthorized)
        }
    }
}
