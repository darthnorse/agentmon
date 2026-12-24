#if os(macOS)
    import AppKit
    import SwiftUI
    import Testing
    import TestSupport

    @testable import AgentMonCore
    @testable import AgentMonUI

    private func server(_ programs: [Provider]?) -> ServerSummary {
        ServerSummary(id: "s1", name: "host", conversations: programs)
    }

    @MainActor @Observable private final class ServerList {
        var servers = [server(nil)]
        @ObservationIgnored var shown = 0
    }

    private struct Listed: View {
        let list: ServerList
        let app: AppModel

        var body: some View {
            SessionForm(app: app, manager: SessionManager(), editing: .new, servers: list.servers)
                .onChange(of: list.servers.count, initial: true) { list.shown = $1 }
        }
    }

    @MainActor @Suite struct SessionFormTests {
        private let screen = ListScreen()
        private let settings = Settings(UserDefaults(suiteName: UUID().uuidString)!)

        private func show(_ programs: [Provider]?, editing: SessionManager.Editing = .new) {
            screen.show(SessionForm(
                app: AppModel(settings: settings), manager: SessionManager(), editing: editing,
                servers: [server(programs)]))
        }

        @Test func anAgentShowsItsPermissions() {
            show([.claude, .codex])
            #expect(screen.says("Skips all checks"))
            #expect(!screen.says("As set on the host"))
            #expect(screen.says("Starting an agent in a folder lets that folder’s own settings run."))
            #expect(!screen.hasField("command"))
        }

        @Test func theHostsPermissionsShowToo() {
            settings.usesHostPermissions = ["claude"]
            show([.claude])
            #expect(screen.says("As set on the host"))
            #expect(!screen.says("Skips all checks"))
        }

        @Test func aTerminalHasACommandInstead() {
            settings.lastKind = "terminal"
            show([.claude, .codex])
            #expect(screen.hasField("command"))
            #expect(!screen.says("Skips all checks"))
        }

        @Test func aServerWithoutConversationsSaysWhy() {
            show(nil)
            #expect(screen.says("Only terminals here. The server may be offline, or its agent too old for conversations."))
            #expect(screen.hasField("command"))
            #expect(!screen.says("Skips all checks"))
        }

        @Test func aServerThatComesBackDoesNotChangeTheKind() async throws {
            let list = ServerList()
            screen.show(Listed(list: list, app: AppModel(settings: settings)))
            #expect(screen.hasField("command"))
            list.servers = [server([.claude, .codex]), ServerSummary(id: "s2", name: "second")]
            try await eventually { list.shown == 2 }
            #expect(screen.hasField("command"))
            #expect(!screen.says("Skips all checks"))
        }

        @Test func renamingHasOnlyTheName() {
            show([.claude], editing: .rename(row(pane: nil)))
            #expect(screen.says("Rename api"))
            #expect(screen.hasField("name"))
            #expect(!screen.hasField("folder"))
            #expect(!screen.says("Skips all checks"))
        }
    }
#endif
