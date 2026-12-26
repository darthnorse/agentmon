import AgentMonCore
import Foundation
import Markdown
import cmark_gfm
import cmark_gfm_extensions

/// A part of an agent's text that is drawn in its own way.
enum Block: Equatable {
    case text(AttributedString)
    case code(language: String?, String)
    /// The first row is the head.
    case table([[AttributedString]], copied: String)
    /// Its Markdown, as agents also quote what is meant to be copied.
    case quote(String)
}

/// How a line of a text stands on the page.
struct Line: Hashable {
    enum Gap { case none, item, paragraph }

    /// 1 is the largest, and 0 is no heading.
    var heading = 0
    var indent = 0
    /// It starts with a bullet or a number, left of its indent, and a tab.
    var hasMarker = false
    var isQuote = false
    /// The room above it.
    var gap = Gap.none
}

enum LineKey: AttributedStringKey {
    typealias Value = Line
    static let name = "AgentMonLine"
}

/// While it is being written, its last table shows whole rows, and does so from its
/// first line on.
/// - Parameter isQuoted: It is a quote's own text. A quote in that is part of the text, as
///   SwiftUI takes much longer for every box around another.
func blocks(_ markdown: String, isBeingWritten: Bool = false, isQuoted: Bool = false) -> [Block] {
    var writer = Writer(source: markdown, isQuoted: isQuoted)
    guard var document = parse(markdown) else {
        writer.write(markdown)
        writer.endText()
        return writer.blocks
    }
    if isBeingWritten, document.childCount > 0, document.child(at: document.childCount - 1) is Paragraph,
        let finished = finishingTable(markdown).flatMap(parse)
    {
        document = finished
    }
    for child in document.children { writer.add(child) }
    writer.endText()
    if isBeingWritten, markdown.last?.isNewline == false, case .table(let rows, let copied) = writer.blocks.last, rows.count > 1 {
        writer.blocks[writer.blocks.count - 1] = .table(rows.dropLast(), copied: copied)
    }
    return writer.blocks
}

/// Nil if it nests so deeply that swift-markdown, which calls itself for every level,
/// could need more stack than an iPhone's main thread has. It would for some hundreds.
private func parse(_ markdown: String) -> Document? {
    if isDeeper(than: 50, markdown) { return nil }
    // Quotes and dashes have to survive being copied into a shell.
    return Document(parsing: markdown, options: .disableSmartOpts)
}

/// Asks cmark for the same tree as swift-markdown does.
private func isDeeper(than limit: Int, _ markdown: String) -> Bool {
    cmark_gfm_core_extensions_ensure_registered()
    let parser = cmark_parser_new(CMARK_OPT_TABLE_SPANS)
    defer { cmark_parser_free(parser) }
    for name in ["table", "strikethrough", "tasklist"] {
        cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension(name))
    }
    cmark_parser_feed(parser, markdown, markdown.utf8.count)
    let root = cmark_parser_finish(parser)
    defer { cmark_node_free(root) }

    var node = root
    var depth = 0
    while let current = node {
        if let child = cmark_node_first_child(current) {
            depth += 1
            if depth > limit { return true }
            node = child
            continue
        }
        var last = current
        while cmark_node_next(last) == nil, let parent = cmark_node_parent(last) {
            last = parent
            depth -= 1
        }
        node = cmark_node_next(last)
    }
    return false
}

/// A table is one only from its second line on. Nil if the last line doesn't begin one.
private func finishingTable(_ markdown: String) -> String? {
    var lines = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    while lines.last?.isBlank == true { lines.removeLast() }
    if lines.count > 1, lines.last!.allSatisfy("|:- ".contains), lines[lines.count - 2].startsRow { lines.removeLast() }
    guard let head = lines.last, head.startsRow else { return nil }

    var bars = 0
    var isEscaped = false
    for character in head.trimmingCharacters(in: .whitespaces) {
        if character == "|", !isEscaped { bars += 1 }
        isEscaped = character == "\\" && !isEscaped
    }
    let isClosed = head.last { !$0.isWhitespace } == "|"
    let columns = isClosed ? bars - 1 : bars
    return lines.joined(separator: "\n") + "\n|" + String(repeating: "-|", count: columns)
}

extension Substring {
    fileprivate var isBlank: Bool { allSatisfy(\.isWhitespace) }
    fileprivate var startsRow: Bool {
        let row = drop { $0 == " " }
        return row.first == "|" && row.contains { !"|:- ".contains($0) }
    }
}

extension String {
    var withoutLastNewline: String { last?.isNewline == true ? String(dropLast()) : self }
}

private struct Writer {
    /// Every cell is measured, which takes a while.
    private static let mostCells = 5000

    var source = ""
    var isQuoted = false
    var blocks: [Block] = []
    private var text = AttributedString()
    /// Words that look alike, not yet in the text: every change to that takes a while.
    private var words = ""
    private var look = Look()
    private var line = Line()
    private var isAfterMarker = false
    private lazy var sourceLines = source.split(omittingEmptySubsequences: false) { ["\n", "\r", "\r\n"].contains($0) }

