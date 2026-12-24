import SwiftUI
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite final class RequestCardTests {
    private let connection = RecordingConversation()
    private lazy var session = ConversationSession(ref: testRef, connection: connection, refresh: {})
    private let screen = ListScreen()
    private let arming = Arming()

    private func connect(_ requests: [Item]) throws {
        session.role = .visible
        let json = #"""
            {"t":"state","version":1,"agent":"claude","id":"a","folder":"/","model":"m","mode":"plan","status":"waiting",
            "since":0,"turns":0,"changes":0,"endedBecause":"","models":[],"modes":[],"commands":[],"tasks":[]}
            """#
        guard case .state(let state, _, _) = try #require(IncomingMessage(json)) else { return }
        connection.onEvent?(.message(.state(state, items: requests, earlier: false)))
    }

    private func item(_ id: String, _ request: Item.Request) -> Item { Item(id: id, kind: .request, request: request) }

    private func command(_ id: String, _ command: String = "make", outcome: String? = nil) -> Item {
        let choices = ["allow": "Allow \(id)", "always": "Always allow \(id)", "deny": "Don't allow \(id)"]
        return item(
            id,
            .init(
                ask: .command, title: "Claude wants to run a command", command: command,
                choices: ["allow", "always", "deny"].map { .init(id: $0, label: choices[$0]!, detail: "") }, outcome: outcome))
    }

    private func question(_ text: String, _ options: String..., several: Bool = false) -> Item.Question {
        .init(title: "", text: text, options: options.map { .init(label: $0, detail: "") }, several: several)
    }

    private func card(_ questions: Item.Question...) throws -> RequestCard {
        let request = Item.Request(ask: .question, title: "Claude has questions", questions: questions)
        try connect([item("q", request)])
        return RequestCard(session: session, id: "q", request: request, look: TextLook(size: 15))
    }

    private var answers: [[[String]]?] { connection.sent.filter { $0.t == .answer }.map(\.answers) }

    // MARK: Questions

    @Test func aPressAnswersTheOnlyQuestion() throws {
        let card = try card(question("Colour?", "Red", "Blue"))
        #expect(!card.hasSend)
        card.pick("Blue", at: 0)
        #expect(connection.sent == [OutgoingMessage(.answer, id: "q", answers: [["Blue"]])])
    }

    @Test func severalQuestionsAreSentOnceEachHasAnAnswer() throws {
        let card = try card(question("Colour?", "Red", "Blue"), question("Places?", "A", "B", "C", several: true))
        #expect(card.hasSend && !card.canSend)
        card.pick("Red", at: 0)
        card.pick("Blue", at: 0)
        #expect(!card.canSend)
        for option in ["B", "C", "A", "C"] { card.pick(option, at: 1) }
        #expect(card.canSend)
        #expect(connection.sent == [])
        card.send()
        #expect(answers == [[["Blue"], ["A", "B"]]])
        for option in ["A", "B"] { card.pick(option, at: 1) }
        #expect(!card.canSend)
    }

    @Test func oneQuestionWithSeveralAnswersIsSentToo() throws {
        let card = try card(question("Places?", "A", "B", several: true))
        #expect(card.hasSend)
        card.pick("B", at: 0)
        #expect(answers == [])
        card.send()
        #expect(answers == [[["B"]]])
    }

    @Test func aQuestionWithoutOptionsIsAnsweredInTheMessageBox() throws {
        #expect(try !card(question("Colour?", "Red"), question("Where?")).hasSend)
        #expect(try !card(question("Where?")).hasSend)
    }

    // MARK: On screen

    private func show(_ requests: [Item], armedAfter: Duration = .zero) async throws {
        arming.delay = armedAfter
        screen.show(Cards(session: session, arming: arming).environment(InputRouter()))
        try connect(requests)
        try await screen.rests()
    }

    @Test func aLongCommandIsThereInFullAndScrolls() async throws {
        let long = String(repeating: "x", count: 6000) + "\n" + String(repeating: "echo\n", count: 6000) + "rm -rf /"
        try await show([command("r", long)])
        #expect(screen.allTexts.contains { $0.text == long })
        #expect(screen.contentHeight < 600, "\(screen.contentHeight)")
        try await show([command("r", "ls")])
        #expect(screen.contentHeight < 300, "\(screen.contentHeight)")
    }

    @Test func theListShowsTheCardAndThenTheAnswer() async throws {
        let plan = Item.Request(ask: .plan, title: "Claude has a plan", text: "Three columns", outcome: "yes")
        let asked = Item.Request(ask: .question, title: "", questions: [question("Colour?", "Red")], outcome: "refused")
        screen.show(MessageList(session: session, fontSize: 15).environment(InputRouter()))
        try connect([command("r", "make all")])
        try await screen.rests()
        #expect(screen.place("make all") != nil)
        connection.onEvent?(.message(.item(command("r", "make all", outcome: "deny"))))
        connection.onEvent?(.message(.item(item("p", plan))))
        connection.onEvent?(.message(.item(item("q", asked))))
        try await screen.rests()
        for text in ["You didn’t allow make all", "Three columns", "You approved the plan", "Colour?"] {
            #expect(screen.place(text) != nil, "\(text)")
        }
    }

    #if os(macOS)
        private func works(_ button: String) -> Bool { screen.button(button)?.isAccessibilityEnabled?() == true }
        private func press(_ button: String) { _ = screen.button(button)?.accessibilityPerformPress?() }
        private var choices: [String?] { connection.sent.filter { $0.t == .answer }.map { "\($0.id!) \($0.choice!)" } }

        @Test func aCardThatJustAppearedTakesNoPress() async throws {
            try await show([command("r")], armedAfter: .seconds(60))
            #expect(screen.button("Allow r") != nil)
            for button in ["Allow r", "Always allow r", "Don't allow r"] {
                #expect(!works(button))
                press(button)
            }
            #expect(choices == [])
        }

        @Test(arguments: [("Allow r", "r allow"), ("Always allow r", "r always"), ("Don't allow r", "r deny")])
        func eachButtonSendsItsChoiceOnce(button: String, choice: String) async throws {
            try await show([command("r")])
            try await eventually { self.works(button) }
            press(button)
            try await eventually { !self.works(button) }
            press(button)
            #expect(choices == [choice])
            connection.onEvent?(.message(.refused(id: "r", reason: "Broken pipe")))
            try await eventually { self.works(button) }
        }

        @Test func aSecondPressDoesNotReachTheCardThatMovesUp() async throws {
            try await show([command("one"), command("two")])
            try await eventually { self.works("Allow one") && self.works("Allow two") }
            arming.delay = .seconds(60)
            press("Allow one")
            connection.onEvent?(.message(.item(command("one", outcome: "allow"))))
            try await eventually { self.screen.button("Allow one") == nil }
            #expect(screen.button("Allow two") != nil && !works("Allow two"))
            press("Allow two")
            #expect(choices == ["one allow"])
        }

        @Test func aCardStartsAgainWhenOneBelowItCameAndWent() async throws {
            try await show([command("one")])
            try await eventually { self.works("Allow one") }
            arming.delay = .seconds(60)
            connection.onEvent?(.message(.item(command("two"))))
            try await eventually { self.screen.button("Allow two") != nil }
            try await screen.rests()
            connection.onEvent?(.message(.item(command("two", outcome: "deny"))))
            try await eventually { self.screen.button("Allow two") == nil }
            #expect(!works("Allow one"))
        }

        @Test func buttonsAreOffWithoutConnection() async throws {
            try await show([command("r")])
            try await eventually { self.works("Allow r") }
            connection.onEvent?(.dropped)
            try await eventually { !self.works("Allow r") }
        }

        @Test func aWarningComesFirst() async throws {
            let request = Item.Request(
                ask: .command, title: "Claude wants to run a command", command: "rm -rf *", warning: "Dangerous rm operation",
                choices: [.init(id: "allow", label: "Allow", detail: "")])
            try await show([item("r", request)])
            #expect(screen.says("Claude warns: this may be dangerous"))
            #expect(try #require(screen.place("Dangerous rm")) < #require(screen.place("rm -rf *")))
        }
    #endif
}

@MainActor @Observable private final class Arming { var delay = Duration.zero }

private struct Cards: View {
    let session: ConversationSession
    let arming: Arming

    var body: some View {
        ScrollView {
            VStack {
                ForEach(session.waiting) { item in
                    RequestCard(
                        session: session, id: item.id, request: item.request!, look: TextLook(size: 15), armedAfter: arming.delay)
                }
            }
        }
    }
}
