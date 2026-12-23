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
    /// Concealed, or on a background of its own, which could be the text's colour.
    /// Claude draws code on the terminal's background.
    let canBeHidden: Bool
    private let isWritten: Bool

    /// - Parameter text: Empty for a cell nothing was written to.
    /// - Parameter width: 0 for the second half of a wide character.
    public init(text: String, width: Int, foreground: CellColor, isStyled: Bool, canBeHidden: Bool) {
        self.text = text.isEmpty ? " " : text
        self.width = width
        self.foreground = foreground
        self.isStyled = isStyled
        self.canBeHidden = canBeHidden
        isWritten = !text.isEmpty
    }

    var isBlank: Bool { text == " " && width > 0 }
    var isEmpty: Bool { !isWritten && width > 0 }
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
///
/// - Parameter first: The number of the first row.
public func codeBlocks(in rows: [CellRow], from first: Int = 0) -> [CodeBlock] {
    let lines = lines(rows, from: first)
    guard let last = lines.lastIndex(where: { !$0.isBlank }) else { return [] }
    var blocks: [CodeBlock] = []
    // Replies, tool calls and what the user typed each begin in the first column.
    let starts = [0] + lines.indices.filter { lines[$0].isStart }
    for (start, end) in zip(starts, starts.dropFirst() + [lines.count]) where start < end {
        let part = lines[start..<end]
        if part[start].cells.first?.text == "❯" { continue }
        let longest = part.map(\.end).max() ?? 0
        // Rows from the middle of a block can't be told from its beginning.
        var isBeginningKnown = part[start].isStart
        var paragraphs = part.split(whereSeparator: \.isBlank).map(Paragraph.init)[...]
        while let paragraph = paragraphs.popFirst() {
            guard paragraph.indent == replyIndent else { continue }
            guard let kind = paragraph.kind else {
                isBeginningKnown = true
                continue
            }
            var code = paragraph.lines
            while let next = paragraphs.first, next.kind == kind, next.indent >= replyIndent {
                code = lines[code.startIndex..<next.lines.endIndex]
                paragraphs.removeFirst()
            }
            if isBeginningKnown, code.endIndex <= last { blocks.append(block(code, longest: longest)) }
        }
    }
    return blocks
}

private let replyIndent = 2
/// Lines shorter than this are taken as they are. Nearly all code has a line that is
/// the longest one around.
private let shortestWrapped = 40
/// Inline code in Claude's dark, light and light colour-blind themes.
private let inlineCode: Set<CellColor> = [.indexed(153), .indexed(63), .indexed(27)]
/// Links have them too, and so has inline code in Claude's 16-colour themes.
private let blues: Set<CellColor> = [.indexed(4), .indexed(12)]
private let syntax = Set((Array(1...6) + Array(9...14)).map(CellColor.indexed))

private struct Line {
    var rows: Range<Int>
    var cells: [Cell]

    var isBlank: Bool { cells.allSatisfy(\.isBlank) }
    var isStart: Bool { cells.first?.isBlank == false }
    var indent: Int { cells.firstIndex { !$0.isBlank } ?? cells.count }
    /// The column after the last character.
    var end: Int { (cells.lastIndex { !$0.isBlank && $0.width > 0 }).map { $0 + cells[$0].width } ?? 0 }
    var text: String { cells[..<end].dropFirst(replyIndent).filter { $0.width > 0 }.map(\.text).joined() }
}

private struct Paragraph {
    let lines: ArraySlice<Line>
    private let written: [(offset: Int, element: Cell)]

    init(lines: ArraySlice<Line>) {
        self.lines = lines
        written = lines.flatMap { line in
            line.cells.enumerated().filter { !$1.isBlank && !($0 == 0 && $1.text == "⏺") }
        }
    }

    var indent: Int { written.map(\.offset).min() ?? 0 }

    enum Kind { case untagged, tagged }

