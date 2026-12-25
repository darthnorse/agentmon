import AgentMonCore
import SwiftUI

/// What the agent waits for: an approval, answers, or a decision about its plan.
struct RequestCard: View {
    let session: ConversationSession
    let id: Item.ID
    let request: Item.Request
    let look: TextLook
    var armedAfter = Duration.seconds(0.5)
    /// On the home list, and not in the session's window with its message box.
    var isOnHome = false
    @Environment(InputRouter.self) private var router
    /// The requests that waited when the buttons began to work. Once one of them is
    /// answered, the card of another can move under the finger that pressed.
    @State private var armed: [Item.ID]?
    @State private var showsChoices = false

    private var waiting: [Item.ID] { session.waiting.map(\.id) }
    private var takesAnswer: Bool { session.phase == .live && !session.answering.contains(id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.title.unhidden(inProse: true))
                .font(.system(size: look.size, weight: .semibold))
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            if let text = request.shown.text {
                if request.ask == .plan {
                    BlocksView(text: text, look: look).equatable()
                } else {
                    QuietText(text: text.unhidden(inProse: true), look: look)
                }
            }
            if request.command != nil || !request.changes.isEmpty { Subject(request: request, look: look).equatable() }
            if request.isTooLong {
                QuietText(text: "This is too long to show here in full, so it can’t be allowed here.", look: look)
            }
            if let warning = request.warning {
                WarningText(program: program, text: warning.unhidden(inProse: true), look: look)
                    .accessibilityElement(children: .contain)
                    .accessibilitySortPriority(1)
            }
            OrderNote(request: request, look: look).equatable()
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
            if request.ask == .question, !isOnHome {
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
            let waiting = waiting
            armed = nil
            try? await Task.sleep(for: armedAfter)
            if !Task.isCancelled { armed = waiting }
        }
    }

    private var program: String { session.state.flatMap { Provider(rawValue: $0.agent) }?.name ?? "The agent" }

    private var choices: some View {
        let choices = request.isTooLong ? request.choices.filter(\.isRefusal) : request.choices
        let buttons = ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
            Button { session.answer(id, choice: choice.id, answers: nil) } label: {
                CardLabel(title: choice.label.unhidden(inProse: true), detail: choice.detail.unhidden(), alignment: .center)
            }
            .buttonStyle(CardButtonStyle(isLight: isLight(choice)))
            .keyboardShortcut(choice.isAllow && isNext ? KeyboardShortcut(.return, modifiers: .command) : nil)
        }
        return ViewThatFits(in: .horizontal) {
            EqualColumns(spacing: 8) { buttons }
            VStack(spacing: 8) { buttons }
        }
        .onScrollVisibilityChange(threshold: 0.9) { showsChoices = $0 }
    }

    /// The one that is allowed by keyboard: here, so that it waits as the button does, and
    /// only where it can be read.
    private var isNext: Bool {
        !isOnHome && showsChoices && session.allowable?.id == id && router.session?.conversation === session
    }

    func isLight(_ choice: Item.Choice) -> Bool { choice.isAllow && request.warning == nil }

    // MARK: Questions

    /// The host takes no answer that leaves a question open, so if one has no options
    /// they can only be answered with a message.
    private var canPick: Bool { request.questions.allSatisfy { !$0.options.isEmpty } }

    var hasSend: Bool { !request.questions.isEmpty && canPick && !request.isAnsweredAtOnce }

    var picked: [[String]] { session.picked[id] ?? request.questions.map { _ in [] } }

    var canSend: Bool { picked.allSatisfy { !$0.isEmpty } }

    func send() { session.answer(id, choice: nil, answers: picked) }

    func pick(_ option: String, at index: Int) {
        if request.isAnsweredAtOnce { return session.answer(id, choice: nil, answers: [[option]]) }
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
            SelectableText(text: look.plain(question.text.unhidden(inProse: true)))
            ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                let label = option.label.unhidden(inProse: true), detail = option.detail.unhidden(inProse: true)
                if canPick {
                    choice(label, detail, isPicked: picked[index].contains(option.label)) { pick(option.label, at: index) }
                } else {
                    QuietText(text: [label, detail].filter { !$0.isEmpty }.joined(separator: ": "), look: look)
                }
            }
        }
    }

    private func choice(
        _ label: String, _ detail: String, isPicked: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if hasSend {
                    Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
                }
                CardLabel(title: label, detail: detail)
            }
        }
        .buttonStyle(CardButtonStyle(isLeading: true))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// The command, or the files and their changed lines. It is built again only when the
/// request has changed, as that takes a while for a long one.
private struct Subject: View, Equatable {
    private static let mostHeight: CGFloat = 240

    let request: Item.Request
    let look: TextLook
    /// It is taller than its box.
    @State private var isCut = false

    nonisolated static func == (one: Subject, other: Subject) -> Bool {
        one.request == other.request && one.look == other.look
    }

    var body: some View {
        let shown = request.shown
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let command = shown.command { SelectableText(text: look.command(command)) }
                ForEach(shown.changes, id: \.self) { change in
                    SelectableText(text: TextLook(size: look.size - 1).plain(change.path.unhidden(), Palette.secondaryText))
                    if !change.diff.isEmpty {
                        CodeBox(
                            text: look.diff(change.diff.withoutLastNewline, inFull: true),
                            copied: request.isTooLong ? nil : change.diff, wraps: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.size.height > Self.mostHeight } action: { isCut = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Self.mostHeight)
        .fixedSize(horizontal: false, vertical: true)
        if isCut { QuietText(text: "Scroll to see all of it", look: look) }
    }
}

private struct OrderNote: View, Equatable {
    let request: Item.Request
    let look: TextLook

    private var hasRightToLeft: Bool {
        let request = request.shown
        let approved = [request.command ?? ""] + request.changes.flatMap { [$0.path, $0.diff] } + request.choices.map(\.detail)
        return approved.contains(where: \.hasRightToLeftLetters)
    }

    var body: some View {
        if hasRightToLeft {
            QuietText(
                text: "Contains right-to-left text. The order on screen can differ from the order it runs in.", look: look)
        }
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

/// As wide as the widest needs for all of them, which an `HStack` does not ask for.
private struct EqualColumns: Layout {
    let spacing: CGFloat

    private func width(_ total: CGFloat, _ count: Int) -> CGFloat { (total + spacing) / CGFloat(count) - spacing }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let total = proposal.width ?? (widest + spacing) * CGFloat(subviews.count) - spacing
        let column = ProposedViewSize(width: width(total, subviews.count), height: nil)
        return CGSize(width: total, height: subviews.map { $0.sizeThatFits(column).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = width(bounds.width, subviews.count)
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(index) * (width + spacing), y: bounds.minY),
                proposal: ProposedViewSize(width: width, height: bounds.height))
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
