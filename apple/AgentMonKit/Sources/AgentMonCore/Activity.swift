import Foundation

/// What a conversation shows as one thing.
public enum Entry: Identifiable, Hashable, Sendable {
    case message(Item)
    /// Consecutive steps, with the approvals that were given among them.
    case activity(id: String, [Item])

    public var id: String {
        switch self {
        case .message(let item): item.id
        case .activity(let id, _): id
        }
    }
}

public func entries(_ items: [Item]) -> [Entry] {
    let refused = refusedSteps(items)
    var entries: [Entry] = []
    var steps: [Item] = []
    func endActivity() {
        if let first = steps.first { entries.append(.activity(id: first.id, steps)) }
        steps = []
    }
    for (index, item) in items.enumerated() where !refused.contains(index) {
        if item.step != nil || !steps.isEmpty && item.request?.isAllowed == true {
            steps.append(item)
        } else {
            endActivity()
            entries.append(.message(item))
        }
    }
    endActivity()
    return entries
}

/// The steps that never happened, as the approval for them was not given, or not yet.
/// The host lists them as failed or running, and does not say which request was about
/// which step. One that failed with an exit code did run.
private func refusedSteps(_ items: [Item]) -> Set<Int> {
    var refused: Set<Int> = []
    for (index, item) in items.enumerated() {
        guard let request = item.request, request.isApproval, !request.isAllowed else { continue }
        for before in (0..<index).reversed() {
            guard let step = items[before].step, !refused.contains(before),
                step.state == .running
                    || step.state == .failed && request.outcome != nil && step.output?.hasPrefix("Exit code ") != true,
                request.isAbout(step)
            else { continue }
            refused.insert(before)
            break
        }
    }
    return refused
}

extension Item.Request {
    var isApproval: Bool {
        switch ask {
        case .command, .edit, .tool: true
        case .question, .plan, .unknown: false
        }
    }

    /// Drawing it would stop the app for more than half a second on an M-series Mac, and
    /// 100,000 lines for nine. The host sends up to 32 MB.
    public var isTooLong: Bool {
        let texts = [command ?? "", text ?? ""] + changes.map(\.diff)
        // The path and the box of each file take as long as this many lines.
        let boxes = 40 * changes.count
        return texts.reduce(0) { $0 + $1.utf8.count } > 400_000
            || texts.reduce(boxes) { $0 + $1.utf8.count { $0 == UInt8(ascii: "\n") } } > 5000
    }

    /// The choices, of which only refusals are left if it is too long: nothing is allowed
    /// that could not be read in full.
    public var offered: [Item.Choice] { isTooLong ? choices.filter(\.isRefusal) : choices }

    /// Only the beginning if it is too long.
    public var shown: Item.Request {
        guard isTooLong else { return self }
        func start(_ text: String) -> String {
            let start = String(text.unicodeScalars.prefix(5000))
            return start.utf8.count < text.utf8.count ? start + "…" : text
        }
        var shown = self
        shown.command = command.map(start)
        shown.text = text.map(start)
        shown.changes = changes.prefix(10).map { Item.Change(path: $0.path, diff: start($0.diff)) }
        return shown
    }

    /// Whether one press is the whole answer, with no plan to read and nothing to write.
    public var isAnsweredAtOnce: Bool {
        questions.isEmpty
            ? isApproval && !isTooLong : ask != .unknown && questions.count == 1 && !questions[0].several && !questions[0].options.isEmpty
    }

    fileprivate var isAllowed: Bool { isApproval && (outcome == "allow" || outcome == "always") }

    fileprivate func isAbout(_ step: Item.Step) -> Bool {
        switch ask {
        case .command:
            // Codex names what a command reads or looks for.
            step.verb == .run ? step.title == command : command?.contains(step.title) == true
        case .edit:
            step.verb == .edit && step.title == changes.map { name($0.path) }.joined(separator: ", ")
        case .tool:
            title.hasSuffix(" " + step.title) || inputs.contains { $0 == step.title || name($0) == step.title }
        case .question, .plan, .unknown: false
        }
    }

    /// The texts that a tool is given.
    private var inputs: [String] {
        let input = try? JSONSerialization.jsonObject(with: Data((command ?? "").utf8)) as? [String: Any]
        return (input ?? [:]).values.compactMap { $0 as? String }
    }

