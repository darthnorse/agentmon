/// A message being written, kept per session until the app quits.
@MainActor public struct Draft {
    public var text = ""
    public var attachments: [Attachment] = []

    public init(text: String = "") {
        self.text = text
    }

    public var isEmpty: Bool { text.isEmpty && attachments.isEmpty }
    var isBlank: Bool { text.allSatisfy(\.isWhitespace) && attachments.isEmpty }

    /// What to send. Nil when there is nothing, or a file is not on the server yet.
    public var message: String? {
        let paths = attachments.compactMap(\.path)
        return isEmpty || paths.count < attachments.count ? nil : messageText(text, paths: paths)
    }

    /// Text that was changed since, rather than added to, is all kept. Within a word
    /// it was changed: "okay" may have replaced "ok".
    mutating func takeAway(_ sent: Draft) {
        let before = text.dropLast(sent.text.count), after = text.dropFirst(sent.text.count)
        if text.hasPrefix(sent.text), areApart(sent.text, after) {
            text = String(after)
        } else if text.hasSuffix(sent.text), areApart(before, sent.text) {
            text = String(before)
        }
        attachments.removeAll { file in sent.attachments.contains { $0 === file } }
    }

    mutating func putBack(_ sent: Draft) {
        let joinsOn = text.isEmpty || sent.text.isEmpty || text.first?.isWhitespace == true
        text = sent.text + (joinsOn ? "" : "\n") + text
        attachments = sent.attachments + attachments
    }
}

private func areApart(_ first: some StringProtocol, _ second: some StringProtocol) -> Bool {
    guard let end = first.last, let start = second.first else { return true }
    return end.isWhitespace || start.isWhitespace
}
