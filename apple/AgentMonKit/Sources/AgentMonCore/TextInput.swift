private let pasteConfirmationLength = 200

/// The frames that deliver a message or a paste. Enter goes in its own frame,
/// because agents treat a return inside a burst of text as part of the text.
public func textFrames(_ text: String, bracketedPaste: Bool, submit: Bool) -> [[UInt8]] {
    let unixLines = text
        .replacing("\r\n", with: "\n")
        .replacing("\r", with: "\n")
    let printable = unixLines.unicodeScalars.filter {
        $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
    }
    let body = String(String.UnicodeScalarView(printable))

    var frames: [[UInt8]] = []
    if !body.isEmpty {
        frames.append(Array((bracketedPaste ? "\u{1b}[200~\(body)\u{1b}[201~" : body).utf8))
    }
    if submit {
        frames.append(bytes(for: .enter, applicationCursor: false))
    }
    return frames
}

public func needsPasteConfirmation(_ text: String) -> Bool {
    text.count > pasteConfirmationLength || text.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
}
