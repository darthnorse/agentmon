#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// A table inside a text, so that a selection can go over both. Its columns are as wide
/// as their widest cell, and the widest of them give way when there is less room.
final class TextTable: NSTextTable {
    /// Only by the older text layout, which the app uses for them on a Mac.
    static var isDrawn: Bool {
        #if os(macOS)
            true
        #else
            false
        #endif
    }

    private var widths: [CGFloat] = []
    /// They keep their table.
    private let cells = NSHashTable<NSTextTableBlock>.weakObjects()
    private var room: CGFloat?

    convenience init(widths: [CGFloat]) {
        self.init()
        self.widths = widths
        numberOfColumns = widths.count
        layoutAlgorithm = .fixed
    }

    func cell(row: Int, column: Int) -> NSTextTableBlock {
        let cell = NSTextTableBlock(table: self, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        cells.add(cell)
        return cell
    }

    private func fitted(to width: CGFloat) -> [CGFloat] {
        var left = width - TextLook.columnGap * CGFloat(widths.count - 1)
        var result = widths
        for (index, column) in widths.indices.sorted(by: { widths[$0] < widths[$1] }).enumerated() {
            result[column] = max(1, min(widths[column], left / CGFloat(widths.count - index)))
            left -= result[column]
        }
        return result
    }

    #if os(macOS)
        override func rect(
            for block: NSTextTableBlock, layoutAt point: CGPoint, in rect: CGRect, textContainer: NSTextContainer,
            characterRange: NSRange
        ) -> CGRect {
            if room != textContainer.size.width {
                room = textContainer.size.width
                let widths = fitted(to: textContainer.size.width)
                for cell in cells.allObjects { cell.setContentWidth(widths[cell.startingColumn], type: .absolute) }
            }
            return super.rect(for: block, layoutAt: point, in: rect, textContainer: textContainer, characterRange: characterRange)
        }
    #endif
}

extension Block {
    var isInText: Bool {
        switch self {
        case .text: true
        case .table(let rows): TextTable.isDrawn && rows.count * rows[0].count <= TableView.mostCells
        case .code, .quote: false
        }
    }
}

extension [Block] {
    /// What a selection can go over, or another block alone.
    var parts: [[Block]] {
        reduce(into: []) { parts, block in
            if block.isInText, parts.last?.last?.isInText == true {
                parts[parts.count - 1].append(block)
            } else {
                parts.append([block])
            }
        }
    }
}

extension TextLook {
    /// Texts and tables as one text.
    func joined(_ blocks: [Block]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            switch block {
            case .text(let words):
                result.append(text(words))
                result.append(NSAttributedString(string: "\n", attributes: result.attributes(at: result.length - 1, effectiveRange: nil)))
            case .table(let rows): result.append(textTable(rows, isFirst: index == 0, isLast: index == blocks.count - 1))
            case .code, .quote: break
            }
        }
        result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
        return result
    }

    private func textTable(_ rows: [[AttributedString]], isFirst: Bool, isLast: Bool) -> NSAttributedString {
        let cells = rows.enumerated().map { row, cells in cells.map { text($0, isBold: row == 0) } }
        let widths = rows[0].indices.map { column in
            min(cells.map { $0[column].size().width.rounded(.up) + 1 }.max()!, size * 22)
        }
        let table = TextTable(widths: widths)
        let gap = (size * 0.7).rounded()

        let result = NSMutableAttributedString()
        for (row, cells) in cells.enumerated() {
            for (column, cell) in cells.enumerated() {
                let block = table.cell(row: row, column: column)
                if column < widths.count - 1 { block.setWidth(Self.columnGap, type: .absolute, for: .padding, rectEdge: .maxXEdge) }
                block.setWidth(3.5, type: .absolute, for: .padding, rectEdge: .minYEdge)
                block.setWidth(3.5, type: .absolute, for: .padding, rectEdge: .maxYEdge)
                if row == 0 {
                    if !isFirst { block.setWidth(gap, type: .absolute, for: .margin, rectEdge: .minYEdge) }
                    block.setWidth(1, type: .absolute, for: .border, rectEdge: .maxYEdge)
                    block.setBorderColor(PlatformColor(Palette.divider), rectEdge: .maxYEdge)
                }
                if row == rows.count - 1, !isLast { block.setWidth(gap, type: .absolute, for: .margin, rectEdge: .maxYEdge) }

                let style = NSMutableParagraphStyle()
                style.lineSpacing = (size * 0.2).rounded()
                style.textBlocks = [block]
                let text = NSMutableAttributedString(attributedString: cell)
                text.append(plain("\n"))
                text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
                result.append(text)
            }
        }
        return result
    }
}

extension NSAttributedString {
    /// Each cell is a paragraph, but a row is to be pasted as one line.
    var withTabsInTables: String {
        let result = NSMutableString(string: string)
        enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: length)) { style, range, _ in
            guard let cell = (style as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock,
                cell.startingColumn < cell.table.numberOfColumns - 1
            else { return }
            result.replaceOccurrences(of: "\n", with: "\t", range: range)
        }
        return result as String
    }
}
