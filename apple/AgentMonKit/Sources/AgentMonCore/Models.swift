/// Mirrors of the hub's JSON, as in web/src/lib/contracts.ts.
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

    /// Nil when the agent is too old to report it.
    public var size: GridSize? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return GridSize(cols: width, rows: height)
    }
}

public struct Window: Codable, Hashable, Sendable {
    public let id: String
    public let index: String
    public let name: String
    public let panes: [Pane]
}

extension Window {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        index = try values.decode(String.self, forKey: .index)
        name = try values.decode(String.self, forKey: .name)
        panes = try values.decodeIfPresent([Pane].self, forKey: .panes) ?? []
    }
}

public struct Session: Codable, Hashable, Sendable {
    public let name: String
    public let server: String
    public let target: String
    public let cwd: String
    public let command: String
    public let windows: [Window]
    public let state: SessionState
    /// How many attached clients have asked for a size.
    public let sizedBy: Int
}

extension Session {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        server = try values.decode(String.self, forKey: .server)
        target = try values.decode(String.self, forKey: .target)
        cwd = try values.decode(String.self, forKey: .cwd)
        command = try values.decode(String.self, forKey: .command)
        windows = try values.decodeIfPresent([Window].self, forKey: .windows) ?? []
        state = try values.decodeIfPresent(SessionState.self, forKey: .state) ?? .unknown
        sizedBy = try values.decodeIfPresent(Int.self, forKey: .sizedBy) ?? 0
    }
}

public struct ServerSummary: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let labels: [String]
    public let enabled: Bool
    public let state: SessionState
}

extension ServerSummary {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        labels = try values.decodeIfPresent([String].self, forKey: .labels) ?? []
        enabled = try values.decode(Bool.self, forKey: .enabled)
        state = try values.decodeIfPresent(SessionState.self, forKey: .state) ?? .unknown
    }
}

public struct SessionInfo: Codable, Hashable, Sendable {
    public let principalId: String
    public let username: String
    public let displayName: String
    public let csrfToken: String
    public let mustChangePassword: Bool
}

extension SessionInfo {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        principalId = try values.decode(String.self, forKey: .principalId)
        username = try values.decode(String.self, forKey: .username)
        displayName = try values.decode(String.self, forKey: .displayName)
        csrfToken = try values.decode(String.self, forKey: .csrfToken)
        mustChangePassword = try values.decodeIfPresent(Bool.self, forKey: .mustChangePassword) ?? false
    }
}

public struct StateEventFrame: Codable, Hashable, Sendable {
    public let server: String
    public let target: String
    public let session: String
    public let state: SessionState

    public var key: SessionKey { SessionKey(serverID: server, target: target, session: session) }
}

extension StateEventFrame {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        server = try values.decode(String.self, forKey: .server)
        target = try values.decode(String.self, forKey: .target)
        session = try values.decode(String.self, forKey: .session)
        state = try values.decodeIfPresent(SessionState.self, forKey: .state) ?? .unknown
    }
}

public struct UploadResponse: Codable, Hashable, Sendable {
    public let path: String
    public let size: Int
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
