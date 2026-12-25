/// The commands that fit a text of only a slash and the start or a part of a name. The
/// name itself comes first, then those that start with it, those with a word that does,
/// and the others that contain it. The same command twice is listed once.
public func matches(_ text: String, in commands: [Command]) -> [Command] {
    guard text.first == "/", !text.contains(where: \.isWhitespace) else { return [] }
    let typed = text.dropFirst().lowercased()
    func rank(_ command: Command) -> Int? {
        let name = command.name.lowercased()
        if name == typed { return 0 }
        if name.hasPrefix(typed) { return 1 }
        let ends = name.indices.filter { !name[$0].isLetter && !name[$0].isNumber }
        if ends.contains(where: { name[$0...].dropFirst().hasPrefix(typed) }) { return 2 }
        return name.contains(typed) ? 3 : nil
    }
    var seen: Set<Command> = []
    let ranked = Dictionary(grouping: commands.filter { seen.insert($0).inserted }, by: rank)
    return (0...3).flatMap { ranked[$0] ?? [] }
}

/// What was done in the list of commands.
enum CommandPick: Equatable { case selected(Command), closed }

/// The commands offered for what is being written in a window.
@MainActor public struct CommandChoices {
    public let workspace: Workspace
    public let ref: PaneRef

    public init(workspace: Workspace, ref: PaneRef) {
        self.workspace = workspace
        self.ref = ref
    }

    private var draft: Draft { workspace.drafts[ref] ?? Draft() }
    public var text: String { draft.text }

    /// Empty while the list is closed, as it is over a message on its way. It never covers
    /// the card of a request, which a key could then allow unread.
    public var commands: [Command] {
        guard workspace.active == ref, draft.commandPick != .closed, let session = workspace.conversation(for: ref)
        else { return [] }
        let found = matches(text, in: session.state?.commands ?? [])
        return found.isEmpty || session.isSending || !session.waiting.isEmpty ? [] : found
    }

    public var selected: Command? {
        let commands = commands
        if case .selected(let command) = draft.commandPick, commands.contains(command) { return command }
        return commands.first
    }

    /// What Return writes. Nil if it sends the text as it is.
    public var completion: Command? {
        guard let selected else { return nil }
        return draft.commandPick == nil && text == "/" + selected.name ? nil : selected
    }

    /// - Returns: False if the list is not open, as for `close`.
    public func move(by offset: Int) -> Bool {
        let commands = commands
        guard let selected, let index = commands.firstIndex(of: selected) else { return false }
        workspace.drafts[ref]?.commandPick = .selected(commands[min(max(0, index + offset), commands.count - 1)])
        return true
    }

    public func close() -> Bool {
        guard !commands.isEmpty else { return false }
        workspace.drafts[ref]?.commandPick = .closed
        return true
    }

    public func write(_ command: Command) {
        workspace.drafts[ref, default: Draft()].text = "/\(command.name) "
    }
}
