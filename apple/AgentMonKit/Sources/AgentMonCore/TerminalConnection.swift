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
    private let socket: PaneSocket

    public init(
        ref: PaneRef, client: HubClient, delay: @escaping (Int) -> Duration = backoff,
        pingEvery: Duration = .seconds(15), pongWithin: Duration = .seconds(10)
    ) {
        self.ref = ref
        socket = PaneSocket(
            Self.address(of: ref), client: client, delay: delay, pingEvery: pingEvery, pongWithin: pongWithin)
        socket.onEvent = { [weak self] in self?.handle($0) }
    }

    public func open() { socket.open() }
    public func close() { socket.close() }
    public func retryNow() { socket.retryNow() }

    public func reconnect() {
        close()
        open()
    }

    public func send(_ frames: [[UInt8]]) {
        for frame in frames { socket.send(.data(Data(frame))) }
    }

    public func resize(_ size: GridSize) {
        socket.send(.string(#"{"type":"resize","cols":\#(size.cols),"rows":\#(size.rows)}"#))
    }

    /// The pane's screen and history as they are now, over a short connection of
    /// its own that never asks for a size.
    public static func snapshot(of ref: PaneRef, client: HubClient) async throws -> Data {
        let socket = try await address(of: ref).connect(client)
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

    private static func address(of ref: PaneRef) -> PaneAddress {
        PaneAddress(ref: ref, name: "io", query: ["restore": "1"])
    }

    private func handle(_ event: PaneSocket.Event) {
        switch event {
        case .connecting: onEvent?(.connecting)
        case .open: onEvent?(.open)
        case .data(let data): onEvent?(.output(data))
        case .text(let text): stateFrame(text).map { onEvent?(.state($0)) }
        case .dropped: onEvent?(.dropped)
        case .tooMany: onEvent?(.tooMany)
        case .unauthorized: onEvent?(.unauthorized)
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
}
