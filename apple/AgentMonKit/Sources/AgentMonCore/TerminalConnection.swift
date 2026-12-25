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
    /// Gives up the current connection and opens a new one at once.
    func reconnect()
    /// Opens a new connection, which takes the place of the current one once it is open. If
    /// it fails, the current one goes on, and `keepOld` is called. Does nothing without a
    /// connection.
    func handOver(orElse keepOld: @escaping () -> Void)
    /// Drops the frames while disconnected: replaying old keys into an agent is
    /// worse than losing them.
    func send(_ frames: [[UInt8]])
    func resize(_ size: GridSize)
}

/// One pane's terminal, reopened whenever it drops.
@MainActor public final class TerminalConnection: TerminalConnecting {
    public var onEvent: ((ConnectionEvent) -> Void)?

    private let makeSocket: () -> PaneSocket<TerminalMessage>
    private lazy var socket = wiredSocket()
    /// To take the place of `socket`.
    private var successor: (socket: PaneSocket<TerminalMessage>, keepOld: () -> Void)?
    /// What is typed during a handover, which either connection sends once. Nil at other
    /// times. The old one can't take it meanwhile: the host drops the keys it has yet to pass
    /// on when a connection ends.
    private var held: [[UInt8]]?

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
    }

    private func wiredSocket() -> PaneSocket<TerminalMessage> {
        let socket = makeSocket()
        socket.onEvent = { [weak self, weak socket] in self?.handle($0, from: socket) }
        return socket
    }

    private func handle(_ event: ConnectionEvent, from source: PaneSocket<TerminalMessage>?) {
        if let successor, source === successor.socket {
            switch event {
            case .open: promoteSuccessor()
            case .dropped, .tooMany, .unauthorized:
                successor.socket.close()
                self.successor = nil
                sendHeld()
                return successor.keepOld()
            case .connecting, .message: return
            }
        }
        switch event {
        case .open:
            onEvent?(event)
            sendHeld()
        case .dropped, .tooMany, .unauthorized:
            if successor != nil { return promoteSuccessor() }
            held = nil
            onEvent?(event)
        case .connecting, .message:
            onEvent?(event)
        }
    }

    private func promoteSuccessor() {
        guard let successor else { return }
        socket.close()
        socket = successor.socket
        self.successor = nil
    }

    private func sendHeld() {
        for frame in held ?? [] { socket.send(.data(Data(frame))) }
        held = nil
    }

    public func open() { socket.open() }

    public func close() {
        successor?.socket.close()
        successor = nil
        held = nil
        socket.close()
    }

    public func retryNow() { socket.retryNow() }

    public func reconnect() {
        // During a handover a new one is on its way.
        guard held == nil else { return promoteSuccessor() }
        socket.close()
        socket.open()
    }

    public func handOver(orElse keepOld: @escaping () -> Void) {
        guard held == nil, socket.isOpen else { return }
        held = []
        let new = wiredSocket()
        successor = (new, keepOld)
        new.open()
    }

    public func send(_ frames: [[UInt8]]) {
        for frame in frames {
            // A mouse report names a place in the picture of the old one.
            if held == nil || isMouseReport(frame) { socket.send(.data(Data(frame))) } else { held?.append(frame) }
        }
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
