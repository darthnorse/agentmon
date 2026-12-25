@testable import AgentMonCore
import Foundation
import Observation
import Synchronization

@MainActor public final class RecordingConnection: TerminalConnecting {
    public init() {}
    /// Typed bytes.
    public private(set) var sent: [UInt8] = []
    public var onEvent: ((ConnectionEvent) -> Void)?
    public var log: [String] = []
    public func open() { log.append("open") }
    public func close() { log.append("close") }
    public func retryNow() { log.append("retry") }
    public func reconnect() { log.append("reconnect") }
    /// Tells of a handover that failed.
    public private(set) var keepOld: (() -> Void)?
    public func handOver(orElse keepOld: @escaping () -> Void) {
        log.append("hand over")
        self.keepOld = keepOld
    }
    public func send(_ frames: [[UInt8]]) {
        log += frames.map { "send \($0)" }
        sent += frames.joined()
    }
    public func resize(_ size: GridSize) { log.append("resize \(size.cols)x\(size.rows)") }
}

@MainActor public final class RecordingConversation: ConversationConnecting {
    public init() {}
    public var onEvent: ((ConversationEvent) -> Void)?
    public var log: [String] = []
    public var sent: [OutgoingMessage] = []
    public func open() { log.append("open") }
    public func close() { log.append("close") }
    public func retryNow() { log.append("retry") }
    public func send(_ message: OutgoingMessage) { sent.append(message) }

    public func say(_ state: ConversationState, items: [Item]? = nil, earlier: Bool = false) {
        onEvent?(.message(.state(state, items: items, earlier: earlier)))
    }
}

public func conversationState(
    _ status: ConversationState.Status = .idle, agent: String = "claude", id: String = "a", model: String = "m",
    mode: String = "plan", endedBecause: String = "", models: [ConversationState.Model] = [],
    modes: [ConversationState.Mode] = [], commands: [Command] = [], tasks: [ConversationState.Task] = []
) -> ConversationState {
    ConversationState(
        agent: agent, id: id, model: model, mode: mode, status: status, endedBecause: endedBecause, models: models,
        modes: modes, commands: commands, tasks: tasks)
}

public func runningTasks(_ count: Int) -> [ConversationState.Task] {
    (0..<count).map { .init(id: "\($0)", kind: .shell, title: "t", started: 0, state: .running) }
}

@MainActor public final class RecordingSurface: TerminalSurface {
    public init() {}
    public var applicationCursor = false
    public var bracketedPaste = false
    public var log: [String] = []
    public func reset() { log.append("reset") }
    public func feed(_ data: Data) { log.append(String(decoding: data, as: UTF8.self)) }
    public func setGrid(_ size: GridSize) { log.append("grid \(size.cols)x\(size.rows)") }
}

public func row(pane size: GridSize?, sizedBy: Int = 0, panes: Int = 1) -> SessionRow {
    let pane = Pane(id: testRef.paneID, command: "claude", cwd: "/", width: size?.cols, height: size?.rows)
    let session = Session(
        name: "api", target: testRef.target, cwd: "/", command: "claude",
        windows: [Window(panes: [pane])], state: .unknown, sizedBy: sizedBy)
    let server = ServerSummary(id: testRef.serverID, name: "host")
    return SessionRow(server: server, session: session, pane: pane, paneCount: panes)
}

public let testRef = PaneRef(serverID: "s1", target: "default", paneID: "%1")

/// Counts how often something read here changes, up to the first time.
public func countChanges(_ read: () -> Void) -> () -> Int {
    final class Count: Sendable { let value = Mutex(0) }
    let count = Count()
    withObservationTracking(read) { count.value.withLock { $0 += 1 } }
    return { count.value.withLock { $0 } }
}

public struct TimedOut: Error {
    public init() {}
}

/// - Parameter limit: Long, as all tests with views wait for one main thread.
@MainActor public func eventually(_ limit: Duration = .seconds(20), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TimedOut() }
        try await Task.sleep(for: .milliseconds(5))
    }
}

extension Workspace {
    /// With these open, and the first one active.
    public static func holding(_ sessions: OpenSession...) throws -> Workspace {
        let settings = newSettings()
        settings.openPanes = sessions.map(\.base.ref)
        settings.conversationPanes = sessions.compactMap(\.conversation?.ref)
        let client = try unreachableClient()
        let workspace = Workspace(
            client: client, fleet: Fleet(client: client), states: SessionStates(), settings: settings,
            makeTerminal: { ref in sessions.compactMap(\.terminal).first { $0.ref == ref }! },
            makeConversation: { ref in sessions.compactMap(\.conversation).first { $0.ref == ref }! }, onSeen: { _ in })
        workspace.presentation = .wide
        return workspace
    }
}

/// A workspace with these panes open, and the connections it has made.
@MainActor public final class OpenPanes {
    public let fleet: Fleet
    public private(set) var workspace: Workspace!
    public private(set) var conversations: [PaneRef: RecordingConversation] = [:]
    public private(set) var terminals: [PaneRef: RecordingConnection] = [:]

    public init(
        conversations: [PaneRef] = [], terminals: [PaneRef] = [], settings: Settings = newSettings(),
        presentation: Presentation = .wide, client: HubClient? = nil
    ) throws {
        settings.openPanes = conversations + terminals
        settings.conversationPanes = conversations
        let client = try client ?? unreachableClient()
        fleet = Fleet(client: client)
        workspace = Workspace(client: client, fleet: fleet, states: SessionStates(), settings: settings) { [weak self] ref in
            let connection = RecordingConnection()
            self?.terminals[ref] = connection
            return TerminalSession(
                ref: ref, connection: connection, settle: .zero, snapshot: { Data() }, refresh: {}, onState: { _ in })
        } makeConversation: { [weak self] ref in
            let connection = RecordingConversation()
            self?.conversations[ref] = connection
            return ConversationSession(ref: ref, connection: connection, refresh: {})
        } onSeen: { _ in }
        workspace.presentation = presentation
    }
}

@MainActor public func newSettings() -> Settings { Settings(UserDefaults(suiteName: UUID().uuidString)!) }

private func unreachableClient() throws -> HubClient {
    HubClient(address: try HubAddress(userInput: "http://localhost:1", allowLocalHTTP: true), tokens: MemoryTokenStore())
}
