private let pasteConfirmationLength = 200

/// The frame that delivers a paste. None if nothing of it can be typed.
public func textFrames(_ text: String, bracketedPaste: Bool) -> [[UInt8]] {
    let unixLines = text
        .replacing("\r\n", with: "\n")
        .replacing("\r", with: "\n")
    let printable = unixLines.unicodeScalars.filter {
        $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
    }
    let body = String(String.UnicodeScalarView(printable))
    return body.isEmpty ? [] : [Array((bracketedPaste ? "\u{1b}[200~\(body)\u{1b}[201~" : body).utf8)]
}

public func needsPasteConfirmation(_ text: String) -> Bool {
    text.count > pasteConfirmationLength || text.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
}
