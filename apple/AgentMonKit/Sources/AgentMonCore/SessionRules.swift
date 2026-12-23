/// The agent running in a pane, recognised by its exact process name. A wrapped
/// install (npm runs as `node`) gets no tag rather than a guessed one.
public enum Provider: String, Sendable {
    case claude, codex

    public init?(command: String) {
        self.init(rawValue: command)
    }
}

public struct SessionRow: Hashable, Sendable, Identifiable {
    public let server: ServerSummary
    public let session: Session
    public let pane: Pane
    public let paneCount: Int

    public var id: PaneRef { ref }
    public var ref: PaneRef { PaneRef(serverID: server.id, target: session.target, paneID: pane.id) }
    public var key: SessionKey { SessionKey(serverID: server.id, target: session.target, session: session.name) }
    /// From this pane, not `session.command`, which names tmux's active pane.
    public var provider: Provider? { Provider(command: pane.command) }
}

/// One row per session, showing its first pane, in server order.
public func sessionRows(_ servers: [ServerSummary], _ sessions: [String: [Session]]) -> [SessionRow] {
    servers.flatMap { server in
        (sessions[server.id] ?? []).compactMap { session in
            guard let panes = session.windows.first?.panes, let pane = panes.first else { return nil }
            return SessionRow(server: server, session: session, pane: pane, paneCount: panes.count)
        }
    }
}

extension SessionState {
    var priority: Int {
        switch self {
        case .blocked: 5
        case .done: 4
        case .working: 3
        case .idle: 2
        case .unknown: 1
        }
    }
}

public func rollUp(_ states: some Sequence<SessionState>) -> SessionState {
    states.max { $0.priority < $1.priority } ?? .unknown
}

/// Only `done` can be masked: once seen or in view it reads as idle.
public func presented(_ state: SessionState, seen: Bool, focused: Bool) -> SessionState {
    state == .done && (seen || focused) ? .idle : state
}

/// Highest priority first; equal states keep their order.
public func blockedFirst<Item>(_ items: [Item], state: (Item) -> SessionState) -> [Item] {
    items.enumerated()
        .map { (offset: $0.offset, item: $0.element, priority: state($0.element).priority) }
        .sorted { ($1.priority, $0.offset) < ($0.priority, $1.offset) }
        .map(\.item)
}

/// `previous` is nil the first time a session is seen.
public func isAlertTransition(
    from previous: SessionState?, to next: SessionState, isFocused: Bool, alertOnDone: Bool
) -> Bool {
    guard !isFocused, previous != next else { return false }
    return next == .blocked || (next == .done && alertOnDone)
}

public func isValidSessionName(_ name: String) -> Bool {
    name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]{0,63}/) != nil
}
