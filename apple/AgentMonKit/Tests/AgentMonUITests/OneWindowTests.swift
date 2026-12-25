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

        @Test func theBarLeadsToTheNextSessionThatWaits() async throws {
            let hub = StubHub()
            func list(_ waiting: Int...) {
                let sessions = (1...3).map {
                    #"{"name":"api\#($0)","server":"s1","target":"default","cwd":"/","command":"bash","#
                        + (waiting.contains($0) ? #""state":"blocked","# : "")
                        + #""windows":[{"id":"@1","index":"0","name":"w","panes":[{"id":"%\#($0)","command":"bash","cwd":"/","width":80,"height":24}]}]}"#
                }
                hub.set("servers/s1/sessions", .json("[" + sessions.joined(separator: ",") + "]"))
            }
            hub.set("servers", .json(#"[{"id":"s1","name":"one","labels":[],"enabled":true}]"#))
            list(1, 3)
            let refs = (1...3).map { PaneRef(serverID: "s1", target: "default", paneID: "%\($0)") }
            let panes = try OpenPanes(terminals: refs, settings: newSettings(), client: hub.client())
            await panes.fleet.refresh()
            #expect(panes.workspace.active == refs[0] && panes.workspace.longestBlocked?.ref == refs[0])
            screen.show(
                WideLayout(app: app, fleet: panes.fleet, workspace: panes.workspace, size: CGSize(width: 1100, height: 700))
                    .environment(InputRouter()).environment(SessionManager()))
            try await eventually { self.screen.button("Go to api3, needs you") != nil }
            #expect(screen.button("Go to api1, needs you") == nil, "it is the one in use")
            list(1)
            await panes.fleet.refresh()
            try await eventually { self.screen.button("Go to api3, needs you") == nil }
            #expect(screen.button("Go to api1, needs you") == nil)
            panes.workspace.activate(refs[1])
            try await eventually { self.screen.button("Go to api1, needs you") != nil }
        }

        @Test func theBarHasTheMenuOfTheActiveSession() async throws {
            #expect(screen.button("Maximize session") != nil && screen.button("Close session") != nil)
            let menus = screen.menuCount
            workspace.show(talk, as: .maximized)
            try await eventually { self.screen.button("Maximize session") == nil }
            #expect(screen.button("Close session") == nil)
            #expect(screen.menuCount == menus, "it was there before")
            workspace.close(talk)
            workspace.close(shell)
            try await eventually { self.screen.menuCount == 2 }
        }
    }
#endif
