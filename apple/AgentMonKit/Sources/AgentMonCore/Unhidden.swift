extension String {
    /// With everything that cannot be seen spelled out, as in `\u{202E}`: such marks can
    /// make a command look like another one.
    ///
    /// - Parameter inProse: Keeps what emoji and some languages are written with.
    public func unhidden(inProse: Bool = false) -> String {
        if utf8.allSatisfy({ 0x20..<0x7F ~= $0 || $0 == 0x0A || $0 == 0x09 }) { return self }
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
}

extension Unicode.Scalar {
    fileprivate func isHidden(inProse: Bool) -> Bool {
        switch properties.generalCategory {
        case .control: self != "\n" && self != "\t"
        case .format, .lineSeparator, .paragraphSeparator: true
        case .spaceSeparator: !inProse && self != " "
        default: properties.isDefaultIgnorableCodePoint
        }
    }
}
