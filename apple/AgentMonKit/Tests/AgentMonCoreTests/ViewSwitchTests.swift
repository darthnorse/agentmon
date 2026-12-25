@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

@Suite struct ViewSwitchTests {
    private func row(
        _ command: String = "claude", conversation: Provider? = nil, canConverse: Bool? = nil, mode: String? = nil,
        programs: [Provider]? = [.claude, .codex], windows: [Int] = [1]
    ) -> SessionRow {
        let pane = Pane(id: "%1", command: command, cwd: "/", width: 80, height: 24, conversation: conversation)
        let session = Session(
            name: "api", target: "default", cwd: "/", command: command,
            windows: windows.map { Window(panes: Array(repeating: pane, count: $0)) },
            state: .unknown, sizedBy: 0, canConverse: canConverse, mode: mode)
        let server = ServerSummary(id: "s1", name: "host", conversations: programs)
        return SessionRow(server: server, session: session, pane: pane, paneCount: windows[0])
    }

    private func conversation(_ status: ConversationState.Status, tasks: Int = 0, id: String = "a") -> ConversationState {
        let old = ConversationState.Task(id: "old", kind: .shell, title: "t", started: 0, ended: 1, state: .done)
        return conversationState(status, id: id, tasks: runningTasks(tasks) + [old])
    }

    // MARK: What the menu offers

    @Test func aConversationOpensInATerminalOrRestarts() {
        #expect(viewChoices(row(conversation: .claude)) == [.terminal, .restart])
        #expect(viewChoices(row(conversation: .codex, canConverse: true)) == [.terminal, .restart])
    }

    @Test(arguments: [true, false, nil]) func aTerminalOfClaudeOrCodexOffersAConversation(canConverse: Bool?) {
        #expect(viewChoices(row(canConverse: canConverse)) == [.conversation])
        #expect(viewChoices(row("codex", canConverse: canConverse)) == [.conversation])
        #expect(viewChoices(row("bash", canConverse: canConverse)) == [])
        #expect(viewChoices(row(canConverse: canConverse, programs: nil)) == [], "a server without conversations")
    }

    @Test func aTerminalNeedsAMessageBeforeItIsAConversation() {
        for canConverse in [false, nil] {
            for state in SessionState.allCases {
                #expect(whyNot(.conversation, row(canConverse: canConverse), state, isSwitching: false) == "Send a message first")
            }
        }
        #expect(whyNot(.terminal, row(conversation: .claude), .idle, isSwitching: false) == nil)
        #expect(whyNot(.restart, row(conversation: .claude), .idle, isSwitching: false) == nil)
    }

    /// The host refuses it however many messages are sent.
    @Test(arguments: [true, false, nil]) func whatAMessageCannotHelpIsSaidFirst(canConverse: Bool?) {
        func reason(_ row: SessionRow) -> String? { whyNot(.conversation, row, .idle, isSwitching: false) }
        for windows in [[2], [1, 1]] {
            #expect(reason(row(canConverse: canConverse, windows: windows)) == "Not with more than one pane")
        }
        #expect(reason(row(canConverse: canConverse, programs: [.codex])) == "Claude was not found on this server")
        #expect(reason(row("codex", canConverse: canConverse, programs: [])) == "Codex was not found on this server")
        #expect(whyNot(.terminal, row(conversation: .claude, programs: [], windows: [2]), .idle, isSwitching: false) == nil)
    }

    @Test(arguments: [ViewChoice.terminal, .conversation, .restart]) func notWhileASessionIsSwitching(choice: ViewChoice) {
        let row = choice == .conversation ? row(canConverse: true) : row(conversation: .claude)
        #expect(whyNot(choice, row, .idle, isSwitching: true) == "Not while a session is switching")
    }

