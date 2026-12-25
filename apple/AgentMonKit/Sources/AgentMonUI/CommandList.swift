import AgentMonCore
import SwiftUI

/// What can be written after a slash, over the messages.
struct CommandList: View {
    private static let rowHeight: CGFloat = 46
    private static let mostRows = 6

    let choices: CommandChoices

    var body: some View {
        let commands = choices.commands
        if !commands.isEmpty {
            let selected = choices.selectedIndex
            let shape = RoundedRectangle(cornerRadius: 16)
            ScrollViewReader { list in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        // Two can have the same name.
                        ForEach(Array(commands.enumerated()), id: \.offset) { row($1, isSelected: $0 == selected) }
                    }
                }
                .onChange(of: selected) { list.scrollTo(selected) }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: CGFloat(min(commands.count, Self.mostRows)) * Self.rowHeight)
            .clipShape(shape)
            .raised(in: shape)
            .limitsTextSize()
            .padding(EdgeInsets(top: 4, leading: 10, bottom: 6, trailing: 10))
            .frame(maxWidth: 744)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Commands")
        }
    }

    private func row(_ command: Command, isSelected: Bool) -> some View {
        Button { choices.choose(command) } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("/" + command.name.unhidden())
                        .textSize(15, weight: .medium)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    Text(command.hint.unhidden(inProse: true)).textSize(13).foregroundStyle(Palette.secondaryText)
                }
                if !command.detail.isEmpty {
                    Text(command.detail.unhidden(inProse: true)).textSize(13).foregroundStyle(Palette.secondaryText)
                }
            }
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Self.rowHeight)
            .background(isSelected ? Palette.selected : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension CommandChoices {
    /// Writes the command into the message box, ready for what comes after it.
    func choose(_ command: Command) {
        guard let session = workspace.conversation(for: ref) else { return }
        let host = ComposerHost.host(for: session)
        host.textView.finishComposing()
        write(command)
        host.sync()
        host.textView.moveToEnd()
    }

    func take(_ key: ListKey) -> Bool {
        switch key {
        case .up: return move(by: -1)
        case .down: return move(by: 1)
        case .tab:
            guard let selected else { return false }
            choose(selected)
            return true
        }
    }
}
