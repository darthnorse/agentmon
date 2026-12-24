import AgentMonCore
import SwiftUI

/// The question at the end of a screen: everything below the last line drawn right
/// across from the first column, where Claude starts its own, or from the words Codex starts with. Without
/// either, the last six lines.
struct Question: Equatable {
    private(set) var lines: [String] = []
    /// There is more of it than fits here.
    private(set) var isCut = false

    init(_ rows: [String]) {
        let rows = rows.map { String($0.trimmingCharacters(in: boxSides).reversed().drop(while: \.isWhitespace).reversed()) }
        guard let end = rows.lastIndex(where: hasWords) else { return }
        let start = rows[...end].lastIndex { isTopEdge($0) || $0.hasPrefix("  Would you like to ") }
        let text = rows[(start ?? 0)...end].filter(hasWords)
        lines = text.suffix(start == nil ? 6 : 14)
        isCut = text.count > lines.count
        let margin = lines.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        lines = lines.map { String($0.dropFirst(margin)) }
    }
}

private let boxSides = CharacterSet(charactersIn: "│┃|")
private func hasWords(_ row: String) -> Bool { row.contains { $0.isLetter || $0.isNumber } }
/// One further in is part of what is being asked about.
private func isTopEdge(_ row: String) -> Bool {
    row.count > 10 && row.allSatisfy { "─━╭╮┌┐┏┓".contains($0) }
}

/// The session that has waited longest, answered without opening it.
struct HomePreview: View {
    let app: AppModel
    let workspace: Workspace
    let row: SessionRow
    var armedAfter = Duration.seconds(1)
    /// Another session or question can take this place just as a key is pressed.
    @State private var isArmed = false
    @ScaledMetric private var scale = 1.0

    var body: some View {
        let item = session?.conversation?.waiting.first.flatMap { $0.request?.isAnsweredAtOnce == true ? $0 : nil }
        let summary = item == nil ? session?.conversation.flatMap { glance($0.items) } : nil
        VStack(spacing: 0) {
            Button { workspace.openSession(row.ref) } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        StatusDot(state: .blocked, size: 9)
                        Text(row.session.name).textSize(18, weight: .bold, design: .rounded).lineLimit(1)
                        Spacer(minLength: 8)
                        StatusText(state: .blocked, since: app.states.since(row.key), size: 15)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 46)
                    switch session {
                    case .terminal: text
                    case .conversation(let session):
                        if item == nil { GlanceText(text: summary, phase: session.phase).lineLimit(6) }
                    case nil: EmptyView()
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .contextMenu { SessionActions(row: row) }
            .accessibilityLabel(sessionLabel(row.session.name, .blocked, host: row.server.name))
            .accessibilityValue(session?.terminal == nil ? summary ?? "" : question.lines.joined(separator: "\n"))
            switch session {
            case .terminal(let session): keys(session)
            case .conversation(let session):
                if let item, let request = item.request {
                    RequestCard(
                        session: session, id: item.id, request: request,
                        look: TextLook(size: app.settings.conversationFontSize * scale), armedAfter: armedAfter,
                        isOnHome: true
                    )
                    .id(item.id)
                    // Two conversations can use the same id for a request.
                    .id(ObjectIdentifier(session))
                    .padding(9)
                    .overlay { PaneCondition(phase: session.phase, onClose: nil) }
                    if let refusal = session.refusal, refusal.id == item.id {
                        MessageNote(text: refusal.reason).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            case nil: EmptyView()
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.card)
        .clipShape(.rect(cornerRadius: 20))
        .task(id: isDrawn ? row.ref : nil) {
            isArmed = false
            guard isDrawn else { return }
            try? await Task.sleep(for: armedAfter)
            isArmed = !Task.isCancelled
        }
    }

    /// Nil for an older agent, which doesn't say how wide its lines are.
    private var session: OpenSession? {
        row.pane.size != nil && workspace.preview == row.ref ? workspace.session(for: row.ref) : nil
    }

    private var isDrawn: Bool { session?.terminal?.isDrawn == true }

    private var question: Question {
        guard let session = session?.terminal, session.revision > 0 else { return Question([]) }
        return TerminalHost.host(for: session).question
    }

    private var text: some View {
        let question = question
        return VStack(alignment: .leading, spacing: 3) {
            if question.isCut { Text("⋯ more above").foregroundStyle(Palette.secondaryText) }
            ForEach(Array(question.lines.enumerated()), id: \.offset) { Text($1).lineLimit(4) }
            if question.lines.isEmpty { Text(" ") }
        }
        .textSize(13, design: .monospaced)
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
                        .textSize(16)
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
        .limitsTextSize()
        .padding(9)
        .disabled(!isDrawn || !isArmed)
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
