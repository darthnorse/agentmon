import Foundation
import Observation

/// Every server and session, kept fresh by listing them again and again. Open
/// sessions learn that their pane has gone, and terminals their size, from the same
/// lists.
@MainActor @Observable public final class Fleet {
    public private(set) var servers: [ServerSummary] = []
    /// The hub can't be reached. The last known sessions stay listed.
    public private(set) var isOffline = false
    public var rows: [SessionRow] { sessionRows(servers, sessions) }

    @ObservationIgnored public var onUnauthorized: (() -> Void)?
    /// Called with a server's id after its sessions have been taken in.
    @ObservationIgnored public var onListed: ((String) -> Void)?

    private var sessions: [String: [Session]] = [:]
    @ObservationIgnored private var serversListedAt = Date.distantPast
    @ObservationIgnored private var listedAt: [String: Date] = [:]
    @ObservationIgnored private var tracked: [PaneRef: any PaneSession] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Servers asked by the loop that have yet to answer. One that is asleep takes
    /// longer to fail than the time between two rounds.
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private let client: HubClient

    public init(client: HubClient) {
        self.client = client
    }

    public func row(for ref: PaneRef) -> SessionRow? {
        guard let server = servers.first(where: { $0.id == ref.serverID }) else { return nil }
        for session in sessions[ref.serverID] ?? [] where session.target == ref.target {
            for window in session.windows {
                if let pane = window.panes.first(where: { $0.id == ref.paneID }) {
                    return SessionRow(server: server, session: session, pane: pane, paneCount: window.panes.count)
                }
            }
        }
        return nil
    }

    public func track(_ session: OpenSession) {
        let session = session.base
        tracked[session.ref] = session
        if listedAt[session.ref.serverID] != nil { report(to: session) }
    }

    public func untrack(_ ref: PaneRef) {
        tracked[ref] = nil
    }

    public func start(every interval: Duration = .seconds(5)) {
        guard loop == nil else { return }
        loop = Task {
            await withDiscardingTaskGroup { group in
                while !Task.isCancelled {
                    if await refreshServers() {
                        for server in servers where asked.insert(server.id).inserted {
                            group.addTask { await self.poll(server.id) }
                        }
                    }
                    try? await Task.sleep(for: interval)
                }
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        asked = []
    }

    private func poll(_ serverID: String) async {
        await refresh(serverID: serverID)
        asked.remove(serverID)
    }

    public func refresh() async {
        guard await refreshServers() else { return }
        await withDiscardingTaskGroup { group in
            for server in servers {
                group.addTask { await self.refresh(serverID: server.id) }
            }
        }
    }

    /// Returns false when nothing new was learnt.
    @discardableResult
    func refreshServers() async -> Bool {
        let requestedAt = Date()
        do {
            let list = try await client.servers()
            guard requestedAt >= serversListedAt else { return false }
            serversListedAt = requestedAt
            // Assigning redraws every list, even when nothing has changed, and a
            // menu open over one loses the tap it is being given.
            if servers != list { servers = list }
            if isOffline { isOffline = false }
        } catch {
            fail(error)
            if requestedAt >= serversListedAt, !(error is CancellationError), error as? HubError != .unauthorized {
                isOffline = true
            }
            return false
        }
        let current = Set(servers.map(\.id))
        for id in sessions.keys where !current.contains(id) { sessions[id] = nil }
        for session in tracked.values where !current.contains(session.ref.serverID) { session.end() }
        return true
    }

    /// Returns false if the sessions could not be listed.
    @discardableResult
    public func refresh(serverID: String) async -> Bool {
        let requestedAt = Date()
        do {
            let list = try await client.sessions(serverID: serverID)
            // Lists can overtake each other. An old one would end a session opened
            // since it was asked for.
            guard requestedAt >= listedAt[serverID] ?? .distantPast else { return true }
            // A restored terminal can ask before the servers are known, and would
            // find itself in no list.
            guard servers.contains(where: { $0.id == serverID }) else { return false }
            listedAt[serverID] = requestedAt
            if sessions[serverID] != list { sessions[serverID] = list }
            for session in tracked.values where session.ref.serverID == serverID { report(to: session) }
            onListed?(serverID)
            return true
        } catch {
            fail(error)
            return false
        }
    }

    private func report(to session: any PaneSession) {
        guard let row = row(for: session.ref) else { return session.end() }
        (session as? TerminalSession)?.reported(row, requestedAt: listedAt[session.ref.serverID]!)
    }

    private func fail(_ error: any Error) {
        if error as? HubError == .unauthorized { onUnauthorized?() }
    }
}
