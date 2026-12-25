import AgentMonCore
import SwiftUI

#if os(macOS)
    import AppKit
#endif

public struct AgentMonScene: Scene {
    #if os(macOS)
        @State private var app = AppModel()
    #endif

    public init() {}

    public var body: some Scene {
        #if os(macOS)
            // A single window: closing it quits, which gives the sessions' sizes
            // back. By itself it would not while the settings are open.
            Window("AgentMon", id: "main") {
                RootView(app: app).onDisappear { NSApplication.shared.terminate(nil) }
            }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1440, height: 900)
            .commands { MenuCommands() }
            SwiftUI.Settings { NavigationStack { SettingsForm(app: app) }.frame(width: 440) }
        #else
            WindowGroup { RootView() }
                .commands { MenuCommands() }
        #endif
    }
}

/// On iPad and iPhone these are for a hardware keyboard, whose Esc, New Line, Copy
/// and Paste go through the terminal and the message box.
private struct MenuCommands: Commands {
    @FocusedValue(\.appCommands) private var focused
    @FocusedValue(\.sidebar) private var sidebar

    private var commands: AppCommands? {
        var commands = focused
        commands?.sidebar = sidebar
        return commands
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            item(.newSession)
            item(.closeTile)
        }
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .help) {}
        CommandGroup(replacing: .sidebar) {
            item(.toggleSidebar)
            Divider()
            item(.showGrid)
            item(.focus)
            item(.maximize)
            Divider()
            item(.biggerText)
            item(.smallerText)
            Divider()
        }
        CommandMenu("Session") {
            item(.nextWaiting)
            Divider()
            ForEach(1..<10) { item(.selectTile($0)) }
            #if os(macOS)
                Divider()
                item(.esc)
                item(.newline)
            #endif
        }
    }

    @ViewBuilder private func item(_ command: AppCommand) -> some View {
        if let shortcut = Shortcut.all.first(where: { $0.command == command }) {
            Button(commands?.title(of: shortcut) ?? shortcut.title) { perform(command) }
                .keyboardShortcut(KeyEquivalent(Character(shortcut.key)), modifiers: shortcut.modifiers)
                .disabled(!isEnabled(command))
        }
    }

    #if os(macOS)
        /// With the settings in front, ⌘W closes them.
        private func isEnabled(_ command: AppCommand) -> Bool {
            commands?.isEnabled(command) ?? (command == .closeTile)
        }

        private func perform(_ command: AppCommand) {
            guard let commands else { return NSApplication.shared.keyWindow?.performClose(nil) ?? () }
            if [.esc, .newline].contains(command), !TerminalHost.hasKeyboard { return }
            commands.perform(command)
        }
    #else
        private func isEnabled(_ command: AppCommand) -> Bool { commands?.isEnabled(command) ?? false }
        private func perform(_ command: AppCommand) { commands?.perform(command) }
    #endif
}

/// A menu item with a note under its name.
struct MenuLabel: View {
    let name: String
    let note: String?
    let symbol: String

    var body: some View {
        #if os(macOS)
            Label(name, systemImage: symbol)
            if let note { Text(note) }
        #else
            // An iPad and an unfolded Duo leave out a menu's subtitles.
            Label(note.map { "\(name)\n\($0)" } ?? name, systemImage: symbol)
        #endif
    }
}

/// Opens the settings: the Mac's own window for them, a sheet elsewhere.
struct SettingsButton: View {
    @Binding var isShown: Bool

    var body: some View {
        #if os(macOS)
            SettingsLink { Text("Settings…") }
        #else
            Button("Settings", systemImage: "gearshape") { isShown = true }
        #endif
    }
}
