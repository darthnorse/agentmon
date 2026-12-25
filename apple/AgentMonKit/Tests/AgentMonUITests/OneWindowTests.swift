#if os(macOS)
    import SwiftUI
    import Testing
    import TestSupport

    @testable import AgentMonCore
    @testable import AgentMonUI

    /// A window that is alone fills the space, and has its place among the others before and after.
    @MainActor @Suite(.serialized) final class OneWindowTests {
        private let app = AppModel(settings: newSettings())
        private let panes: OpenPanes
        private var workspace: Workspace { panes.workspace }
        private let screen = ListScreen()
        private let talk = PaneRef(serverID: "s1", target: "default", paneID: "%1")
        private let shell = PaneRef(serverID: "s1", target: "default", paneID: "%2")
        private var log: [String] { panes.terminals[shell]?.log ?? [] }

        init() async throws {
            app.settings.sidebarVisible = false
            panes = try OpenPanes(conversations: [talk], terminals: [shell], settings: app.settings)
            let size = CGSize(width: 1100, height: 700)
            screen.isInGrid = true
            screen.resize(width: size.width, height: size.height)
            screen.show(
                WideLayout(app: app, fleet: panes.fleet, workspace: workspace, size: size)
                    .environment(InputRouter()).environment(SessionManager()))
            panes.conversations[talk]?.say(
                conversationState(), items: (0..<100).map { Item(id: "m\($0)", kind: .text, text: "Message \($0).") })
            try await screen.rests()
        }

        private func container(of ref: PaneRef) throws -> NSView {
            let terminal = try #require(workspace.terminal(for: ref))
            return try #require(TerminalHost.host(for: terminal).view.container)
        }

        @Test func whatIsReadStaysWhileWindowsComeAndGo() async throws {
            try await screen.scroll(up: 1200)
            let reading = try #require(screen.texts.first { $0.top > 0 }?.text)
            let place = screen.place(reading)
            let steps: [(String, () -> Void)] = [
                ("maximized", { self.workspace.show(self.talk, as: .maximized) }),
                ("the other one maximized", { self.workspace.activate(self.shell) }),
                ("back", { self.workspace.showGrid() }),
                ("alone", { self.workspace.close(self.shell) }),
                ("with another", { self.workspace.openSession(self.shell) }),
            ]
            for (name, step) in steps {
                step()
                try await screen.rests()
                #expect(screen.place(reading) == place, "\(name)")
            }
        }

        @Test func aTerminalBehindAWindowKeepsItsSizeAndConnection() async throws {
            let terminal = try container(of: shell)
            let size = terminal.frame.size, before = log
            #expect(size.width > 400)
            workspace.show(talk, as: .maximized)
            try await screen.rests()
            #expect(terminal.window != nil && terminal.frame.size == size)
            #expect(terminal.visibleRect.isEmpty, "a click where it would be is not for it")
            #expect(terminal.convert(terminal.bounds, to: nil).minX > 1300, "nor is it seen behind the buttons beside the windows")
            workspace.showGrid()
            try await screen.rests()
            #expect(terminal.frame.size == size && !terminal.visibleRect.isEmpty)
            #expect(log == before)
        }

        @Test func aTerminalStaysConnectedWhileItIsAlone() async throws {
            let terminal = try container(of: shell)
            let size = terminal.frame.size
            workspace.close(talk)
            try await eventually { terminal.frame.width > 1060 && terminal.frame.height > size.height + 40 }
            #expect(try container(of: shell) === terminal)
            workspace.openSession(talk)
            try await eventually { terminal.frame.size == size }
            #expect(try container(of: shell) === terminal)
            #expect(log.filter { ["open", "close", "reconnect"].contains($0) } == ["open"])
        }

        @Test func theBarHasTheMenuOfAWindowThatIsAlone() async throws {
            #expect(screen.button("Maximize session") != nil && screen.button("Close session") != nil)
            let menus = screen.menuCount
            workspace.show(talk, as: .maximized)
            try await eventually { self.screen.button("Maximize session") == nil }
            #expect(screen.button("Close session") == nil)
            #expect(screen.menuCount > menus)
        }
    }
#endif
