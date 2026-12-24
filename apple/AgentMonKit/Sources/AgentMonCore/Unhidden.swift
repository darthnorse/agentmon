extension String {
    /// With everything that cannot be seen spelled out, as in `\u{202E}`: such marks can
    /// make a command look like another one.
    ///
    /// - Parameter inProse: Keeps what emoji and some languages are written with.
    public func unhidden(inProse: Bool = false) -> String {
        guard unicodeScalars.contains(where: { $0.isHidden(inProse: inProse) }) else { return self }
        var result = UnicodeScalarView()
        for character in self {
            let scalars = character.unicodeScalars
            if character == "\r\n" || inProse && scalars.contains(where: { !$0.isASCII && !$0.isHidden(inProse: true) }) {
                result.append(contentsOf: scalars)
                continue
            }
            for scalar in scalars {
                if scalar.isHidden(inProse: inProse) {
                    let number = String(scalar.value, radix: 16, uppercase: true)
                    result.append(contentsOf: "\\u{\(number)}".unicodeScalars)
                } else {
                    result.append(scalar)
                }
            }
        }
        return String(result)
    }

    /// These change places with what is around them, so `cat א > ב` can look as if it
    /// wrote the other file.
    public var hasRightToLeftLetters: Bool {
        unicodeScalars.contains {
            switch $0.value {
            case 0x590...0x8FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFC, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
                $0.properties.isAlphabetic
            default: false
            }
        }
    }
}

extension Unicode.Scalar {
    fileprivate func isHidden(inProse: Bool) -> Bool {
        if isASCII { return value < 0x20 && self != "\n" && self != "\t" || value == 0x7F }
        if self == "\u{2800}" { return true }
        // Hyphenation, Thai, and Hebrew and Arabic beside Latin words.
        if inProse, ["\u{AD}", "\u{200B}", "\u{200E}", "\u{200F}"].contains(self) { return false }
        return switch properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        case .spaceSeparator: !inProse
        default: properties.isDefaultIgnorableCodePoint
        }
    }
}
