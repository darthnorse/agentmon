import SwiftUI
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@Suite struct GlanceTests {
    private func request(_ request: Item.Request) -> Item { Item(id: UUID().uuidString, kind: .request, request: request) }

    private func question(_ text: String) -> Item.Question { .init(title: "", text: text, options: [], several: false) }

    private let text = Item(id: "t", kind: .text, text: "All done")

    @Test func aWaitingRequestComesBeforeTheLastMessage() {
        let command = Item.Request(ask: .command, title: "Claude wants to run a command", command: "make all")
        #expect(glance([request(command), text]) == "Wants to run: make all")
        var answered = command
        answered.outcome = "allow"
        #expect(glance([text, request(answered)]) == "All done")
        #expect(glance([request(command), request(.init(ask: .plan, title: "Later"))]) == "Wants to run: make all")
    }

    @Test func otherRequestsSayWhatTheyAreAbout() {
        let changes = ["a.go", "b.go"].map { Item.Change(path: $0, diff: "+secret") }
        #expect(glance([request(.init(ask: .edit, title: "Claude wants to edit", changes: changes))]) == "Claude wants to edit\na.go\nb.go")
        #expect(glance([request(.init(ask: .tool, title: "Claude wants to use a tool", command: "{}"))]) == "Claude wants to use a tool")
        #expect(glance([request(.init(ask: .plan, title: "Claude has a plan", text: "Long"))]) == "Claude has a plan")
        #expect(glance([request(.init(ask: .question, title: "Claude asks", questions: [question("Colour?"), question("Where?")]))])
            == "Claude asks\nColour?\nWhere?")
    }

    @Test func theLastMessageIsShownWithoutItsMarkdown() {
        let markdown = "# Done\n\n**Two** files in `src`:\n\n- [one](https://a.b)\n\n```\nmake\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |"
        let step = Item(id: "s", kind: .step, step: .init(verb: .run, title: "ls", state: .done))
        #expect(glance([Item(id: "m", kind: .text, text: markdown), step]) == "Done\nTwo files in src:\n•\tone\nmake\na  b\n1  2")
        #expect(glance([text, Item(id: "u", kind: .user, text: "Use *.go")]) == "You: Use *.go")
        #expect(glance([text, Item(id: "n", kind: .notice, text: "Signed out")]) == "Signed out")
        #expect(glance([step]) == nil)
        #expect(glance([]) == nil)
    }

    @Test func whatCannotBeSeenIsSpelledOutAndWhatIsLongIsCut() {
        #expect(glance([request(.init(ask: .command, title: "", command: "ls\u{202E}"))]) == #"Wants to run: ls\u{202E}"#)
        #expect(glance([Item(id: "m", kind: .text, text: "a&#8238;")]) == #"a\u{202E}"#)
        let long = String(repeating: "word ", count: 1000)
        #expect(glance([Item(id: "u", kind: .user, text: long)]) == "You: " + long.prefix(500) + "…")
        #expect(glance([request(.init(ask: .command, title: "", command: long))])?.hasSuffix("…") == true)
    }
}