    /// Nil for anything that isn't code.
    var kind: Kind? {
        if written.contains(where: \.element.canBeHidden) || lines.contains(where: { $0.text.hasPrefix("⎿") }) { return nil }
        let colors = Set(written.map(\.element.foreground))
        if colors.count == 1, !colors.isDisjoint(with: inlineCode) { return .untagged }
        guard colors.isSubset(of: syntax.union([.standard])) else { return nil }
        if colors.isSubset(of: blues.union([.standard])) {
            let startsWithKeyword = written.first?.element.foreground != .standard
            if readsLikeProse(lines.map(\.text), startsWithKeyword: startsWithKeyword) { return nil }
            if colors == [.standard], written.contains(where: \.element.isStyled) { return nil }
        }
        return .tagged
    }
}

// Compiled on each use otherwise, which takes most of a search.
nonisolated(unsafe) private let listItem = /([-*>]|\d+[.)]) .*/
nonisolated(unsafe) private let sentenceEnd = /[\p{L}\d)"'’`][.:!?]$/
nonisolated(unsafe) private let codeSign = /[;{}=]|\w\(/

func readsLikeProse(_ lines: [String], startsWithKeyword: Bool) -> Bool {
    guard let first = lines.first?.drop(while: \.isWhitespace), let start = first.first,
        let word = first.split(separator: " ").first, let last = lines.last
    else { return false }
    if !start.isASCII || first.wholeMatch(of: listItem) != nil { return true }
    if last.contains(sentenceEnd) { return true }
    if startsWithKeyword || lines.contains(where: { $0.contains(codeSign) }) { return false }
    return start.isUppercase && word.allSatisfy { $0.isLetter || "'’,".contains($0) }
}

private func lines(_ rows: [CellRow], from first: Int) -> [Line] {
    var lines: [Line] = []
    for (index, row) in zip(first..., rows) {
        if row.isWrapped, let last = lines.indices.last {
            // Left empty because a wide character didn't fit.
            if row.cells.first?.width == 2, lines[last].cells.last?.isEmpty == true {
                lines[last].cells.removeLast()
            }
            lines[last].cells += row.cells
            lines[last].rows = lines[last].rows.lowerBound..<index + 1
        } else {
            lines.append(Line(rows: index..<index + 1, cells: row.cells))
        }
    }
    return lines
}

/// - Parameter longest: The end of the longest line around it.
private func block(_ lines: ArraySlice<Line>, longest: Int) -> CodeBlock {
    var text = ""
    var unwrapped = ""
    for (line, next) in zip(lines, Array(lines.dropFirst()) + [nil]) {
        text += line.text
        unwrapped += line.text
        guard let next else { break }
        text += "\n"
        unwrapped += wrapping(line, next, longest: longest) ?? "\n"
    }
    return CodeBlock(
        rows: lines.first!.rows.lowerBound..<lines.last!.rows.upperBound, text: text,
        unwrapped: unwrapped == text ? nil : unwrapped)
}

/// What Claude left out if it broke a line here to fit the width, or nil if the
/// next word would have fitted. It does not indent the rest of a broken line.
private func wrapping(_ line: Line, _ next: Line, longest: Int) -> String? {
    guard !line.isBlank, !next.isBlank, next.indent == replyIndent else { return nil }
    // The screen may have been another size when it was written: narrower, if no
    // line is any longer, or wider, if the terminal itself has wrapped this one.
    let columns = line.rows.count == 1 ? min(line.cells.count, max(longest, shortestWrapped)) : line.end
    let word = next.cells[replyIndent...].firstIndex(where: \.isBlank) ?? next.end
    guard line.end + 1 + word - replyIndent > columns else { return nil }
    let lastWord = line.end - (line.cells[..<line.end].lastIndex(where: \.isBlank).map { $0 + 1 } ?? 0)
    // A word longer than the whole width is broken where the row ends.
    return line.end > columns - next.cells[replyIndent].width && lastWord + word - replyIndent > columns - replyIndent ? "" : " "
}
