import AgentMonCore
import SwiftUI

/// What the agent waits for: an approval, answers, or a decision about its plan.
struct RequestCard: View {
    private static let mostHeight: CGFloat = 240

    let session: ConversationSession
    let id: Item.ID
    let request: Item.Request
    let look: TextLook
    var armedAfter = Duration.seconds(0.5)
    /// The requests that waited when the buttons began to work. Once one of them is
    /// answered, the card of another can move under the finger that pressed.
    @State private var armed: [Item.ID]?

    private var waiting: [Item.ID] { session.waiting.map(\.id) }
    private var takesAnswer: Bool { session.phase == .live && !session.answering.contains(id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let warning = request.warning { WarningText(program: program, text: warning, look: look) }
            Text(request.title)
                .font(.system(size: look.size, weight: .semibold))
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            if let text = request.text {
                if request.ask == .plan {
                    BlocksView(text: text, look: look).equatable()
                } else {
                    QuietText(text: text, look: look)
                }
            }
            if request.command != nil || !request.changes.isEmpty { subject }
            Group {
                ForEach(Array(request.questions.enumerated()), id: \.offset) { question($1, at: $0) }
                if !request.choices.isEmpty { choices }
                if hasSend {
                    Button("Send", action: send)
                        .buttonStyle(CardButtonStyle(isLight: true))
                        .disabled(!canSend)
                        .opacity(canSend ? 1 : 0.5)
                }
            }
            .disabled(!takesAnswer || armed != waiting)
            .opacity(takesAnswer ? 1 : 0.5)
            if request.ask == .question {
                Text(canPick ? "Or write your own answer in the message box." : "Write your answer in the message box.")
                    .font(.system(size: look.size - 2))
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.raised, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.blocked, lineWidth: 1.5) }
        .accessibilityElement(children: .contain)
        .task(id: waiting) {
            armed = nil
            try? await Task.sleep(for: armedAfter)
            if !Task.isCancelled { armed = waiting }
        }
    }

    private var program: String { session.state.flatMap { Provider(rawValue: $0.agent) }?.name ?? "The agent" }

    /// The command, or the files and their changed lines.
    private var subject: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let command = request.command { SelectableText(text: look.command(command)) }
                ForEach(request.changes, id: \.self) { change in
                    SelectableText(text: TextLook(size: look.size - 1).plain(change.path, Palette.secondaryText))
                    if !change.diff.isEmpty {
                        CodeBox(text: look.diff(change.diff.withoutLastNewline), copied: change.diff)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Self.mostHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var choices: some View {
        let buttons = ForEach(Array(request.choices.enumerated()), id: \.offset) { index, choice in
            Button { session.answer(id, choice: choice.id, answers: nil) } label: {
                CardLabel(title: choice.label, detail: choice.detail, alignment: .center)
            }
            .buttonStyle(CardButtonStyle(isLight: index == 0 && request.warning == nil))
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }.fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) { buttons }
        }
    }

    // MARK: Questions

    /// The host takes no answer that leaves a question open, so if one has no options
    /// they can only be answered with a message.
    private var canPick: Bool { request.questions.allSatisfy { !$0.options.isEmpty } }

    /// One press is the whole answer.
    private var answersAtOnce: Bool { request.questions.count == 1 && !request.questions[0].several }

    var hasSend: Bool { request.ask == .question && canPick && !answersAtOnce }

    var picked: [[String]] { session.picked[id] ?? request.questions.map { _ in [] } }

    var canSend: Bool { picked.allSatisfy { !$0.isEmpty } }

    func send() { session.answer(id, choice: nil, answers: picked) }

    func pick(_ option: String, at index: Int) {
        if answersAtOnce { return session.answer(id, choice: nil, answers: [[option]]) }
        var picked = picked
        let question = request.questions[index], before = picked[index]
        picked[index] =
            question.several
            ? question.options.map(\.label).filter { before.contains($0) != ($0 == option) }
            : [option]
        session.picked[id] = picked
    }

    private func question(_ question: Item.Question, at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SelectableText(text: look.plain(question.text))
            ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                if canPick {
                    self.option(option, isPicked: picked[index].contains(option.label), at: index)
                } else {
                    QuietText(text: [option.label, option.detail].filter { !$0.isEmpty }.joined(separator: ": "), look: look)
                }
            }
        }
    }

    private func option(_ option: Item.Option, isPicked: Bool, at index: Int) -> some View {
        Button { pick(option.label, at: index) } label: {
            HStack(spacing: 10) {
                if hasSend {
                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                }
                CardLabel(title: option.label, detail: option.detail)
            }
        }
        .buttonStyle(CardButtonStyle(isLeading: true))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// The program's own words that something is dangerous.
private struct WarningText: View {
    let program: String
    let text: String
    let look: TextLook

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("\(program) warns: this may be dangerous", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: look.size, weight: .semibold))
                .foregroundStyle(Palette.blocked)
            SelectableText(text: look.plain(text))
        }
    }
}

private struct CardLabel: View {
    let title, detail: String
    var alignment = HorizontalAlignment.leading

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title).fontWeight(.medium)
            if !detail.isEmpty { Text(detail).font(.footnote).opacity(0.75) }
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
    }
}

private struct CardButtonStyle: ButtonStyle {
    var isLight = false
    var isLeading = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout)
            .foregroundStyle(isLight ? Palette.background : Palette.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: isLeading ? nil : .infinity, alignment: isLeading ? .leading : .center)
            .background(isLight ? Palette.text : Palette.selected, in: .rect(cornerRadius: 13))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(.rect(cornerRadius: 13))
    }
}
