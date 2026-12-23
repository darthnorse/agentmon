import Foundation

/// Tells of a session that needs input, or has finished, while nobody looks at it.
public struct SessionAlert: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let key: SessionKey
    public let title: String
    public let host: String

    init(key: SessionKey, state: SessionState, host: String) {
        self.key = key
        self.host = host
        title = state == .blocked ? "\(key.session) needs input" : "\(key.session) finished"
    }
}