    /// What the owner decided. Nil while it waits, and if a message says it instead.
    public var answer: String? {
        guard let outcome else { return nil }
        switch (ask, outcome) {
        case (.question, "answered"):
            return "You answered: " + answers.map { $0.joined(separator: ", ") }.joined(separator: "; ").unhidden(inProse: true)
        case (.plan, "edits"), (.plan, "ask"), (.plan, "yes"): return "You approved the plan"
        case (.plan, "keep"): return "You asked for more planning"
        case (.question, "cancelled"), (.plan, "cancelled"): return "Stopped"
        case (.question, _), (.plan, _): return nil
        case (_, "allow"): return "You allowed " + subject
        case (_, "always"):
            let reach = choices.first { $0.id == outcome }.map {
                "\n" + [$0.label.unhidden(inProse: true), $0.detail.unhidden()].filter { !$0.isEmpty }.joined(separator: ": ")
            }
            return "You allowed " + subject + (reach ?? "")
        case (_, "cancelled"): return "Withdrawn before you allowed " + subject
        default: return "You didn’t allow " + subject
        }
    }

    /// What an approval is about.
    private var subject: String {
        let shown = shown
        return switch ask {
        case .command where command != nil: shown.command!.unhidden()
        case .edit where !changes.isEmpty:
            "changes to " + shown.changes.map { $0.path.unhidden() }.joined(separator: ", ")
                + (shown.changes.count < changes.count ? " and \(changes.count - shown.changes.count) more" : "")
        default: "this: " + [title.unhidden(inProse: true), shown.command?.unhidden()].compactMap(\.self).joined(separator: "\n")
        }
    }
}

private func name(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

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

/// What the agent does now, if it is in the middle of a step.
public func doing(_ steps: [Item]) -> String? {
    let refused = refusedSteps(steps)
    guard let index = steps.indices.last(where: { steps[$0].step?.state == .running && !refused.contains($0) }) else { return nil }
    let line = doing(steps[index].step!)
    return line.prefix(1).uppercased() + line.dropFirst()
}

/// Whether the summary says of anything that it failed.
public func hasFailed(_ steps: [Item]) -> Bool {
    let steps = steps.compactMap(\.step)
    return Set(steps.map(\.verb)).contains { verb in count(verb, steps.filter { $0.verb == verb }).failed > 0 }
}

/// How many things it was done to, and to how many of them in vain.
private func count(_ verb: Item.Step.Verb, _ steps: [Item.Step]) -> (all: Int, failed: Int) {
    guard verb == .read || verb == .edit else { return (steps.count, steps.count { $0.state == .failed }) }
    let files = files(steps)
    return (files.count, files.values.count { $0 == .failed })
}

/// By path if that is known, and with the state after the last try.
private func files(_ steps: [Item.Step]) -> [String: Item.Step.State] {
    let paths = steps.flatMap(\.changes).map(\.path)
    var files: [String: Item.Step.State] = [:]
    for step in steps {
        let named = step.verb == .edit ? step.title.components(separatedBy: ", ") : [step.title]
        let changed = step.changes.isEmpty ? named.map { file in paths.last { name($0) == file } ?? file } : step.changes.map(\.path)
        for file in changed { files[file] = step.state }
    }
    return files
}

private func done(_ verb: Item.Step.Verb, _ steps: [Item.Step]) -> String {
    let (all, failed) = count(verb, steps)
    let what =
        switch verb {
        case .read, .edit:
            (verb == .read ? "read " : "edited ") + (all == 1 ? short(name(files(steps).first!.key)) : "\(all) files")
        case .search: "searched the code"
        case .web: "searched the web"
        case .helper: "started " + helpers(steps)
        case .run: "ran " + (all == 1 ? short(steps[0].title) : "\(all) commands")
        case .other: "used " + (all == 1 ? short(steps[0].title) : "\(all) tools")
        }
    if failed == 0 { return what }
    return what + (all == 1 ? " (failed)" : " (\(failed) failed)")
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
    let words = title.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ").unhidden()
    return words.count > 60 ? words.prefix(60) + "…" : words
}
