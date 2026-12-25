/// The commands that fit a text of only a slash and the start or a part of a name. The
/// name itself comes first, then those that start with it, those with a word that does,
/// and the others that contain it.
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
    let ranked = Dictionary(grouping: commands, by: rank)
    return (0...3).flatMap { ranked[$0] ?? [] }
}

/// What was done in the list of commands. It counts only for the text it was done at.
public struct CommandPick: Equatable, Sendable {
    let text: String
    /// Nil once the list was closed.
    let index: Int?
}

/// The commands offered for what is being written in a window.
@MainActor public struct CommandChoices {
    public let workspace: Workspace
    public let ref: PaneRef

    public init(workspace: Workspace, ref: PaneRef) {
        self.workspace = workspace
        self.ref = ref
    }

    private var session: ConversationSession? { workspace.conversation(for: ref) }
    private var text: String { workspace.drafts[ref]?.text ?? "" }
    private var pick: CommandPick? { session?.commandPick.flatMap { $0.text == text ? $0 : nil } }

    /// Empty while the list is closed. It never covers the card of a request, which a key
    /// could then allow unread.
    public var commands: [Command] {
        guard workspace.active == ref else { return [] }
        if let pick, pick.index == nil { return [] }
        let found = matches(text, in: session?.state?.commands ?? [])
        return found.isEmpty || session?.waiting.isEmpty == false ? [] : found
    }

    /// In a list that is open.
    public var selectedIndex: Int { min(pick?.index ?? 0, commands.count - 1) }
    public var selected: Command? { commands.isEmpty ? nil : commands[selectedIndex] }

    /// What Return writes. Nil if it sends the text as it is.
    public var completion: Command? {
        guard let selected else { return nil }
        return pick == nil && text == "/" + selected.name ? nil : selected
    }

    /// - Returns: False if the list is not open, as for `close`.
    public func move(by offset: Int) -> Bool {
        guard !commands.isEmpty else { return false }
        session?.commandPick = CommandPick(text: text, index: min(max(0, selectedIndex + offset), commands.count - 1))
        return true
    }

    public func close() -> Bool {
        guard !commands.isEmpty else { return false }
        session?.commandPick = CommandPick(text: text, index: nil)
        return true
    }

    public func write(_ command: Command) {
        workspace.drafts[ref, default: Draft()].text = "/\(command.name) "
    }
}
