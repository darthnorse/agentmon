/// What the form for a new session holds, besides the name.
public struct NewSession {
    /// As it was when chosen. The kind on screen must not change by itself when a later
    /// list says that the server has other programs.
    public var server: ServerSummary?
    public var folder = ""
    public var command = ""
    private var kind: String?
    private var hostPermissions: Set<String>

    private static let terminal = "terminal"

    @MainActor public init(on server: ServerSummary?, settings: Settings) {
        self.server = server
        kind = settings.lastKind
        hostPermissions = Set(settings.usesHostPermissions)
    }

    public var programs: [Provider] { server?.conversations ?? [] }

    /// Nil for a terminal.
    public var agent: Provider? {
        get {
            guard kind != Self.terminal else { return nil }
            return programs.first { $0.rawValue == kind } ?? programs.first { $0 == .claude } ?? programs.first
        }
        set { kind = newValue?.rawValue ?? Self.terminal }
    }

    /// Or else the agent starts with the permissions set on the host.
    public var skipsChecks: Bool {
        get { agent.map { !hostPermissions.contains($0.rawValue) } ?? false }
        set {
            guard let agent else { return }
            if newValue { hostPermissions.remove(agent.rawValue) } else { hostPermissions.insert(agent.rawValue) }
        }
    }

    public var note: String? {
        if agent != nil { return "Starting an agent in a folder lets that folder’s own settings run." }
        guard let server, programs.isEmpty else { return nil }
        return server.conversations == nil
            ? "Only terminals here. The server may be offline, or its agent too old for conversations."
            : "Neither Claude nor Codex was found on this server."
    }

    @MainActor func remember(in settings: Settings) {
        guard !programs.isEmpty else { return }
        settings.lastKind = agent?.rawValue ?? Self.terminal
        guard let agent else { return }
        settings.usesHostPermissions.removeAll { $0 == agent.rawValue }
        if !skipsChecks { settings.usesHostPermissions.append(agent.rawValue) }
    }
}
