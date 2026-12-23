import AgentMonCore
import SwiftTerm
import SwiftUI

extension CellRow {
    init(_ row: TerminalContentRowSnapshot) {
        self.init(
            cells: row.cells.map { cell in
                Cell(
                    text: cell.isBlank ? "" : cell.text, width: cell.width, foreground: CellColor(cell.attribute.fg),
                    isStyled: !cell.attribute.style.isEmpty,
                    canBeHidden: cell.attribute.style.contains(.invisible)
                        || CellColor(cell.attribute.bg) != .standard)
            },
            isWrapped: row.isWrapped)
    }
}

extension CellColor {
    fileprivate init(_ color: Attribute.Color) {
        self =
            switch color {
            case .ansi256(let code): .indexed(code)
            case .trueColor: .rgb
            case .defaultColor, .defaultInvertedColor: .standard
            }
    }
}

private let buttonTouchLength: CGFloat = 44

/// Where each button starts. It ends with its block's first line, or further down if
/// something is in the way, unless the block has ended by then.
func buttonTops(_ code: [TerminalHost.Code], height: CGFloat, from top: CGFloat, to bottom: CGFloat) -> [Int: CGFloat] {
    var free = top
    var tops: [Int: CGFloat] = [:]
    for code in code {
        let place = max(code.first - height, free)
        guard code.last > place + height / 2, place + height <= bottom + 1 else { continue }
        tops[code.id] = place
        free = place + buttonTouchLength
    }
    return tops
}

/// A copy button at the right of each code block's first line.
struct CodeBlockButtons: View {
    private static let size = CGSize(width: 30, height: 26)

    let host: TerminalHost
    /// Kept free for another button.
    let topMargin: CGFloat
    @State private var copied: Int?
    @State private var copies = 0

    var body: some View {
        GeometryReader { space in
            let tops = buttonTops(host.code, height: Self.size.height, from: topMargin, to: space.size.height)
            ForEach(host.code) { code in
                if let top = tops[code.id] {
                    button(code)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .offset(y: top - (buttonTouchLength - Self.size.height) / 2)
                }
            }
        }
        .sensoryFeedback(.success, trigger: copies)
        .task(id: copies) {
            if (try? await Task.sleep(for: .seconds(1.5))) != nil { copied = nil }
        }
    }

    @ViewBuilder private func button(_ code: TerminalHost.Code) -> some View {
        if let unwrapped = code.block.unwrapped {
            Menu {
                Button("Copy with wrapped lines joined") { copy(unwrapped, code) }
                Button("Copy as shown") { copy(code.block.text, code) }
            } label: {
                label(code)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        } else {
            Button { copy(code.block.text, code) } label: { label(code) }
                .buttonStyle(.plain)
        }
    }

    private func label(_ code: TerminalHost.Code) -> some View {
        Group {
            if copied == code.id {
                Label("Copied", systemImage: "checkmark").padding(.horizontal, 8)
            } else {
                Image(systemName: "square.on.square").frame(width: Self.size.width)
            }
        }
        .textSize(13, weight: .medium)
        .limitsTextSize()
        .foregroundStyle(Palette.text)
        .frame(height: Self.size.height)
        .raised(in: .rect(cornerRadius: 6), fill: Palette.codeButton, border: Palette.codeButtonBorder)
        .frame(minWidth: buttonTouchLength, minHeight: buttonTouchLength, alignment: .trailing)
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel(copied == code.id ? "Copied" : "Copy code block")
        .accessibilityAddTraits(.isButton)
    }

    private func copy(_ text: String, _ code: TerminalHost.Code) {
        Clipboard.copy(text)
        copied = code.id
        copies += 1
    }
}
