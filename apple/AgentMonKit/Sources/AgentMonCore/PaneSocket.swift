import Foundation

/// Where the hub serves one side of a pane.
struct PaneAddress: Sendable {
    let ref: PaneRef
    let name: String
    var query: [String: String] = [:]

    func connect(_ client: HubClient) async throws -> URLSessionWebSocketTask {
        let request = try await client.request(
            path: ["servers", ref.serverID, "panes", ref.paneID, name],
            query: query.merging(["target": ref.target]) { $1 }, webSocket: true)
        let socket = client.session.webSocketTask(with: request)
        // As shared.MaxAgentMessage: a pane's history, or all that a conversation
        // starts with, arrives as one frame.
        socket.maximumMessageSize = 32 << 20
        let handshake = Handshake()
        socket.delegate = handshake
        let opened = await withTaskCancellationHandler {
            socket.resume()
            return await handshake.opened()
        } onCancel: {
            socket.cancel()
        }
        guard opened else {
            if let response = socket.response as? HTTPURLResponse { try await client.accept(response) }
            throw HubError.unreachable
        }
        return socket
    }
}

/// What a pane's connection says.
public enum PaneEvent<Message: Equatable & Sendable>: Equatable, Sendable {
    case connecting, open, message(Message)
    case dropped, tooMany, unauthorized
}

/// A web socket to one pane, reopened whenever it drops.
@MainActor final class PaneSocket<Message: Equatable & Sendable> {
    var onEvent: ((PaneEvent<Message>) -> Void)?

    private let address: PaneAddress
    private let client: HubClient
    private let retry: Retry
    private let pingEvery: Duration
    private let pongWithin: Duration
    private let read: (URLSessionWebSocketTask.Message) -> Message?
    private var running: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?

    /// - Parameter read: Nil for what is to be left out.
    init(
        _ address: PaneAddress, client: HubClient, delay: @escaping (Int) -> Duration,
        pingEvery: Duration, pongWithin: Duration, read: @escaping (URLSessionWebSocketTask.Message) -> Message?
    ) {
        self.address = address
        self.client = client
        retry = Retry(delay: delay)
        self.pingEvery = pingEvery
        self.pongWithin = pongWithin
        self.read = read
    }

    func open() {
        guard running == nil else { return }
        running = Task { await run() }
    }

    func close() {
        running?.cancel()
        running = nil
        socket = nil
    }

    func retryNow() { retry.skip() }

    var isOpen: Bool { socket != nil }

    /// Drops the message while disconnected.
    func send(_ message: URLSessionWebSocketTask.Message) {
        socket?.send(message) { _ in }
    }

    private func run() async {
        while !Task.isCancelled {
            onEvent?(.connecting)
            let end: PaneEvent<Message>
            do {
                try await listen()
                end = .dropped
            } catch HubError.unauthorized {
                end = .unauthorized
            } catch HubError.tooManyAttempts {
                end = .tooMany
            } catch {
                end = .dropped
            }
            guard !Task.isCancelled else { return }
            socket = nil
            if end == .unauthorized {
                running = nil
                onEvent?(end)
                return
            }
            onEvent?(end)
            await retry.pause()
        }
    }

    private func listen() async throws {
        let socket = try await address.connect(client)
        defer { socket.cancel(with: .goingAway, reason: nil) }
        guard !Task.isCancelled else { return }
        self.socket = socket
        retry.succeeded()
        onEvent?(.open)

        let pings = Task { try await keepAlive(socket) }
        defer { pings.cancel() }
        try await withTaskCancellationHandler {
            while !Task.isCancelled {
                let message = try await socket.receive()
                guard !Task.isCancelled else { return }
                if let message = read(message) { onEvent?(.message(message)) }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    private func keepAlive(_ socket: URLSessionWebSocketTask) async throws {
        while true {
            try await Task.sleep(for: pingEvery)
            let deadline = Task { [pongWithin] in
                try await Task.sleep(for: pongWithin)
                socket.cancel()
            }
            socket.sendPing { error in
                if error == nil { deadline.cancel() }
            }
        }
    }
}

private final class Handshake: RedirectRefuser, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let (results, continuation) = AsyncStream.makeStream(of: Bool.self)

    func opened() async -> Bool {
        for await result in results { return result }
        return false
    }

    func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
    ) {
        continuation.yield(true)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        continuation.finish()
    }
}
