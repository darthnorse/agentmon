/// How to go on with a session of Claude or Codex.
public enum ViewChoice: Sendable {
    case terminal, conversation, restart
}

public func viewChoices(_ row: SessionRow) -> [ViewChoice] {
    if row.pane.conversation != nil { return [.terminal, .restart] }
    return row.session.canConverse == true ? [.conversation] : []
}

public func canSwitch(_ state: SessionState) -> Bool { state != .working && state != .blocked }

/// What to ask before switching.
public struct ViewQuestion: Sendable {
    public let choice: ViewChoice
    public let row: SessionRow
    public let title, text, button: String
    /// Also stops what the host would else refuse to stop.
    public let stop: Bool
}

/// Nil if nothing is lost.
/// - Parameters:
///   - conversation: Nil for a terminal.
///   - unread: How many messages the agent has not read yet.
public func viewQuestion(
    _ choice: ViewChoice, _ row: SessionRow, state: SessionState, conversation: ConversationState?, unread: Int
) -> ViewQuestion? {
    let name = row.session.name, agent = row.provider?.name ?? "The agent"
    let verb = choice == .restart ? "restart" : "open"
    func question(_ title: String, _ sentences: [String], stops: Bool, stop: Bool) -> ViewQuestion {
        ViewQuestion(
            choice: choice, row: row, title: title, text: sentences.joined(separator: " "),
            button: stops ? "Stop and \(verb)" : verb.capitalized, stop: stop)
    }

    if choice == .conversation {
        let mayWork = state == .unknown
        let mode = row.session.mode.map { "the mode “\($0)”" } ?? "the mode that asks first"
        return question(
            "Open \(name) as a conversation?",
            (mayWork ? ["\(agent) may be working. It stops."] : []) + [
                "Text typed but not sent in the terminal is lost, and so is anything else running in it.",
                row.provider == .codex ? "It keeps the mode it last used." : "It starts in \(mode).",
            ], stops: mayWork, stop: mayWork)
    }

    let tasks = conversation?.runningTasks.count ?? 0
    var running: [String] = []
    if conversation?.status == .working { running.append("\(agent) is still working") }
    if conversation?.status == .waiting { running.append("\(agent) is waiting for an answer") }
    if tasks > 0 { running.append(tasks == 1 ? "1 background task runs" : "\(tasks) background tasks run") }

    var sentences: [String] = []
    if !running.isEmpty {
        sentences.append(running.joined(separator: ", and ") + (running.count == 1 && tasks < 2 ? ". It stops." : ". They stop."))
    }
    if choice == .terminal, unread > 0 {
        sentences.append(
            unread == 1
                ? "A message was not read yet. It goes back to the message box."
                : "\(unread) messages were not read yet. They go back to the message box.")
    }
    // The host only refuses while there is a program to stop.
    if choice == .restart, unread > 0, conversation?.status != .ended {
        sentences.append(
            unread == 1
                ? "A message was not read yet. It is sent after the restart."
                : "\(unread) messages were not read yet. They are sent after the restart.")
    }
    guard !sentences.isEmpty else { return nil }
    if choice == .terminal, conversation?.id == "" {
        sentences.append("This starts a new conversation, as there is none to continue yet.")
    }
    return question(
        choice == .restart ? "Restart \(name)?" : "Open \(name) in the terminal?", sentences,
        stops: !running.isEmpty, stop: true)
}