#if os(macOS)
    /// Conversations outside their windows: on the home list and in the rail.
    @MainActor @Suite final class OutsideWindowsTests {
        private let app = AppModel(settings: Settings(UserDefaults(suiteName: UUID().uuidString)!))
        private let workspace: Workspace
        private let connections = Connections()
        private let router = InputRouter()
        private let screen = ListScreen()
        private let shown = Previewed()
        private let one = PaneRef(serverID: "s1", target: "default", paneID: "%1")
        private let two = PaneRef(serverID: "s1", target: "default", paneID: "%2")

        private final class Connections { var all: [PaneRef: RecordingConversation] = [:] }

        init() throws {
            app.settings.openPanes = [one, two]
            app.settings.conversationPanes = [one, two]
            let client = HubClient(
                address: try HubAddress(userInput: "http://localhost:1", allowLocalHTTP: true), tokens: MemoryTokenStore())
            workspace = Workspace(
                client: client, fleet: Fleet(client: client), states: SessionStates(), settings: app.settings
            ) { ref in
                TerminalSession(ref: ref, connection: RecordingConnection(), snapshot: { Data() }, refresh: {}, onState: { _ in })
            } makeConversation: { [connections] ref in
                let connection = RecordingConversation()
                connections.all[ref] = connection
                return ConversationSession(ref: ref, connection: connection, refresh: {})
            } onSeen: { _ in }
        }

        private func say(_ items: [Item], in ref: PaneRef) throws {
            let json = #"""
                {"t":"state","version":1,"agent":"claude","id":"a","folder":"/","model":"m","mode":"plan","status":"waiting",
                "since":0,"turns":0,"changes":0,"endedBecause":"","models":[],"modes":[],"commands":[],"tasks":[]}
                """#
            guard case .state(let state, _, _) = try #require(IncomingMessage(json)) else { return }
            connections.all[ref]?.onEvent?(.message(.state(state, items: items, earlier: false)))
        }

        private func request(_ request: Item.Request) -> Item { Item(id: "r", kind: .request, request: request) }

        private func command(_ command: String) -> Item {
            request(
                .init(
                    ask: .command, title: "Claude wants to run a command", command: command,
                    choices: [.init(id: "allow", label: "Allow \(command)", detail: "")]))
        }

        private func question(_ options: String..., several: Bool = false) -> Item.Question {
            .init(title: "", text: "Colour?", options: options.map { .init(label: $0, detail: "") }, several: several)
        }

        private func row(_ ref: PaneRef) -> SessionRow {
            let pane = Pane(id: ref.paneID, command: "claude", cwd: "/", width: 80, height: 24, conversation: .claude)
            let session = Session(
                name: "api\(ref.paneID)", target: ref.target, cwd: "/", command: "claude",
                windows: [Window(panes: [pane])], state: .blocked, sizedBy: 0)
            return SessionRow(server: ServerSummary(id: ref.serverID, name: "host"), session: session, pane: pane, paneCount: 1)
        }

        private func preview(_ ref: PaneRef) {
            workspace.preview = ref
            shown.row = row(ref)
        }

        private func showHome(_ items: [Item], armedAfter: Duration = .zero) async throws {
            shown.armedAfter = armedAfter
            preview(one)
            try say(items, in: one)
            screen.show(Home(app: app, workspace: workspace, shown: shown).environment(router).environment(SessionManager()))
            try await screen.rests()
        }

        private func works(_ button: String) -> Bool { screen.button(button)?.isAccessibilityEnabled?() == true }
        private func press(_ button: String) { _ = screen.button(button)?.accessibilityPerformPress?() }
        private func answers(_ ref: PaneRef) -> [OutgoingMessage] { connections.all[ref]!.sent.filter { $0.t == .answer } }

        // MARK: Home

        @Test func allowingAtHomeAnswersThatSession() async throws {
            try await showHome([command("make")])
            try await eventually { self.works("Allow make") }
            press("Allow make")
            #expect(answers(one) == [OutgoingMessage(.answer, id: "r", choice: "allow")])
            #expect(answers(two) == [])
        }

        @Test func aCardThatJustCameHomeTakesNoPress() async throws {
            try await showHome([command("make")], armedAfter: .seconds(60))
            #expect(screen.button("Allow make") != nil && !works("Allow make"))
            press("Allow make")
            #expect(answers(one) == [])
        }

        @Test func anotherSessionsCardWaitsAgainThoughItsRequestHasTheSameID() async throws {
            try await showHome([command("make")])
            try await eventually { self.works("Allow make") }
            try say([command("rm")], in: two)
            shown.armedAfter = .seconds(60)
            preview(two)
            try await eventually { self.screen.button("Allow rm") != nil }
            #expect(!works("Allow rm"))
            press("Allow rm")
            #expect(answers(one) + answers(two) == [])
        }

        @Test func oneQuestionIsAnsweredAtHome() async throws {
            try await showHome([request(.init(ask: .question, title: "Claude asks", questions: [question("Red", "Blue")]))])
            #expect(!screen.spoken.contains { $0.contains("message box") })
            try await eventually { self.works("Blue") }
            press("Blue")
            #expect(answers(one) == [OutgoingMessage(.answer, id: "r", answers: [["Blue"]])])
        }

        @Test func whatNeedsMoreThanAPressIsOnlyText() async throws {
            let allow = Item.Choice(id: "allow", label: "Yes", detail: "")
            for (ask, questions) in [
                (Item.Request.Ask.plan, []), (.question, [question("Red"), question("Red")]),
                (.question, [question("Red", several: true)]), (.question, [question()]),
            ] {
                let request = Item.Request(ask: ask, title: "Look at this", text: "Three columns", choices: [allow], questions: questions)
                try await showHome([self.request(request)])
                #expect(screen.spoken.contains { $0.hasPrefix("Look at this") }, "\(ask) \(questions)")
                #expect(screen.button("Yes") == nil && screen.button("Red") == nil && screen.button("Send") == nil)
            }
        }

        @Test func aRefusedAnswerSaysWhy() async throws {
            try await showHome([command("make")])
            try await eventually { self.works("Allow make") }
            press("Allow make")
            connections.all[one]?.onEvent?(.message(.refused(id: "r", reason: "Broken pipe")))
            try await eventually { self.screen.says("Broken pipe") && self.works("Allow make") }
        }

        @Test func commandReturnAllowsNothingAtHome() async throws {
            router.session = workspace.session(for: one)
            try await showHome([command("make")])
            try await eventually { self.works("Allow make") }
            _ = screen.pressCommandReturn()
            #expect(answers(one) == [])
        }

        // MARK: The rail

        @Test func theRailShowsWhatIsWaitingAsText() async throws {
            workspace.presentation = .wide
            workspace.show(one, as: .focus)
            try say([Item(id: "m", kind: .text, text: "Hello")], in: one)
            try say([command("make")], in: two)
            screen.show(FocusView(app: app, workspace: workspace, width: 1000).environment(router).environment(SessionManager()))
            try await eventually { self.screen.spoken.contains("Wants to run: make") }
            try say([Item(id: "m", kind: .text, text: "**Done**")], in: two)
            try await eventually { self.screen.spoken.contains("Done") }
        }
    }

    @MainActor @Observable private final class Previewed {
        var row: SessionRow?
        var armedAfter = Duration.zero
    }

    private struct Home: View {
        let app: AppModel
        let workspace: Workspace
        let shown: Previewed

        var body: some View {
            ScrollView {
                if let row = shown.row { HomePreview(app: app, workspace: workspace, row: row, armedAfter: shown.armedAfter) }
            }
        }
    }
#endif
