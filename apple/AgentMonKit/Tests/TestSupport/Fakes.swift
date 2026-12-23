@testable import AgentMonCore
import Foundation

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
    public func send(_ frames: [[UInt8]]) {
        log += frames.map { "send \($0)" }
        sent += frames.joined()
    }
    public func resize(_ size: GridSize) { log.append("resize \(size.cols)x\(size.rows)") }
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

public func row(pane size: GridSize?, sizedBy: Int = 0, panes: Int = 1, name: String = "api", ref: PaneRef = testRef) -> SessionRow {
    let pane = Pane(id: ref.paneID, command: "claude", cwd: "/", width: size?.cols, height: size?.rows)
    let session = Session(
        name: name, server: ref.serverID, target: ref.target, cwd: "/", command: "claude",
        windows: [Window(id: "@1", index: "0", name: "w", panes: [pane])], state: .unknown, sizedBy: sizedBy)
    let server = ServerSummary(id: ref.serverID, name: "host", labels: [], enabled: true, state: .unknown)
    return SessionRow(server: server, session: session, pane: pane, paneCount: panes)
}

public let testRef = PaneRef(serverID: "s1", target: "default", paneID: "%1")

public struct TimedOut: Error {
    public init() {}
}

@MainActor public func eventually(_ limit: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < deadline else { throw TimedOut() }
        try await Task.sleep(for: .milliseconds(5))
    }
}
