import AgentMonCore
import SwiftUI

/// The keys a phone keyboard lacks. Always acts on the active session.
struct KeyRow: View {
    static let height: CGFloat = 48

    let router: InputRouter
    let hideKeyboard: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                keys.frame(maxWidth: .infinity)
                ScrollView(.horizontal) { keys }.scrollIndicators(.hidden)
            }
            action("keyboard.chevron.compact.down", "Hide keyboard", hideKeyboard)
        }
        .frame(height: Self.height)
        .foregroundStyle(Palette.text)
        .background(Palette.sidebar)
    }

    private var keys: some View {
        HStack(spacing: 0) {
            key("Esc", "Escape", .esc)
            key("Tab", "Tab", .tab)
            key("⇧Tab", "Shift Tab", .shiftTab)
            control
            arrow("←", "Left", .left)
            arrow("↑", "Up", .up)
            arrow("↓", "Down", .down)
            arrow("→", "Right", .right)
            key("⏎", "New line", .newline)
            action("doc.on.doc", "Copy") { router.copy() }
            action("doc.on.clipboard", "Paste") { router.pasteClipboard() }
        }
    }

    private func key(_ title: String, _ name: String, _ key: TerminalKey) -> some View {
        Button { router.session?.press(key) } label: { Text(title) }
            .buttonStyle(KeyStyle())
            .accessibilityLabel(name)
    }

    private func arrow(_ title: String, _ name: String, _ key: TerminalKey) -> some View {
        self.key(title, name, key).buttonRepeatBehavior(.enabled)
    }

    private func action(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(KeyStyle())
            .accessibilityLabel(name)
    }

    private var control: some View {
        let isArmed = router.session?.ctrlArmed ?? false
        return Button { router.session?.ctrlArmed.toggle() } label: { Text("Ctrl") }
            .buttonStyle(KeyStyle(isOn: isArmed))
            .accessibilityLabel("Control")
            .accessibilityAddTraits(isArmed ? .isSelected : [])
    }
}

private struct KeyStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16))
            .padding(.horizontal, 6)
            .frame(minWidth: 44, minHeight: 44)
            .background(
                isOn || configuration.isPressed ? Palette.selected : .clear, in: .rect(cornerRadius: 13))
            .contentShape(.rect)
    }
}