    @Test(arguments: [ViewChoice.terminal, .conversation, .restart]) func notWhileTheAgentWorksOrWaits(choice: ViewChoice) {
        let row = choice == .conversation ? row(canConverse: true) : row(conversation: .claude)
        #expect(whyNot(choice, row, .working, isSwitching: false) == "Not while it works")
        #expect(whyNot(choice, row, .blocked, isSwitching: false) == "Not while it waits for you")
        for state in [SessionState.done, .idle, .unknown] { #expect(whyNot(choice, row, state, isSwitching: false) == nil) }
    }

    // MARK: What is asked first

    private func ask(
        _ choice: ViewChoice, _ row: SessionRow, _ state: SessionState = .idle, _ conversation: ConversationState? = nil,
        unread: Int = 0
    ) -> ViewQuestion? {
        viewQuestion(choice, row, state: state, conversation: conversation, unread: unread)
    }

    private let lost = "Text typed but not sent in the terminal is lost. Commands and helpers still running in the background stop."

    @Test func leavingATerminalNamesTheModeItStartsIn() throws {
        let known = try #require(ask(.conversation, row(canConverse: true, mode: "Plans only")))
        #expect(known.title == "Open api as a conversation?")
        #expect(known.text == "\(lost) It starts in the mode “Plans only”.")
        #expect(known.button == "Open")
        #expect(!known.stop)
        #expect(ask(.conversation, row(canConverse: true))?.text == "\(lost) It starts in the mode that asks first.")
        #expect(ask(.conversation, row("codex", canConverse: true))?.text == "\(lost) It keeps the mode it last used.")
    }

    @Test func codexThatWasNotHeardOfMayBeWorking() throws {
        let question = try #require(ask(.conversation, row("codex", canConverse: true), .unknown))
        #expect(question.text == "Codex may be working. It stops. \(lost) It keeps the mode it last used.")
        #expect(question.button == "Stop and open")
        #expect(question.stop)
    }

    @Test(arguments: [ViewChoice.terminal, .restart]) func anIdleConversationIsNotAskedAbout(choice: ViewChoice) throws {
        for status in [ConversationState.Status.idle, .done, .ended] {
            #expect(ask(choice, row(conversation: .claude), .idle, conversation(status)) == nil)
        }
        #expect(ask(choice, row(conversation: .claude), .idle, conversation(.idle, id: "")) == nil)
    }

    @Test(arguments: [
        (.working, 0, "Claude is still working. It stops."),
        (.waiting, 0, "Claude is waiting for an answer. It stops."),
        (.working, 1, "Claude is still working, and 1 background task runs. They stop."),
        (.working, 2, "Claude is still working, and 2 background tasks run. They stop."),
        (.idle, 1, "1 background task runs. It stops."),
        (.done, 2, "2 background tasks run. They stop."),
    ] as [(ConversationState.Status, Int, String)])
    func whatStopsIsNamed(status: ConversationState.Status, tasks: Int, text: String) throws {
        let state = conversation(status, tasks: tasks)
        let open = try #require(ask(.terminal, row(conversation: .claude), .idle, state))
        #expect(open.title == "Open api in the terminal?")
        #expect(open.text == text)
        #expect(open.button == "Stop and open")
        #expect(open.stop)
        let restart = try #require(ask(.restart, row(conversation: .claude), .idle, state))
        #expect(restart.title == "Restart api?")
        #expect(restart.text == text)
        #expect(restart.button == "Stop and restart")
        #expect(restart.stop)
    }

    @Test func withNothingToContinueItSaysSo() {
        let question = ask(.terminal, row(conversation: .claude), .working, conversation(.working, id: ""))
        #expect(question?.text == "Claude is still working. It stops. This starts a new conversation, as there is none to continue yet.")
    }

    @Test func anUnreadMessageGoesBackToTheMessageBox() throws {
        let row = row(conversation: .claude), ended = conversation(.ended)
        let one = try #require(ask(.terminal, row, .idle, ended, unread: 1))
        #expect(one.text == "A message was not read yet. It goes back to the message box.")
        #expect(one.button == "Open")
        #expect(one.stop, "the host refuses otherwise")
        #expect(ask(.terminal, row, .idle, ended, unread: 2)?.text
            == "2 messages were not read yet. They go back to the message box.")
        #expect(ask(.terminal, row, .idle, conversation(.working), unread: 1)?.text
            == "Claude is still working. It stops. A message was not read yet. It goes back to the message box.")
    }

    @Test func aRestartSendsAnUnreadMessage() throws {
        let row = row(conversation: .claude)
        let one = try #require(ask(.restart, row, .idle, conversation(.idle), unread: 1))
        #expect(one.text == "A message was not read yet. It is sent after the restart.")
        #expect(one.button == "Restart")
        #expect(one.stop, "the host refuses otherwise")
        #expect(ask(.restart, row, .idle, conversation(.working), unread: 2)?.text
            == "Claude is still working. It stops. 2 messages were not read yet. They are sent after the restart.")
        #expect(ask(.restart, row, .idle, conversation(.ended), unread: 1) == nil, "nothing is left to stop")
    }
}
