import Foundation

public enum TerminalMessage: Equatable, Sendable {
    case output(Data), state(StateEventFrame)
}

public typealias ConnectionEvent = PaneEvent<TerminalMessage>

@MainActor public protocol TerminalConnecting: AnyObject {
    var onEvent: ((ConnectionEvent) -> Void)? { get set }
    func open()
    func close()
    /// Cuts short a wait to reconnect. Does nothing while connected.
    func retryNow()
    /// Opens a new connection at once, which takes the place of the current one. That one
    /// still sends until then.
    func reconnect()
    /// Drops the frames while disconnected: replaying old keys into an agent is
    /// worse than losing them.
    func send(_ frames: [[UInt8]])
    func resize(_ size: GridSize)
}

/// One pane's terminal, reopened whenever it drops.
@MainActor public final class TerminalConnection: TerminalConnecting {
    public var onEvent: ((ConnectionEvent) -> Void)?

    private let makeSocket: () -> PaneSocket<TerminalMessage>
    private var socket: PaneSocket<TerminalMessage>
    /// Open until its successor is, or has failed: when a connection ends, the host drops
    /// the keys it has yet to pass on.
    private var replaced: PaneSocket<TerminalMessage>?

    public init(
        ref: PaneRef, client: HubClient, delay: @escaping (Int) -> Duration = backoff,
        pingEvery: Duration = .seconds(15), pongWithin: Duration = .seconds(10)
    ) {
        makeSocket = {
            PaneSocket(
                Self.address(of: ref), client: client, delay: delay, pingEvery: pingEvery, pongWithin: pongWithin
            ) {
                switch $0 {
                case .data(let data): .output(data)
                case .string(let text): Self.stateFrame(text, of: ref).map { .state($0) }
                @unknown default: nil
                }
            }
        }
        socket = makeSocket()
        socket.onEvent = { [weak self] in self?.handle($0) }
    }

    private func handle(_ event: ConnectionEvent) {
        if event != .connecting { endReplaced() }
        onEvent?(event)
    }

    private func endReplaced() {
        replaced?.close()
        replaced = nil
    }

    public func open() { socket.open() }

    public func close() {
        endReplaced()
        socket.close()
    }

    public func retryNow() { socket.retryNow() }

    public func reconnect() {
        endReplaced()
        replaced = socket
        socket.onEvent = nil
        socket = makeSocket()
        socket.onEvent = { [weak self] in self?.handle($0) }
        socket.open()
    }

    public func send(_ frames: [[UInt8]]) {
        for frame in frames { (replaced ?? socket).send(.data(Data(frame))) }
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

    private static func stateFrame(_ text: String, of ref: PaneRef) -> StateEventFrame? {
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
