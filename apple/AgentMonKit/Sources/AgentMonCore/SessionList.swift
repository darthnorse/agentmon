import Foundation

public struct HostGroup: Identifiable, Sendable {
    public let server: ServerSummary
    public let rows: [SessionRow]
    public var id: String { server.id }
}

/// Sessions by host, for the list and the sidebar. Hosts stay in their usual
/// order except that one needing an answer moves up. A host without sessions is
/// listed too, unless a search is on.
public func hostGroups(
    _ servers: [ServerSummary], _ rows: [SessionRow], query: String, state: (SessionRow) -> SessionState
) -> [HostGroup] {
    let query = query.trimmingCharacters(in: .whitespaces)
    let groups = servers.compactMap { server -> HostGroup? in
        let matching = rows.filter { $0.server.id == server.id && (query.isEmpty || $0.matches(query)) }
        guard query.isEmpty || !matching.isEmpty else { return nil }
        return HostGroup(server: server, rows: blockedFirst(matching, state: state))
    }
    return blockedFirst(groups) { $0.rows.contains { state($0) == .blocked } ? .blocked : .idle }
}

extension SessionRow {
    fileprivate func matches(_ query: String) -> Bool {
        [session.name, server.name, session.cwd, session.command]
            .contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
