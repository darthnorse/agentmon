/// How to go on with a session of Claude or Codex.
public enum ViewChoice: Sendable {
    case terminal, conversation, restart
}

public func viewChoices(_ row: SessionRow) -> [ViewChoice] {
    if row.pane.conversation != nil { return [.terminal, .restart] }
    return row.provider != nil && row.server.conversations != nil ? [.conversation] : []
}

/// Why it can't be chosen now. Nil if it can.
public func whyNot(_ choice: ViewChoice, _ row: SessionRow, _ state: SessionState, isSwitching: Bool) -> String? {
    if isSwitching { return "Not while a session is switching" }
    if choice == .conversation {
        if row.session.windows.flatMap(\.panes).count != 1 { return "Not with more than one pane" }
        if let provider = row.provider, row.server.conversations?.contains(provider) != true {
            return "\(provider.name) was not found on this server"
        }
        // The host learns which conversation it is from the program's next event.
        if row.session.canConverse != true { return "Send a message first" }
    }
    return switch state {
    case .working: "Not while it works"
    case .blocked: "Not while it waits for you"
    default: nil
    }
}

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
                "Text typed but not sent in the terminal is lost.",
                "Commands and helpers still running in the background stop.",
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
    // The host only refuses a restart while there is a program to stop.
    if unread > 0, choice == .terminal || conversation?.status != .ended {
        let isOne = unread == 1
        let next = choice == .terminal
            ? "\(isOne ? "goes" : "go") back to the message box" : "\(isOne ? "is" : "are") sent after the restart"
        sentences.append(
            "\(isOne ? "A message was" : "\(unread) messages were") not read yet. \(isOne ? "It" : "They") \(next).")
    }
    guard !sentences.isEmpty else { return nil }
    if choice == .terminal, conversation?.id == "" {
        sentences.append("This starts a new conversation, as there is none to continue yet.")
    }
    return question(
        choice == .restart ? "Restart \(name)?" : "Open \(name) in the terminal?", sentences,
        stops: !running.isEmpty, stop: true)
}
