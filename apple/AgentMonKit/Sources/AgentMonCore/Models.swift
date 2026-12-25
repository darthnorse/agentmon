/// The hub leaves out what is empty or unknown.
extension KeyedDecodingContainer {
    func decode(_: SessionState.Type, forKey key: Key) throws -> SessionState {
        try decodeIfPresent(SessionState.self, forKey: key) ?? .unknown
    }

    func decode<Element: Decodable>(_: [Element].Type, forKey key: Key) throws -> [Element] {
        try decodeIfPresent([Element].self, forKey: key) ?? []
    }

    func decodeIfPresent(_: Provider.Type, forKey key: Key) throws -> Provider? {
        try decodeIfPresent(String.self, forKey: key).flatMap(Provider.init(rawValue:))
    }

    func decodeIfPresent(_: [Provider].Type, forKey key: Key) throws -> [Provider]? {
        try decodeIfPresent([String].self, forKey: key)?.compactMap(Provider.init(rawValue:))
    }
}

/// The parts of the hub's JSON that the app uses.
public enum SessionState: String, Codable, Sendable, CaseIterable {
    case blocked, done, working, idle, unknown

    public init(from decoder: any Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(SessionState.init(rawValue:)) ?? .unknown
    }
}

public struct GridSize: Hashable, Codable, Sendable {
    public var cols: Int
    public var rows: Int

    public init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
    }
}

public struct Pane: Codable, Hashable, Sendable {
    public let id: String
    public let command: String
    public let cwd: String
    public let width: Int?
    public let height: Int?
    /// Set for a pane that is a conversation.
    public var conversation: Provider?

    /// Nil when the agent is too old to report it. The limit is there because a
    /// host picks these numbers and the terminal allocates that many cells.
    public var size: GridSize? {
        guard let width, let height, (1...1000).contains(width), (1...1000).contains(height) else { return nil }
        return GridSize(cols: width, rows: height)
    }
}

public struct Window: Codable, Hashable, Sendable {
    public let panes: [Pane]
}

public struct Session: Codable, Hashable, Sendable {
    public let name: String
    public let target: String
    public let cwd: String
    public let command: String
    public let windows: [Window]
    public let state: SessionState
    /// How many attached clients have asked for a size. Nil from an older agent.
    public let sizedBy: Int?
    /// This terminal can be opened as a conversation.
    public var canConverse: Bool?
    /// Why it can't, in words for the user. Nil from an older agent too.
    public var whyNot: String?
    /// The mode Claude would then start in. Nil while not known, and for Codex.
    public var mode: String?
}

public struct ServerSummary: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// The programs the host has. Nil when its agent is too old for conversations or
    /// can't be reached.
    public var conversations: [Provider]?
}

public struct SessionInfo: Codable, Hashable, Sendable {
    public let csrfToken: String
    public let mustChangePassword: Bool?
}

public struct StateEventFrame: Codable, Hashable, Sendable {
    public let server: String
    public let target: String
    public let session: String
    public let state: SessionState

    public var key: SessionKey { SessionKey(serverID: server, target: target, session: session) }
}

public struct UploadResponse: Codable, Hashable, Sendable {
    public let path: String
}

/// A pane's lasting identity. It leaves out the session name, which can change.
public struct PaneRef: Hashable, Codable, Sendable {
    public let serverID: String
    public let target: String
    public let paneID: String

    public init(serverID: String, target: String, paneID: String) {
        self.serverID = serverID
        self.target = target
        self.paneID = paneID
    }
}

public struct SessionKey: Hashable, Codable, Sendable {
    public let serverID: String
    public let target: String
    public let session: String

    public init(serverID: String, target: String, session: String) {
        self.serverID = serverID
        self.target = target
        self.session = session
    }
}
