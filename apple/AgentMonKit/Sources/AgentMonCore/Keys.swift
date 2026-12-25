public enum TerminalKey: Hashable, Sendable {
    case esc, tab, shiftTab, enter, newline, up, down, left, right
}

public func bytes(for key: TerminalKey, applicationCursor: Bool) -> [UInt8] {
    func arrow(_ letter: Character) -> [UInt8] {
        Array("\u{1b}\(applicationCursor ? "O" : "[")\(letter)".utf8)
    }
    return switch key {
    case .esc: [0x1b]
    case .tab: [0x09]
    case .shiftTab: Array("\u{1b}[Z".utf8)
    case .enter: [0x0d]
    // A bare line feed starts a new line in the agents without submitting.
    case .newline: [0x0a]
    case .up: arrow("A")
    case .down: arrow("B")
    case .right: arrow("C")
    case .left: arrow("D")
    }
}

/// The keys that answer a question without opening its session.
public enum AnswerKey: String, CaseIterable, Sendable {
    case one = "1", two = "2", three = "3", up = "↑", down = "↓", enter = "Return", esc = "Esc"

    func bytes(applicationCursor: Bool) -> [UInt8] {
        let key: TerminalKey
        switch self {
        case .one, .two, .three: return Array(rawValue.utf8)
        case .up: key = .up
        case .down: key = .down
        case .enter: key = .enter
        case .esc: key = .esc
        }
        return AgentMonCore.bytes(for: key, applicationCursor: applicationCursor)
    }
}

/// Text typed while Ctrl is held on the key bar: the first character becomes a
/// control byte and the rest is sent as is.
public func controlBytes(for text: String) -> [UInt8] {
    var bytes = Array(text.utf8)
    if let first = bytes.first, first < 0x80 {
        bytes[0] = first & 0x1f
    }
    return bytes
}

public func isMouseReport(_ bytes: some Collection<UInt8>) -> Bool {
    bytes.starts(with: "\u{1b}[<".utf8) || bytes.starts(with: "\u{1b}[M".utf8)
}
