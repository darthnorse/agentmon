/// A message being written, kept per session until the app quits.
public struct Draft: Equatable, Sendable {
    public var text = ""

    public init(text: String = "") {
        self.text = text
    }
}
