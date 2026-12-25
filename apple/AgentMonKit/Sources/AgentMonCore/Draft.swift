import Foundation

/// A message being written, kept per session until the app quits.
@MainActor public struct Draft {
    public var text = "" {
        didSet { if text != oldValue { commandPick = nil } }
    }
    /// Counts only until the text changes.
    var commandPick: CommandPick?
    public var attachments: [Attachment] = []
    /// What was sent from here and may still have to come back, oldest first.
    private(set) var sent: [Sent] = []

    struct Sent {
        let id, message, text: String
        let attachments: [Attachment]
        /// The host has it, so it has left the box. The agent has not read it, and the host
        /// can still refuse it.
        var isListed = false
    }

    public init(text: String = "") {
        self.text = text
    }

    /// Whether there is nothing in the box.
    public var isEmpty: Bool { text.isEmpty && attachments.isEmpty }
    private var isBlank: Bool { text.allSatisfy(\.isWhitespace) && attachments.isEmpty }

    /// What to send. Nil when there is nothing but space, or a file is not on the server yet.
    public var message: String? {
        let paths = attachments.compactMap(\.path)
        return isBlank || paths.count < attachments.count ? nil : messageText(text, paths: paths)
    }

    /// Returns the id to send the message with. The host may have it already when the
    /// connection drops, so the same message keeps its id until it is listed.
    mutating func sending(_ message: String) -> String {
        let id = sent.first { !$0.isListed && $0.message == message }?.id ?? UUID().uuidString.lowercased()
        sent.removeAll { !$0.isListed }
        sent.append(Sent(id: id, message: message, text: text, attachments: attachments))
        return id
    }

    /// The host has this item.
    mutating func listed(_ item: Item) {
        guard let index = sent.firstIndex(where: { $0.id == item.id }) else { return }
        if !sent[index].isListed {
            takeAway(index)
            sent[index].isListed = true
        }
        if !item.unread { sent.remove(at: index) }
    }

    /// The host does not have the message, or no longer.
    mutating func missing(_ id: String) {
        guard let index = sent.firstIndex(where: { $0.id == id && $0.isListed }) else { return }
        putBack(sent.remove(at: index))
    }

    /// The host did not take the message, which is still in the box unless that was changed.
    mutating func refused(_ id: String) {
        guard let index = sent.firstIndex(where: { $0.id == id }) else { return }
        if !rest(before: index).hasPrefix(sent[index].text) { putBack(sent.remove(at: index)) }
    }

    /// The agent will not read these. Some can be from another device.
    mutating func takeBack(_ items: [Item]) {
        for item in items.reversed() {
            if sent.contains(where: { $0.id == item.id }) {
                missing(item.id)
            } else {
                putBack(Sent(id: item.id, message: item.text, text: item.text, attachments: []))
            }
        }
    }

    /// Text that was changed since, rather than added to, is all kept.
    private mutating func takeAway(_ index: Int) {
        let rest = rest(before: index)
        if let after = without(sent[index].text, rest) { text = String(text[..<rest.startIndex] + after) }
        attachments.removeAll { file in sent[index].attachments.contains { $0 === file } }
    }

    /// The text from where the message at this index would start.
    private func rest(before index: Int) -> Substring {
        sent[..<index].filter { !$0.isListed }.reduce(text[...]) { without($1.text, $0) ?? $0 }
    }

    /// The box starts with what `sent` holds that is not listed, in its order.
    private mutating func putBack(_ message: Sent) {
        let joinsOn = text.isEmpty || message.text.isEmpty || text.first?.isWhitespace == true
        text = message.text + (joinsOn ? "" : "\n") + text
        attachments = message.attachments + attachments.filter { file in !message.attachments.contains { $0 === file } }
        sent.insert(message, at: 0)
        sent[0].isListed = false
    }
}

/// What follows the message and its line break. Nil if the text does not start with it.
/// Within a word it was changed: "okay" may have replaced "ok".
private func without(_ message: String, _ text: Substring) -> Substring? {
    let after = text.dropFirst(message.count)
    guard !message.isEmpty, text.hasPrefix(message), areApart(message, after) else { return nil }
    return after.first == "\n" ? after.dropFirst() : after
}

private func areApart(_ first: some StringProtocol, _ second: some StringProtocol) -> Bool {
    guard let end = first.last, let start = second.first else { return true }
    return end.isWhitespace || start.isWhitespace
}
