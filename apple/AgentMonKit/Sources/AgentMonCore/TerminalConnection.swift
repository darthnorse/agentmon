import Foundation

public enum ConnectionEvent: Equatable, Sendable {
    case connecting, open, output(Data), state(StateEventFrame)
    case dropped, tooMany, unauthorized
}

@MainActor public protocol TerminalConnecting: AnyObject {
    var onEvent: ((ConnectionEvent) -> Void)? { get set }
    func open()
    func close()
    /// Cuts short a wait to reconnect. Does nothing while connected.
    func retryNow()
    /// Gives up the current connection and opens a new one at once.
    func reconnect()
    /// Drops the frames while disconnected: replaying old keys into an agent is
    /// worse than losing them.
    func send(_ frames: [[UInt8]])
    func resize(_ size: GridSize)
}

/// One pane's terminal, reopened whenever it drops.
@MainActor public final class TerminalConnection: TerminalConnecting {
    public var onEvent: ((ConnectionEvent) -> Void)?

    private let ref: PaneRef
    private let client: HubClient
    private let retry: Retry
    private let pingEvery: Duration
    private let pongWithin: Duration
    private var running: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?

    public init(
        ref: PaneRef, client: HubClient, delay: @escaping (Int) -> Duration = backoff,
        pingEvery: Duration = .seconds(15), pongWithin: Duration = .seconds(10)
    ) {
        self.ref = ref
        self.client = client
        retry = Retry(delay: delay)
        self.pingEvery = pingEvery
        self.pongWithin = pongWithin
    }

    public func open() {
        guard running == nil else { return }
        running = Task { await run() }
    }

    public func close() {
        running?.cancel()
        running = nil
        socket = nil
    }

    public func retryNow() { retry.skip() }

    public func reconnect() {
        close()
        open()
    }

    public func send(_ frames: [[UInt8]]) {
        for frame in frames {
            socket?.send(.data(Data(frame))) { _ in }
        }
    }

    public func resize(_ size: GridSize) {
        socket?.send(.string(#"{"type":"resize","cols":\#(size.cols),"rows":\#(size.rows)}"#)) { _ in }
    }

    /// The pane's screen and history as they are now, over a short connection of
    /// its own that never asks for a size.
    public static func snapshot(of ref: PaneRef, client: HubClient) async throws -> Data {
        let socket = try await connect(ref, client)
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            socket.cancel()
        }
        defer {
            deadline.cancel()
            socket.cancel(with: .goingAway, reason: nil)
        }
        while true {
            if case .data(let screen) = try await socket.receive() { return screen }
        }
    }

    private func run() async {
        while !Task.isCancelled {
            onEvent?(.connecting)
            let end: ConnectionEvent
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
                await client.forgetToken()
                onEvent?(end)
                return
            }
            onEvent?(end)
            await retry.pause()
        }
    }

    private func listen() async throws {
        let socket = try await Self.connect(ref, client)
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
                switch message {
                case .data(let data): onEvent?(.output(data))
                case .string(let text): stateFrame(text).map { onEvent?(.state($0)) }
                @unknown default: break
                }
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

    private func stateFrame(_ text: String) -> StateEventFrame? {
        struct Body: Decodable {
            let t: String
            let state: SessionState
            let session: String
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: Data(text.utf8)), body.t == "state" else {
            return nil
        }
        return StateEventFrame(server: ref.serverID, target: ref.target, session: body.session, state: body.state)
    }

    private static func connect(_ ref: PaneRef, _ client: HubClient) async throws -> URLSessionWebSocketTask {
        let request = try await client.request(
            path: ["servers", ref.serverID, "panes", ref.paneID, "io"],
            query: ["target": ref.target, "restore": "1"], webSocket: true)
        let socket = client.session.webSocketTask(with: request)
        // A pane's history arrives as one frame.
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
            if let response = socket.response as? HTTPURLResponse { try HubClient.check(response, Data()) }
            throw HubError.unreachable
        }
        return socket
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