    mutating func add(_ block: any Markup) {
        switch block {
        case let paragraph as Paragraph:
            begin(.paragraph)
            write(paragraph)
        case let heading as Heading:
            line.heading = heading.level
            begin(.paragraph)
            write(heading)
            line.heading = 0
        case let list as UnorderedList:
            for item in list.listItems { add(item, marker: "•") }
        case let list as OrderedList:
            for (index, item) in list.listItems.enumerated() { add(item, marker: "\(list.startIndex + UInt(index)).") }
        case let quote as BlockQuote where !isQuoted:
            endText()
            let markdown = inside(quote)
            if !markdown.isEmpty { blocks.append(.quote(markdown)) }
        case let quote as BlockQuote:
            let outside = line
            line.isQuote = true
            line.indent += 1
            for child in quote.children { add(child) }
            line = outside
        case let code as Markdown.CodeBlock:
            endText()
            blocks.append(
                .code(language: code.language?.split(separator: " ").first.map(String.init), code.code.withoutLastNewline))
        case let table as Table:
            endText()
            guard table.maxColumnCount * (table.body.childCount + 1) <= Self.mostCells else {
                blocks.append(.code(language: nil, lines(of: table)))
                return
            }
            let rows = [Array(table.head.cells)] + table.body.rows.map { Array($0.cells) }
            blocks.append(.table(rows.map { $0.map(inline) }, copied: lines(of: table)))
        case let html as HTMLBlock:
            begin(.paragraph)
            write(html.rawHTML.trimmingCharacters(in: .newlines))
        case is ThematicBreak:
            begin(.paragraph)
            write("———")
        default:
            for child in block.children { add(child) }
        }
    }

    /// As they were written: `format()` would fill up the rows. Counted from the last one,
    /// as the range of a table begins with a text right above it.
    private mutating func lines(of table: Table) -> String {
        guard let end = table.range?.upperBound.line else { return "" }
        return sourceLines.prefix(end).dropFirst(end - table.body.childCount - 2)
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
    }

    private mutating func inside(_ quote: BlockQuote) -> String {
        guard let range = quote.range else { return "" }
        var lines = sourceLines.prefix(range.upperBound.line).dropFirst(range.lowerBound.line - 1).map(String.init)
        // A list's marker can stand before it.
        lines[0] = String(decoding: lines[0].utf8.dropFirst(range.lowerBound.column - 1), as: UTF8.self)
        return lines.map { line in
            let line = line.drop { $0 == " " }
            guard line.first == ">" else { return line }
            let text = line.dropFirst()
            return text.first == " " ? text.dropFirst() : text
        }.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    mutating func endText() {
        isAfterMarker = false
        let text = takeText()
        if !text.runs.isEmpty { blocks.append(.text(text)) }
    }

    private mutating func takeText() -> AttributedString {
        flush()
        defer { text = AttributedString() }
        return text
    }

    private mutating func add(_ item: ListItem, marker: String) {
        let outside = line
        line.indent += 1
        begin(.item)
        line.hasMarker = true
        let mark =
            switch item.checkbox {
            case .checked: "☑"
            case .unchecked: "☐"
            case nil: marker
            }
        write(mark + "\t")
        isAfterMarker = true
        for child in item.children { add(child) }
        isAfterMarker = false
        line = outside
    }

    /// Goes to a new line, unless this one has only its marker yet.
    private mutating func begin(_ gap: Line.Gap) {
        if isAfterMarker {
            isAfterMarker = false
            return
        }
        line.hasMarker = false
        let isFirst = words.isEmpty
        line.gap = isFirst ? .none : gap
        if !isFirst { words += "\n" }
    }

    private func inline(_ cell: Table.Cell) -> AttributedString {
        var writer = Writer()
        writer.write(cell)
        return writer.takeText()
    }

    private mutating func write(
        _ parent: any Markup, _ intent: InlinePresentationIntent = [], link: URL? = nil
    ) {
        for child in parent.children {
            switch child {
            case let text as Text: write(text.string, intent, link)
            case let code as InlineCode: write(code.code, intent.union(.code), link)
            case let html as InlineHTML: write(html.rawHTML, intent, link)
            case is SoftBreak, is LineBreak: begin(.none)
            case is Strong: write(child, intent.union(.stronglyEmphasized), link: link)
            case is Emphasis: write(child, intent.union(.emphasized), link: link)
            case is Strikethrough: write(child, intent.union(.strikethrough), link: link)
            case let link as Link: write(link, intent, link: link.destination.flatMap(webLink))
            case let image as Image:
                let source = link ?? image.source.flatMap(webLink)
                if image.childCount == 0 { write(image.source ?? "", intent, source) }
                write(image, intent, link: source)
            default: write(child, intent, link: link)
            }
        }
    }

    mutating func write(_ more: String, _ intent: InlinePresentationIntent = [], _ link: URL? = nil) {
        guard !more.isEmpty else { return }
        let next = Look(line: line, intent: intent, link: link)
        if next != look {
            flush()
            look = next
        }
        words += more
    }

    private mutating func flush() {
        guard !words.isEmpty else { return }
        // Not before the text is parsed, as that turns `&#8238;` into such a character.
        text.append(AttributedString(words.unhidden(inProse: true), attributes: look.attributes))
        words = ""
    }
}

private struct Look: Equatable {
    var line = Line()
    var intent: InlinePresentationIntent = []
    var link: URL?

    var attributes: AttributeContainer {
        var attributes = AttributeContainer()
        attributes[LineKey.self] = line
        if !intent.isEmpty { attributes.inlinePresentationIntent = intent }
        attributes.link = link
        return attributes
    }
}
