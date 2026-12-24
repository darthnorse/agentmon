import AgentMonCore
import SwiftUI

/// What a conversation is about now, for places too small for its messages: the request
/// that has waited longest, or else the last message. Nil without any.
func glance(_ items: [Item]) -> String? {
    if let request = items.first(where: \.isWaiting)?.request { return words(request) }
    guard let last = items.last(where: { [.user, .text, .notice].contains($0.kind) && !$0.text.isEmpty }) else { return nil }
    let text = shortened(last.text)
    return switch last.kind {
    case .user: "You: " + text
    case .text: withoutMarkdown(text)
    default: text
    }
}

private func words(_ request: Item.Request) -> String {
    if request.ask == .command, let command = request.command { return "Wants to run: " + shortened(command).unhidden() }
    let details = request.ask == .question ? request.questions.map(\.text) : request.changes.map { $0.path.unhidden() }
    return shortened(([request.title] + details).filter { !$0.isEmpty }.joined(separator: "\n")).unhidden(inProse: true)
}

/// More than there is room for, and little to read again with every word that arrives.
private func shortened(_ text: String) -> String {
    let start = text.prefix(500)
    return start.endIndex < text.endIndex ? start + "…" : text
}

private func withoutMarkdown(_ text: String) -> String {
    blocks(text).map { block in
        switch block {
        case .text(let text): String(text.characters)
        case .code(_, let code): code.unhidden(inProse: true)
        case .table(let rows): rows.map { $0.map { String($0.characters) }.joined(separator: "  ") }.joined(separator: "\n")
        }
    }.joined(separator: "\n")
}

struct GlanceText: View {
    let session: ConversationSession

    var body: some View {
        Text(glance(session.items) ?? " ")
            .textSize(14)
            .foregroundStyle(Palette.secondaryText)
            .lineLimit(6)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
            .overlay { PaneCondition(phase: session.phase, onClose: nil) }
    }
}
