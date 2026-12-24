import AgentMonCore
import SwiftUI

/// What a conversation may do by itself, and its model, as the host last said.
struct ModeMenu: View {
    let session: ConversationSession
    let name: String
    @State private var question: ModeChoices.Question?

    var body: some View {
        if let state = session.state, let mode = state.currentMode {
            let model = state.currentModel?.name
            Menu {
                ModeChoices(session: session, state: state) { question = $0 }
            } label: {
                label(mode.name, model: model)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .disabled(session.phase != .live)
            .accessibilityLabel("Mode and model")
            .accessibilityValue([mode.name, model].compactMap(\.self).joined(separator: ", "))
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
    private func label(_ mode: String, model: String?) -> some View {
        ViewThatFits(in: .horizontal) {
            if let model { Text("\(mode) · \(model)") }
            Text(mode)
            Text(mode).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .textSize(13)
        .foregroundStyle(Palette.secondaryText)
        .lineLimit(1)
        .padding(EdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 8))
        .frame(height: MessageButton.length)
        .contentShape(.rect)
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
    let ask: (Question) -> Void

    var body: some View {
        if state.appliesLater { Text("Applies from the next turn") }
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
    }

    private func choice(_ name: String, isOn: Bool, choose: @escaping () -> Void) -> some View {
        Toggle(name, isOn: Binding { isOn } set: { if $0 { choose() } })
    }
}

extension ConversationState {
    var currentMode: Mode? { modes.first { $0.id == mode } }
    var currentModel: Model? { models.first { $0.id == model } }

    /// The host can report the full name of a model, which is not among those to choose.
    fileprivate var modelTitle: String { currentModel == nil && !model.isEmpty ? "Model: \(model)" : "Model" }

    /// Codex goes on with the turn as it began, while the host already reports the new mode.
    fileprivate var appliesLater: Bool { agent == "codex" && (status == .working || status == .waiting) }
}
