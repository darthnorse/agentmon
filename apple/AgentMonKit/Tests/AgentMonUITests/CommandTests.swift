import AgentMonCore
import Foundation
import SwiftUI
import Testing
import TestSupport

@testable import AgentMonUI

@MainActor @Suite struct CommandTests {
    @Test func noTwoShareAShortcut() {
        let keys = Shortcut.all.map { "\($0.modifiers.rawValue) \($0.key)" }
        #expect(Set(keys).count == keys.count)
    }

    /// The menus have those the terminal doesn't catch.
    @Test func theTerminalCatchesOnlyItsOwn() {
        func command(_ key: String, _ modifiers: EventModifiers) -> AppCommand? {
            appCommand(digit: nil, characters: key, modifiers: modifiers)
        }
        #expect(command(".", .command) == .esc)
        #expect(command("n", .command) == nil)
        #expect(command("w", .command) == nil)
    }

    /// Option and a digit types something in a message box.
    @Test func theMenuPicksSessionsWithCommand() {
        for number in 1...9 {
            let shortcut = Shortcut.all.first { $0.command == .selectTile(number) }
            #expect(shortcut?.key == "\(number)" && shortcut?.modifiers == .command)
        }
    }

    @Test func theTextOfTheActiveKindOfWindowChanges() throws {
        let commands = signedOut()
        let settings = commands.app.settings
        let workspace = try Workspace.holding(
            .conversation(ConversationSession(ref: testRef, connection: RecordingConversation(), refresh: {})))
        commands.router.serve(workspace)
        commands.perform(.biggerText)
        #expect(settings.conversationFontSize == 16)
        #expect(settings.fontSize == 13)
        for _ in 1...30 { commands.perform(.smallerText) }
        #expect(settings.conversationFontSize == Settings.conversationFontSizes.lowerBound)
        #expect(!commands.isEnabled(.smallerText) && commands.isEnabled(.biggerText))
        #expect(settings.fontSize == 13)
        withExtendedLifetime(workspace) {}
    }

    private func signedOut() -> AppCommands {
        let app = AppModel(settings: Settings(UserDefaults(suiteName: UUID().uuidString)!))
        return AppCommands(app: app, router: InputRouter(), manager: SessionManager())
    }

    @Test func withoutSessionsOnlyTheTextSizeCanChange() {
        let commands = signedOut()
        let enabled = Shortcut.all.map(\.command).filter(commands.isEnabled)
        #expect(enabled == [.biggerText, .smallerText])
    }

    @Test func aRowSaysHowLongItHasWaited() {
        let now = Date(timeIntervalSince1970: 10_000)
        let since = now.addingTimeInterval(-12 * 60)
        #expect(rowDetails(.blocked, since: since, now: now, provider: .claude, folder: "/src/web") == "Needs you 12 min, Claude, web")
        #expect(rowDetails(.idle, since: since, now: now, provider: nil, folder: "/src/web") == "web")
    }

    @Test func textStopsAtItsLimits() {
        let commands = signedOut()
        let settings = commands.app.settings
        commands.perform(.biggerText)
        #expect(settings.fontSize == 14)
        for _ in 1...30 { commands.perform(.biggerText) }
        #expect(settings.fontSize == Settings.fontSizes.upperBound)
        #expect(!commands.isEnabled(.biggerText))
        for _ in 1...30 { commands.perform(.smallerText) }
        #expect(settings.fontSize == Settings.fontSizes.lowerBound)
        #expect(!commands.isEnabled(.smallerText))
    }
}
