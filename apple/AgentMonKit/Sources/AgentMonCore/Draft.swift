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
}
