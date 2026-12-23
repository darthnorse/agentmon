public enum CellColor: Hashable, Sendable {
    case standard
    case indexed(UInt8)
    case rgb
}

public struct Cell: Sendable {
    let text: String
    let width: Int
    let foreground: CellColor
    /// Bold, dim, italic or underlined.
    let isStyled: Bool

    /// - Parameter text: Empty for a cell nothing was written to.
    /// - Parameter width: 0 for the second half of a wide character.
    public init(text: String, width: Int, foreground: CellColor, isStyled: Bool) {
        self.text = text.isEmpty ? " " : text
        self.width = width
        self.foreground = foreground
        self.isStyled = isStyled
    }

    var isBlank: Bool { text == " " }
}

public struct CellRow: Sendable {
    let cells: [Cell]
    /// Whether the terminal, not the program, broke the line before this row.
    let isWrapped: Bool

    public init(cells: [Cell], isWrapped: Bool) {
        self.cells = cells
        self.isWrapped = isWrapped
    }
}

public struct CodeBlock: Equatable, Sendable {
    public let rows: Range<Int>
    public let text: String
    /// The text without the line breaks Claude may have added to fit the width. It
    /// leaves no sign of having done so. Nil when no line is long enough for that.
    public var unwrapped: String?
}

/// The blocks Claude Code drew from Markdown code fences. It marks them only by an
/// indent and colours:
/// - Without a language, all of the text is in the colour of inline code.
/// - With a language, it uses the 16 basic colours, or none if it knows no word in
///   it. Prose has no colours apart from inline code and links.
///
/// Two blocks of the same kind with nothing between them look like one.
public func codeBlocks(in rows: [CellRow]) -> [CodeBlock] {
    let lines = lines(rows)
    let paragraphs = lines.indices.split { lines[$0].isBlank }.map { Paragraph(lines: Array(lines[$0]), range: $0) }
    var blocks: [CodeBlock] = []
    var index = 0
    while index < paragraphs.count {
        let first = index
        let kind = paragraphs[first].kind
        index += 1
        guard let kind else { continue }
        while index < paragraphs.count, !paragraphs[index].startsReply, paragraphs[index].kind == kind { index += 1 }
        // It may go on beyond the rows that are known.
        guard first > 0 || paragraphs[first].startsReply, index < paragraphs.count else { continue }
        blocks.append(block(lines[paragraphs[first].range.lowerBound..<paragraphs[index - 1].range.upperBound]))
    }
    return blocks
}

private let replyIndent = 2
/// Inline code in Claude's dark, light and light colour-blind themes.
private let inlineCode: Set<CellColor> = [.indexed(153), .indexed(63), .indexed(27)]
/// Links have them too, and so has inline code in Claude's 16-colour themes.
private let blues: Set<CellColor> = [.indexed(4), .indexed(12)]
private let syntax = Set((Array(1...6) + Array(9...14)).map(CellColor.indexed))

private struct Line {
    let rows: Range<Int>
    let cells: [Cell]

    var isBlank: Bool { cells.allSatisfy(\.isBlank) }
    var indent: Int { cells.firstIndex { !$0.isBlank } ?? cells.count }
    /// The column after the last character.
    var end: Int { (cells.lastIndex { !$0.isBlank && $0.width > 0 }).map { $0 + cells[$0].width } ?? 0 }
    var text: String { cells[..<end].dropFirst(replyIndent).filter { $0.width > 0 }.map(\.text).joined() }
}

private struct Paragraph {
    let lines: [Line]
    let range: Range<Int>

    var startsReply: Bool { lines[0].cells.first?.text == "⏺" }

    enum Kind { case untagged, tagged }

    /// Nil for anything that isn't code.
    var kind: Kind? {
        let written = lines.enumerated().flatMap { number, line in
            line.cells.enumerated().filter { !$1.isBlank && !(number == 0 && $0 == 0 && startsReply) }
        }
        guard written.map(\.offset).min() == replyIndent, !lines.contains(where: { $0.text.hasPrefix("⎿") }) else { return nil }
        let colors = Set(written.map(\.element.foreground))
        if colors.count == 1, !colors.isDisjoint(with: inlineCode) { return .untagged }
        guard colors.isSubset(of: syntax.union([.standard])) else { return nil }
        if colors.isSubset(of: blues.union([.standard])) {
            if readsLikeProse(lines.map(\.text)) { return nil }
            if colors == [.standard], written.contains(where: \.element.isStyled) { return nil }
        }
        return .tagged
    }
}

func readsLikeProse(_ lines: [String]) -> Bool {
    guard let first = lines.first?.drop(while: \.isWhitespace), let start = first.first,
        let word = first.split(separator: " ").first, let last = lines.last
    else { return false }
    if !start.isASCII || first.wholeMatch(of: /([-*>]|\d+[.)]) .*/) != nil { return true }
    if last.contains(/[\p{L}\d)"'’`][.:!?]$/) { return true }
    return start.isUppercase && word.allSatisfy { $0.isLetter || "'’,".contains($0) }
}

private func lines(_ rows: [CellRow]) -> [Line] {
    var lines: [Line] = []
    for (index, row) in rows.enumerated() {
        if row.isWrapped, let last = lines.popLast() {
            lines.append(Line(rows: last.rows.lowerBound..<index + 1, cells: last.cells + row.cells))
        } else {
            lines.append(Line(rows: index..<index + 1, cells: row.cells))
        }
    }
    return lines
}

private func block(_ lines: ArraySlice<Line>) -> CodeBlock {
    var text = ""
    var unwrapped = ""
    for (line, next) in zip(lines, Array(lines.dropFirst()) + [nil]) {
        text += line.text
        unwrapped += line.text
        guard let next else { break }
        text += "\n"
        unwrapped += wrapping(line, next) ?? "\n"
    }
    return CodeBlock(
        rows: lines.first!.rows.lowerBound..<lines.last!.rows.upperBound, text: text,
        unwrapped: unwrapped == text ? nil : unwrapped)
}

/// What Claude left out if it broke a line here to fit the width, or nil if the
/// next word would have fitted. It does not indent the rest of a broken line.
private func wrapping(_ line: Line, _ next: Line) -> String? {
    guard !line.isBlank, !next.isBlank, next.indent == replyIndent else { return nil }
    // Once the terminal has wrapped it, the width it was written for is unknown.
    let columns = line.rows.count == 1 ? line.cells.count : line.end
    let word = next.cells[replyIndent...].firstIndex(where: \.isBlank) ?? next.end
    guard line.end + 1 + word - replyIndent > columns else { return nil }
    let lastWord = line.end - (line.cells[..<line.end].lastIndex(where: \.isBlank).map { $0 + 1 } ?? 0)
    // A word longer than the whole width is broken where the row ends.
    return line.end == columns && lastWord + word - replyIndent > columns - replyIndent ? "" : " "
}
