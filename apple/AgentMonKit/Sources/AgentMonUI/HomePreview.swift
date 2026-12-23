import AgentMonCore
import SwiftUI

/// The last lines that say something. Agents draw their questions in a box, whose
/// sides and margin would only take up the little room there is.
func previewLines(_ rows: [String], count: Int) -> [String] {
    let lines = rows
        .map { String($0.trimmingCharacters(in: boxSides).reversed().drop(while: \.isWhitespace).reversed()) }
        .filter { $0.contains { $0.isLetter || $0.isNumber } }
        .suffix(count)
    let margin = lines.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
    return lines.map { String($0.dropFirst(margin)) }
}

private let boxSides = CharacterSet(charactersIn: "│┃|")

/// The session that has waited longest, answered without opening it.
struct HomePreview: View {
    let app: AppModel
    let workspace: Workspace
    let row: SessionRow

    var body: some View {
        VStack(spacing: 0) {
            Button { workspace.openSession(row.ref) } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        StatusDot(state: .blocked, size: 9)
                        Text(row.session.name).font(.system(size: 18, weight: .bold, design: .rounded)).lineLimit(1)
                        Spacer(minLength: 8)
                        TimelineView(.everyMinute) { time in
                            Text(statusText(.blocked, since: app.states.since(row.key), now: max(time.date, .now)))
                                .font(.system(size: 15))
                                .foregroundStyle(Palette.blocked)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 46)
                    if session != nil { text }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu { SessionActions(row: row) }
            .accessibilityLabel("\(row.session.name), \(SessionState.blocked.name), \(row.server.name)")
            .accessibilityValue(lines.joined(separator: "\n"))
            if let session { keys(session) }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.card)
        .clipShape(.rect(cornerRadius: 20))
    }

    /// Nil for an older agent, which doesn't say how wide its lines are.
    private var session: TerminalSession? {
        row.pane.size != nil && workspace.preview == row.ref ? workspace.session(for: row.ref) : nil
    }

    private var lines: [String] {
        guard let session, session.revision > 0 else { return [] }
        return TerminalHost.host(for: session).lastLines(6)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { Text($1).lineLimit(1) }
            if lines.isEmpty { Text(" ") }
        }
        .font(.system(size: 13, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(TerminalTheme.dark.background.color)
    }

    private func keys(_ session: TerminalSession) -> some View {
        HStack(spacing: 6) {
            ForEach(AnswerKey.allCases, id: \.self) { key in
                Button { session.answer(key) } label: {
                    Text(key.rawValue)
                        .font(.system(size: 16))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Palette.divider, in: .rect(cornerRadius: 13))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(key.spokenName)
            }
        }
        .padding(9)
        .disabled(session.phase != .live)
        .opacity(session.phase == .live ? 1 : 0.5)
    }
}

extension AnswerKey {
    fileprivate var spokenName: String {
        switch self {
        case .up: "Up"
        case .down: "Down"
        case .esc: "Escape"
        default: rawValue
        }
    }
}
