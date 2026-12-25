#if os(macOS)
    import SwiftUI
    import Testing
    import TestSupport

    @testable import AgentMonCore
    @testable import AgentMonUI

    @MainActor @Suite final class SwitchTests {
        private let hub = StubHub()
        private let app: AppModel
        private let manager = SessionManager()
        private let connection = RecordingConversation()
        private let screen = ListScreen()

        init() {
            hub.set("me", .json(me))
            hub.set("events", .init(delay: 60))
            hub.set("servers", .json(#"[{"id":"s1","name":"host"}]"#))
            let settings = Settings(UserDefaults(suiteName: UUID().uuidString)!)
            settings.hubAddress = "https://\(hub.host)"
            app = AppModel(
                settings: settings, allowLocalHTTP: false, configuration: hub.configuration,
                makeTokens: { _ in MemoryTokenStore("T") }, makeConnection: { _, _ in RecordingConnection() },
                makeConversation: { [connection] _, _ in connection })
        }

        private func list(conversation: Bool, mode: String = "Plans only") {
            hub.set(
                "servers/s1/sessions",
                listing([("api", "%1")], command: "claude", conversation: conversation ? "claude" : nil, mode: mode))
        }

        private func answerSwitch(_ reply: StubURLProtocol.Reply) {
            hub.set("servers/s1/sessions/view?target=default", reply)
        }

        private var switches: Int { hub.received.count { $0.url.contains("/view") } }

        private func open(conversation: Bool = true, status: String = "idle", items: [Item] = []) async throws {
            list(conversation: conversation)
            answerSwitch(.json("{}"))
            await app.launch()
            try await eventually { app.fleet?.rows.count == 1 }
            let workspace = try #require(app.workspace)
            workspace.presentation = .wide
            workspace.openSession(testRef)
            screen.show(
                SessionWindow(app: app, workspace: workspace, ref: testRef)
                    .environment(InputRouter()).environment(manager))
            guard conversation else { return }
            let json = #"""
                {"t":"state","version":1,"agent":"claude","id":"a","folder":"/","model":"m","mode":"plan","status":"\#(status)",
                "since":0,"turns":0,"changes":0,"endedBecause":"","models":[],"modes":[],"commands":[],"tasks":[]}
                """#
            guard case .state(let state, _, _) = try #require(IncomingMessage(json)) else { return }
            connection.onEvent?(.message(.state(state, items: items, earlier: false)))
        }

        private var isTerminal: Bool { app.workspace?.terminal(for: testRef) != nil }
        private let notice = Item(id: "n", kind: .notice, text: "Claude sent something new.", offer: .terminal)

        @Test func theWindowSaysThatItIsBeingSwitched() async throws {
            try await open()
            let gate = StubURLProtocol.Gate()
            answerSwitch(.init(body: "{}", gate: gate))
            // As it does during a switch.
            connection.onEvent?(.dropped)
            try await eventually { screen.says("Reconnecting…") }
            manager.choose(.terminal, for: testRef, in: app)
            try await eventually { screen.says("Opening in terminal…") && !screen.says("Reconnecting…") }
            #expect(manager.isSwitching)
            list(conversation: false)
            gate.open()
            try await eventually { isTerminal && !manager.isSwitching }
            try await eventually { !screen.says("Opening in terminal…") }
            #expect(manager.failure == nil)
        }

        @Test func aNoticeOpensTheTerminalAfterAQuestion() async throws {
            try await open(status: "working", items: [notice])
            try await eventually { screen.button("Open in terminal") != nil }
            #expect(screen.button("Open in terminal")?.accessibilityPerformPress?() == true)
            try await eventually { manager.question != nil }
            #expect(switches == 0)
            let question = try #require(manager.question)
            #expect(question.text == "Claude is still working. It stops.")

            manager.question = nil
            #expect(manager.switching == nil, "cancelled")

            list(conversation: false)
            manager.confirm(question, in: app)
            // As the alert does when it goes.
            manager.question = nil
            #expect(manager.isSwitching)
            try await eventually { isTerminal && !manager.isSwitching }
            #expect(switches == 1)
        }

        @Test func otherNoticesHaveNoButton() async throws {
            try await open(items: [Item(id: "n", kind: .notice, text: "Stopped")])
            try await eventually { screen.says("Stopped") }
            #expect(screen.button("Open in terminal") == nil)
        }

        /// It was changed with Shift+Tab since the last listing.
        @Test func theQuestionNamesTheLatestMode() async throws {
            try await open(conversation: false)
            list(conversation: false, mode: "Skips all checks")
            manager.choose(.conversation, for: testRef, in: app)
            try await eventually { manager.question != nil }
            #expect(manager.question?.text.hasSuffix("It starts in the mode “Skips all checks”.") == true)
            #expect(switches == 0)
        }

        @Test func aRefusalIsShownAndTheWindowStays() async throws {
            try await open()
            answerSwitch(.json(#"{"error":"The agent is working or waiting for an answer."}"#, status: 409))
            manager.choose(.terminal, for: testRef, in: app)
            try await eventually { manager.failure != nil }
            #expect(manager.failure?.title == "api did not open in the terminal")
            #expect(manager.failure?.text == "The agent is working or waiting for an answer.")
            #expect(!isTerminal)
            try await eventually { !manager.isSwitching }
        }

        @Test func theMenuIsGreyWhileOneIsSwitched() async throws {
            try await open()
            screen.show(VStack { ViewChoices(app: app, ref: testRef) }.environment(manager))
            func isEnabled(_ name: String) -> Bool? { screen.button(name)?.isAccessibilityEnabled?() }
            #expect(isEnabled("Open in terminal") == true)
            #expect(isEnabled("Restart conversation") == true)
            let gate = StubURLProtocol.Gate()
            answerSwitch(.init(body: "{}", gate: gate))
            manager.choose(.restart, for: testRef, in: app)
            try await eventually { isEnabled("Open in terminal") == false && isEnabled("Restart conversation") == false }
            gate.open()
            try await eventually { isEnabled("Open in terminal") == true }
        }
    }
#endif
