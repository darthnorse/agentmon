import AgentMonCore
import SwiftTerm

extension CellRow {
    init(_ row: TerminalContentRowSnapshot) {
        self.init(
            cells: row.cells.map { cell in
                let color: CellColor =
                    switch cell.attribute.fg {
                    case .ansi256(let code): .indexed(code)
                    case .trueColor: .rgb
                    default: .standard
                    }
                return Cell(
                    text: cell.isBlank ? "" : cell.text, width: cell.width, foreground: color,
                    isStyled: !cell.attribute.style.isEmpty)
            },
            isWrapped: row.isWrapped)
    }
}
