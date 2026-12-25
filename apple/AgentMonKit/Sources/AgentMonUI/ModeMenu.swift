import AgentMonCore
import SwiftUI

/// What a conversation may do by itself, its model, and the usage of the plan, as the host last said.
struct ModeMenu: View {
    let session: ConversationSession
    let name: String
    @State private var question: ModeChoices.Question?

    var body: some View {
        if let state = session.state, state.currentMode != nil {
            TimelineView(.everyMinute) { time in
                row(state, usage: state.usage(at: max(time.date, .now)))
            }
            .alert(
                "Skip all permission checks?", isPresented: Binding(showing: $question), presenting: question
            ) { question in
                Button("Skip all checks", role: .destructive) { question.confirm() }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("\(name) will run every command and change any file without asking.")
            }
        }
    }

    /// The last of these fills its width, which tells `MessageRows` that it is cut.
    private func row(_ state: ConversationState, usage: [ConversationState.Limit]) -> some View {
        let labels = state.labels
        return ViewThatFits(in: .horizontal) {
            ForEach(labels, id: \.self) { label in
                if !usage.isEmpty {
                    HStack(spacing: 0) {
                        menu(label, state)
                        UsageRing(usage: usage)
                    }
                }
                menu(label, state, usage: usage)
            }
            menu(labels.last!, state, usage: usage, fills: true)
        }
    }

    /// - Parameter usage: What only the menu says then.
    private func menu(
        _ label: String, _ state: ConversationState, usage: [ConversationState.Limit] = [], fills: Bool = false
    ) -> some View {
        Menu {
            ModeChoices(session: session, state: state, usage: usage) { question = $0 }
        } label: {
            Text(label)
                .frame(maxWidth: fills ? .infinity : nil, alignment: .trailing)
                .textSize(13)
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
                .padding(EdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 8))
                .frame(height: MessageButton.length)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(session.phase != .live)
        .accessibilityLabel("Mode, model and effort")
        .accessibilityValue(state.labels[0].replacing(" · ", with: ", "))
    }
}

struct ModeChoices: View {
    /// Whether to turn off all permission checks, and in which conversation.
    struct Question {
        let session: ConversationSession
        let mode: ConversationState.Mode

        @MainActor func confirm() { session.setMode(mode.id) }
    }

    let session: ConversationSession
    let state: ConversationState
    var usage: [ConversationState.Limit] = []
    let ask: (Question) -> Void

    var body: some View {
        if state.appliesLater == true { Text("Applies from the next turn") }
        Section("Mode") {
            ForEach(state.modes) { mode in
                choice(mode.name, isOn: mode.id == state.mode) {
                    if mode.unsafe, state.currentMode?.unsafe != true {
                        ask(Question(session: session, mode: mode))
                    } else {
                        session.setMode(mode.id)
                    }
                }
            }
        }
        if !state.models.isEmpty {
            Section(state.modelTitle) {
                ForEach(state.models) { model in
                    choice(model.name, isOn: model.id == state.model) { session.setModel(model.id) }
                }
            }
        }
        if let efforts = state.currentModel?.efforts, !efforts.isEmpty {
            Section("Effort") {
                ForEach(efforts, id: \.self) { effort in
                    choice(effortName(effort), isOn: effort == state.effort) { session.setEffort(effort) }
                }
            }
        }
        ForEach(usage, id: \.window) { Text(usageText($0)) }
    }

    private func choice(_ name: String, isOn: Bool, choose: @escaping () -> Void) -> some View {
        Toggle(name, isOn: Binding { isOn } set: { if $0 { choose() } })
    }
}

extension ConversationState {
    var currentMode: Mode? { modes.first { $0.id == mode } }
    var currentModel: Model? { models.first { $0.id == model } }

    /// For the row under the message box, from long to short. An unsafe mode is never left out.
    var labels: [String] {
        guard let mode = currentMode else { return [] }
        let effort = model.isEmpty ? nil : effort.map(effortName)
        let rest = [currentModel?.name ?? model, effort ?? ""].filter { !$0.isEmpty }
        let all = [[mode.name] + rest, rest].map { $0.joined(separator: " · ") }
        return mode.unsafe || rest.isEmpty ? [all[0]] : all
    }

    /// The host can report the full name of a model, which is not among those to choose. The
    /// effort is here where it can't be chosen.
    fileprivate var modelTitle: String {
        let title = currentModel == nil && !model.isEmpty ? "Model: \(model)" : "Model"
        guard let effort, currentModel?.efforts?.isEmpty != false else { return title }
        return "\(title) · \(effortName(effort))"
    }
}

func effortName(_ effort: String) -> String {
    effort == "xhigh" ? "Extra high" : effort.prefix(1).uppercased() + effort.dropFirst()
}
