/// A message being written, kept per session until the app quits.
@MainActor public struct Draft {
    public var text = ""
    public var attachments: [Attachment] = []

    public init(text: String = "") {
        self.text = text
    }

    public var isEmpty: Bool { text.isEmpty && attachments.isEmpty }

    /// What to send. Nil when there is nothing, or a file is not on the server yet.
    public var message: String? {
        let paths = attachments.compactMap(\.path)
        return isEmpty || paths.count < attachments.count ? nil : messageText(text, paths: paths)
    }

    /// Text that was changed since, rather than added to, is all kept.
    mutating func takeAway(_ sent: Draft) {
        if text.hasPrefix(sent.text) {
            text.removeFirst(sent.text.count)
        } else if text.hasSuffix(sent.text) {
            text.removeLast(sent.text.count)
        }
        attachments.removeAll { file in sent.attachments.contains { $0 === file } }
    }

    mutating func putBack(_ sent: Draft) {
        let joinsOn = text.isEmpty || sent.text.isEmpty || text.first?.isWhitespace == true
        text = sent.text + (joinsOn ? "" : "\n") + text
        attachments = sent.attachments + attachments
    }
}
