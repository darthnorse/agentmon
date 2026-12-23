import Foundation
import Observation

/// Every server and session, kept fresh by listing them again and again. Open
/// terminals learn their size, and that their pane has gone, from the same lists.
@MainActor @Observable public final class Fleet {
    public private(set) var servers: [ServerSummary] = []
    /// The hub can't be reached. The last known sessions stay listed.
    public private(set) var isOffline = false
    public var rows: [SessionRow] { sessionRows(servers, sessions) }

    @ObservationIgnored public var onUnauthorized: (() -> Void)?
    /// Called after a server's sessions have been taken in.
    @ObservationIgnored public var onListed: (() -> Void)?

    private var sessions: [String: [Session]] = [:]
    @ObservationIgnored private var serversListedAt = Date.distantPast
    @ObservationIgnored private var listedAt: [String: Date] = [:]
    @ObservationIgnored private var tracked: [PaneRef: TerminalSession] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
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

    public func track(_ session: TerminalSession) {
        tracked[session.ref] = session
        if listedAt[session.ref.serverID] != nil { report(to: session) }
    }

    public func untrack(_ ref: PaneRef) {
        tracked[ref] = nil
    }

    public func start(every interval: Duration = .seconds(5)) {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    public func refresh() async {
        let requestedAt = Date()
        do {
            let list = try await client.servers()
            guard requestedAt >= serversListedAt else { return }
            serversListedAt = requestedAt
            // Assigning redraws every list, even when nothing has changed, and a
            // menu open over one loses the tap it is being given.
            if servers != list { servers = list }
            if isOffline { isOffline = false }
        } catch {
            fail(error)
            if !(error is CancellationError), error as? HubError != .unauthorized { isOffline = true }
            return
        }
        let current = Set(servers.map(\.id))
        for id in sessions.keys where !current.contains(id) { sessions[id] = nil }
        for session in tracked.values where !current.contains(session.ref.serverID) { session.end() }

        await withDiscardingTaskGroup { group in
            for server in servers {
                group.addTask { await self.refresh(serverID: server.id) }
            }
        }
    }

    public func refresh(serverID: String) async {
        let requestedAt = Date()
        do {
            let list = try await client.sessions(serverID: serverID)
            // Lists can overtake each other. An old one would end a session opened
            // since it was asked for.
            guard requestedAt >= listedAt[serverID] ?? .distantPast else { return }
            listedAt[serverID] = requestedAt
            if sessions[serverID] != list { sessions[serverID] = list }
            for session in tracked.values where session.ref.serverID == serverID { report(to: session) }
            onListed?()
        } catch {
            fail(error)
        }
    }

    private func report(to session: TerminalSession) {
        if let row = row(for: session.ref) {
            session.reported(row, requestedAt: listedAt[session.ref.serverID]!)
        } else {
            session.end()
        }
    }

    private func fail(_ error: any Error) {
        if error as? HubError == .unauthorized { onUnauthorized?() }
    }
}
