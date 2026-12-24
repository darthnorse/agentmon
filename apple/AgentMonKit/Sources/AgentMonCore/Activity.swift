import Foundation

/// What a conversation shows as one thing.
public enum Entry: Identifiable, Hashable, Sendable {
    case message(Item)
    /// Consecutive steps, with the approvals among them that were answered.
    case activity(id: String, [Item])

    public var id: String {
        switch self {
        case .message(let item): item.id
        case .activity(let id, _): id
        }
    }
}

public func entries(_ items: [Item]) -> [Entry] {
    var entries: [Entry] = []
    for item in items {
        if case .activity(let id, let steps) = entries.last, item.step != nil || item.isAnsweredApproval {
            entries[entries.count - 1] = .activity(id: id, steps + [item])
        } else {
            entries.append(item.step == nil ? .message(item) : .activity(id: item.id, [item]))
        }
    }
    return entries
}

extension Item {
    fileprivate var isAnsweredApproval: Bool {
        guard let request, request.outcome != nil else { return false }
        return switch request.ask {
        case .command, .edit, .tool: true
        case .question, .plan: false
        }
    }
}

/// One line for all of them, such as "Read 3 files, edited brief.md".
public func summary(_ steps: [Item]) -> String { summary(steps.compactMap(\.step)) }

public func summary(_ steps: [Item.Step]) -> String {
    // A helper is started also while it runs.
    let ended = steps.filter { $0.state != .running || $0.verb == .helper }
    var verbs: [Item.Step.Verb] = []
    for step in ended where !verbs.contains(step.verb) { verbs.append(step.verb) }

    let parts = verbs.map { verb in done(verb, ended.filter { $0.verb == verb }) }
        + steps.filter { $0.state == .running && $0.verb != .helper }.map(doing)
    let line = parts.joined(separator: ", ")
    return line.prefix(1).uppercased() + line.dropFirst()
}

private func done(_ verb: Item.Step.Verb, _ steps: [Item.Step]) -> String {
    let failed: Int
    let what: String
    let count: Int
    switch verb {
    case .read, .edit:
        // The last try is what counts.
        var files: [String: Item.Step.State] = [:]
        for step in steps { for name in step.files { files[name] = step.state } }
        (count, failed) = (files.count, files.values.count { $0 == .failed })
        what = (verb == .read ? "read " : "edited ") + (files.count == 1 ? short(files.first!.key) : "\(count) files")
    default:
        (count, failed) = (steps.count, steps.count { $0.state == .failed })
        what =
            switch verb {
            case .search: "searched the code"
            case .web: "searched the web"
            case .helper: "started " + helpers(steps)
            case .run: "ran " + (count == 1 ? short(steps[0].title) : "\(count) commands")
            default: "used " + (count == 1 ? short(steps[0].title) : "\(count) tools")
            }
    }
    if failed == 0 { return what }
    return what + (count == 1 ? " (failed)" : " (\(failed) failed)")
}

private func doing(_ step: Item.Step) -> String {
    switch step.verb {
    case .read: "reading " + short(step.title)
    case .edit: "editing " + short(step.title)
    case .run: "running " + short(step.title)
    case .search: "searching the code"
    case .web: "searching the web"
    case .helper, .other: "using " + short(step.title)
    }
}

/// The host has counted them, as "2 helpers".
private func helpers(_ steps: [Item.Step]) -> String {
    let counts = steps.compactMap { Int($0.title.prefix { $0 != " " }) }
    return steps.count == 1 || counts.count < steps.count ? short(steps[0].title) : "\(counts.reduce(0, +)) helpers"
}

/// On one line, with room for what follows.
private func short(_ title: String) -> String {
    let words = title.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return words.count > 60 ? words.prefix(60) + "…" : words
}

extension Item.Step {
    /// Codex can edit several at once, and the host lists their names.
    fileprivate var files: [String] { verb == .edit ? title.components(separatedBy: ", ") : [title] }
}
