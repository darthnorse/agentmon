import Foundation

extension ConversationState {
    /// The one that has run longest is first.
    public var runningTasks: [Task] { tasks.filter { $0.state == .running }.sorted { $0.started < $1.started } }

    /// The one that ended last is first.
    public var finishedTasks: [Task] {
        tasks.filter { $0.state != .running }.sorted { ($0.ended ?? $0.started) > ($1.ended ?? $1.started) }
    }
}

/// Nil for none.
public func runningTasks(_ count: Int) -> String? {
    count == 0 ? nil : count == 1 ? "1 running task" : "\(count) running tasks"
}

/// How long a task has run, or ran. The host's clock can be ahead of this one.
public func lasted(_ task: ConversationState.Task, now: Date) -> String {
    let end = task.state == .running ? Int(now.timeIntervalSince1970 * 1000) : task.ended ?? task.started
    let seconds = max(0, end - task.started) / 1000
    return switch seconds {
    case ..<60: "\(seconds)s"
    case ..<3600: "\(seconds / 60)m \(seconds % 60)s"
    default: "\(seconds / 3600)h \(seconds / 60 % 60)m"
    }
}
