import Foundation
import Markdown

/// A part of an agent's text that is drawn in its own way.
enum Block: Equatable {
    case text(AttributedString)
    case code(language: String?, String)
    /// The first row is the head.
    case table([[AttributedString]])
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

func blocks(_ markdown: String) -> [Block] {
    var writer = Writer()
    if isNestedTooDeeply(markdown) {
        writer.write(markdown)
        writer.endText()
        return writer.blocks
    }
    var document = parse(markdown)
    if document.childCount > 0, document.child(at: document.childCount - 1) is Paragraph,
        let finished = finishingTable(markdown)
    {
        document = parse(finished)
    }
    for child in document.children { writer.add(child) }
    writer.endText()
    return writer.blocks
}

private func parse(_ markdown: String) -> Document {
    // Quotes and dashes have to survive being copied into a shell.
    Document(parsing: markdown, options: .disableSmartOpts)
}

/// swift-markdown calls itself for every level, and an iPhone's main thread has room
/// for a few hundred. cmark itself stops at a hundred lists. This counts what could
/// be levels, in a line for quotes and in a paragraph for the rest.
private func isNestedTooDeeply(_ markdown: String) -> Bool {
    let limit = 50
    let bytes = Array(markdown.utf8)
    var quotes = 0, opened = 0, closed = 0
    var isMargin = true
    var at = 0
    while at < bytes.count {
        let mark = bytes[at]
        var end = at + 1
        while end < bytes.count, bytes[end] == mark, mark.isEmphasis { end += 1 }
        let before = at == 0 ? UInt8(ascii: " ") : bytes[at - 1]
        let after = end == bytes.count ? UInt8(ascii: " ") : bytes[end]

        switch mark {
        case UInt8(ascii: "\n"):
            if isMargin { (opened, closed) = (0, 0) }
            (quotes, isMargin) = (0, true)
        case UInt8(ascii: ">") where isMargin:
            quotes += 1
        case UInt8(ascii: "!") where after == UInt8(ascii: "["):
            opened += 1
        case UInt8(ascii: "]"):
            closed += 1
        case _ where mark.isEmphasis:
            if !after.isSpace, before.isSpace || before.isPunctuation && !after.isPunctuation { opened += end - at }
            if !before.isSpace, after.isSpace || after.isPunctuation && !before.isPunctuation { closed += end - at }
        default: break
        }
        if quotes > limit || min(opened, closed) > limit { return true }
        if !mark.isSpace, !mark.isPunctuation || mark.isEmphasis { isMargin = false }
        at = end
    }
    return false
}

extension UInt8 {
    fileprivate var isSpace: Bool { self == 0x20 || (0x09...0x0D).contains(self) }
    fileprivate var isEmphasis: Bool { self == UInt8(ascii: "*") || self == UInt8(ascii: "_") || self == UInt8(ascii: "~") }
    fileprivate var isPunctuation: Bool {
        (0x21...0x2F).contains(self) || (0x3A...0x40).contains(self) || (0x5B...0x60).contains(self)
            || (0x7B...0x7E).contains(self)
    }
}

/// A table is one only from its second line on. Nil if the last line doesn't begin one.
private func finishingTable(_ markdown: String) -> String? {
    var lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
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

private struct Writer {
    var blocks: [Block] = []
    private var text = AttributedString()
    /// Words that look alike, not yet in the text: every change to that takes a while.
    private var words = ""
    private var look = Look()
    private var line = Line()
    private var isAfterMarker = false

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
        case let quote as BlockQuote:
            let outside = line
            line.isQuote = true
            line.indent += 1
            for child in quote.children { add(child) }
            line = outside
        case let code as CodeBlock:
            endText()
            let text = code.code.hasSuffix("\n") ? String(code.code.dropLast()) : code.code
            blocks.append(.code(language: code.language?.split(separator: " ").first.map(String.init), text))
        case let table as Table:
            endText()
            let rows = [Array(table.head.cells)] + table.body.rows.map { Array($0.cells) }
            blocks.append(.table(rows.map { $0.map(inline) }))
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

    mutating func endText() {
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
        text.append(AttributedString(words, attributes: look.attributes))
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
