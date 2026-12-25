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
        hub.set("servers", .json(#"[{"id":"s1","name":"host","conversations":["claude"]}]"#))
        let settings = newSettings()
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

    private var switches: [String] { hub.received.filter { $0.url.contains("/view") }.map(\.body) }

    private func open(conversation: Bool = true, status: ConversationState.Status = .idle, items: [Item] = []) async throws {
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
        if conversation { report(status, items: items) }
    }

    private func report(_ status: ConversationState.Status, tasks: Int = 0, items: [Item] = []) {
        connection.say(conversationState(status, tasks: runningTasks(tasks)), items: items)
    }

    private var isTerminal: Bool { app.workspace?.terminal(for: testRef) != nil }
    private let notice = Item(id: "n", kind: .notice, text: "Claude sent something new.", offer: .terminal)

    /// As a press in the alert does, which then goes.
    private func agree() throws {
        manager.confirm(try #require(manager.question), in: app)
        manager.question = nil
    }

    @Test func whatChangedSinceTheQuestionIsAskedAgain() async throws {
        try await open(status: .working)
        manager.choose(.terminal, for: testRef, in: app)
        try await eventually { manager.question?.text == "Claude is still working. It stops." }
        report(.idle, tasks: 1)
        try agree()
        try await eventually { manager.question?.text == "1 background task runs. It stops." }
        #expect(switches == [])
        list(conversation: false)
        try agree()
        try await eventually { isTerminal && !manager.isSwitching }
        #expect(switches == [#"{"name":"api","stop":true,"view":"terminal"}"#])
    }

    @Test(arguments: [ConversationState.Status.idle, .done])
    func aRestartWithAnUnreadMessageIsAskedAboutAndNotRefused(status: ConversationState.Status) async throws {
        try await open(status: status, items: [Item(id: "u", kind: .user, text: "look", unread: true)])
        manager.choose(.restart, for: testRef, in: app)
        try await eventually { !manager.isSwitching }
        #expect(manager.question?.text == "A message was not read yet. It is sent after the restart.")
        try agree()
        try await eventually { !manager.isSwitching }
        #expect(connection.sent.last == OutgoingMessage(.restart, stop: true))
    }

    @Test func whatRunsIsAskedAboutOnceItIsConnected() async throws {
        try await open()
        connection.onEvent?(.dropped)
        manager.choose(.terminal, for: testRef, in: app)
        try await eventually { connection.log.last == "retry" }
        #expect(manager.isSwitching)
        #expect(manager.question == nil)
        report(.idle, tasks: 1)
        try await eventually { manager.question?.text == "1 background task runs. It stops." }
        #expect(manager.question?.button == "Stop and open")
        #expect(switches == [])
    }

    /// tmux starts its numbering over when its server does.
    @Test(arguments: [false, true]) func anotherSessionInThePaneIsLeftAlone(isConversation: Bool) async throws {
        try await open(conversation: isConversation, status: .working)
        manager.choose(isConversation ? .terminal : .conversation, for: testRef, in: app)
        try await eventually { manager.question != nil }
        hub.set(
            "servers/s1/sessions",
            listing([("other", "%1")], command: "claude", conversation: isConversation ? "claude" : nil, mode: "Plans only"))
        await app.fleet?.refresh()
        if isConversation { connection.onEvent?(.dropped) }
        try agree()
        try await eventually { !manager.isSwitching }
        #expect(!connection.log.contains("retry"))
        #expect(manager.question == nil)
        #expect(manager.failure == nil)
        #expect(switches == [])
    }

    @Test func whatHasEndedMeanwhileIsNotStopped() async throws {
        try await open(status: .working)
        manager.choose(.terminal, for: testRef, in: app)
        try await eventually { manager.question != nil }
        report(.done)
        list(conversation: false)
        try agree()
        try await eventually { isTerminal && !manager.isSwitching }
        #expect(switches == [#"{"name":"api","view":"terminal"}"#])
    }

    /// The host would take it as a restart.
    @Test func whatAnotherDeviceHasOpenedAlreadyIsLeftAlone() async throws {
        try await open(conversation: false)
        manager.choose(.conversation, for: testRef, in: app)
        try await eventually { manager.question != nil }
        list(conversation: true)
        try agree()
        try await eventually { app.workspace?.conversation(for: testRef) != nil && manager.switching == nil }
        #expect(switches == [])
        #expect(manager.failure == nil)
    }

    @Test func withoutAListingTheModeIsNotKnown() async throws {
        try await open(conversation: false)
        hub.set("servers/s1/sessions", .init(failure: .timedOut))
        manager.choose(.conversation, for: testRef, in: app)
        try await eventually { manager.failure != nil }
        #expect(manager.failure?.title == "api did not open as a conversation")
        #expect(manager.failure?.text == "The hub can’t be reached.")
        #expect(manager.switching == nil)
        #expect(switches == [])
    }

    /// It was changed with Shift+Tab since the last listing.
    @Test func theQuestionNamesTheLatestMode() async throws {
        try await open(conversation: false)
        list(conversation: false, mode: "Skips all checks")
        manager.choose(.conversation, for: testRef, in: app)
        try await eventually { manager.question != nil }
        #expect(manager.question?.text.hasSuffix("It starts in the mode “Skips all checks”.") == true)
        #expect(switches == [])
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

    #if os(macOS)
        /// Its alert follows right after the one that was agreed to.
        @Test func aQuestionAskedAgainIsShown() async throws {
            try await open(status: .working)
            screen.show(Color.clear.managesSessions(manager, in: app).environment(InputRouter()))
            screen.orderBack()
            defer { screen.close() }
            manager.choose(.terminal, for: testRef, in: app)
            try await eventually { screen.alert != nil }
            let first = screen.alert
            report(.idle, tasks: 1)
            #expect(screen.pressInAlert("Stop and open"))
            try await eventually { screen.alert != nil && screen.alert !== first }
            #expect(manager.question?.text == "1 background task runs. It stops.")
            list(conversation: false)
            #expect(screen.pressInAlert("Stop and open"))
            try await eventually { isTerminal && screen.alert == nil }
            #expect(switches == [#"{"name":"api","stop":true,"view":"terminal"}"#])
        }

        @Test func theWindowSaysThatItIsBeingSwitched() async throws {
            try await open()
            let gate = StubURLProtocol.Gate()
            answerSwitch(.init(body: "{}", gate: gate))
            manager.choose(.terminal, for: testRef, in: app)
            try await eventually { !switches.isEmpty }
            // As it does during a switch.
            connection.onEvent?(.dropped)
            try await eventually { screen.says("Opening in terminal…") }
            #expect(!screen.says("Reconnecting…"))
            #expect(manager.isSwitching)
            list(conversation: false)
            gate.open()
            try await eventually { isTerminal && !manager.isSwitching }
            try await eventually { !screen.says("Opening in terminal…") }
            #expect(manager.failure == nil)
        }

        @Test func aNoticeOpensTheTerminalAfterAQuestion() async throws {
            try await open(status: .working, items: [notice])
            try await eventually { screen.works("Open in terminal") }
            screen.press("Open in terminal")
            try await eventually { manager.question != nil }
            #expect(switches == [])
            #expect(manager.question?.text == "Claude is still working. It stops.")
            manager.question = nil
            #expect(manager.switching == nil, "cancelled")
            try await eventually { screen.works("Open in terminal") }
            screen.press("Open in terminal")
            try await eventually { manager.question != nil }
            list(conversation: false)
            try agree()
            #expect(manager.isSwitching)
            try await eventually { isTerminal && !manager.isSwitching }
            #expect(switches.count == 1)
        }

        @Test func otherNoticesHaveNoButton() async throws {
            try await open(items: [Item(id: "n", kind: .notice, text: "Stopped")])
            try await eventually { screen.says("Stopped") }
            #expect(screen.button("Open in terminal") == nil)
        }

        @Test func theMenuIsGreyAndSaysWhyWhileOneIsSwitched() async throws {
            try await open()
            screen.show(VStack { ViewChoices(app: app, ref: testRef) }.environment(manager))
            func isEnabled(_ name: String) -> Bool? { screen.button(name)?.isAccessibilityEnabled?() }
            #expect(isEnabled("Open in terminal") == true)
            #expect(isEnabled("Restart conversation") == true)
            let gate = StubURLProtocol.Gate()
            answerSwitch(.init(body: "{}", gate: gate))
            manager.choose(.restart, for: testRef, in: app)
            let reason = "Not while a session is switching"
            try await eventually {
                isEnabled("Open in terminal, \(reason)") == false && isEnabled("Restart conversation, \(reason)") == false
            }
            gate.open()
            try await eventually { isEnabled("Open in terminal") == true }
        }
    #endif
}
