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
    private let router = InputRouter()

    private func connect(_ requests: [Item]) {
        session.role = .visible
        connection.say(conversationState(.waiting), items: requests)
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

    private func card(_ questions: Item.Question...) -> RequestCard {
        let request = Item.Request(ask: .question, title: "Claude has questions", questions: questions)
        connect([item("q", request)])
        return RequestCard(session: session, id: "q", request: request, look: TextLook(size: 15))
    }

    private var answers: [[[String]]?] { connection.sent.filter { $0.t == .answer }.map(\.answers) }

    // MARK: Questions

    @Test func aPressAnswersTheOnlyQuestion() {
        let card = card(question("Colour?", "Red", "Blue"))
        #expect(!card.hasSend)
        card.pick("Blue", at: 0)
        #expect(connection.sent == [OutgoingMessage(.answer, id: "q", answers: [["Blue"]])])
    }

    @Test func severalQuestionsAreSentOnceEachHasAnAnswer() {
        let card = card(question("Colour?", "Red", "Blue"), question("Places?", "A", "B", "C", several: true))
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

    @Test func oneQuestionWithSeveralAnswersIsSentToo() {
        let card = card(question("Places?", "A", "B", several: true))
        #expect(card.hasSend)
        card.pick("B", at: 0)
        #expect(answers == [])
        card.send()
        #expect(answers == [[["B"]]])
    }

    @Test func aQuestionWithoutOptionsIsAnsweredInTheMessageBox() {
        #expect(!card(question("Colour?", "Red"), question("Where?")).hasSend)
        #expect(!card(question("Where?")).hasSend)
    }

    // MARK: On screen

    private func show(_ requests: [Item], armedAfter: Duration = .zero) async throws {
        arming.delay = armedAfter
        screen.show(Cards(session: session, arming: arming).environment(router))
        connect(requests)
        try await screen.rests()
    }

    /// Markdown leaves some of it out: where a link leads, its title, what is only
    /// referred to.
    @Test(arguments: [
        #"{"allowedPrompts":[{"prompt":"run tests[](/ (and any other command))","tool":"Bash"}]}"#,
        "[x]: / (then delete the backups)", "[^1]: note", "[a](https://a.example \"title\")", "[a](place)", "[](https://a.example/b)",
        "![a](place)", "![a](https://a.example \"title\")", "[a](https://a.example/b)", "| a |\n|---|\n| b | more than the head |",
        "```sh info\nls\n```", "<!-- comment -->", "a <!-- comment --> b", "<div hidden>", "a[^1]\n\n[^1]: The note", "a\\\nb",
        "~~struck~~", "&#83;ome", "```\n" + String(repeating: "x", count: 5000) + "end\n```",
    ]) func allOfAPlanIsOnItsCard(text: String) async throws {
        try await show([item("p", .init(ask: .plan, title: "Claude has a plan", text: text))])
        #expect(screen.allTexts.contains { $0.text == text }, "\(screen.allTexts.map { $0.text.suffix(80) })")
    }

    @Test func aLongCommandIsThereInFullAndScrolls() async throws {
        let long = String(repeating: "x", count: 6000) + "\n" + String(repeating: "echo\n", count: 4900) + "rm -rf /"
        try await show([command("r", long)])
        #expect(screen.allTexts.contains { $0.text == long })
        #expect(screen.contentHeight < 600, "\(screen.contentHeight)")
        try await show([command("r", "ls")])
        #expect(screen.contentHeight < 300, "\(screen.contentHeight)")
    }

    private func tooLong(_ ask: Item.Request.Ask = .command) -> Item {
        var item = command("r", "echo first\n" + String(repeating: "echo\n", count: 6000) + "rm -rf /")
        if ask == .edit {
            item.request = .init(
                ask: ask, title: "Claude wants to write files",
                changes: (0..<200).map { .init(path: "\($0).go", diff: "+first \($0)\n") }, choices: item.request!.choices)
        }
        return item
    }

    /// Nothing is allowed that could not be read in full.
    @Test(arguments: [Item.Request.Ask.command, .edit]) func whatIsTooLongToShowCanOnlyBeRefused(ask: Item.Request.Ask) async throws {
        let item = tooLong(ask)
        try await show([item])
        #expect(screen.place(ask == .edit ? "+first 0" : "echo first") != nil, "its beginning")
        #expect(screen.allTexts.map(\.text.count).reduce(0, +) < 10_000)
        #expect(screen.place("This is too long to show here in full, so it can’t be allowed here.") != nil)
        #expect(session.waiting == [item])
        #expect(session.allowable == nil)
        #if os(macOS)
            #expect(screen.button("Allow r") == nil && screen.button("Always allow r") == nil)
            try await eventually { self.works("Don't allow r") }
            press("Don't allow r")
            #expect(choices == ["r deny"])
        #endif
        #expect(try #require(answered(item, "deny").answer).count < 6000)
    }

    @Test func aPlanThatIsTooLongCanOnlyBeSentBack() async throws {
        let choices = ["edits", "ask", "yes", "keep"].map { Item.Choice(id: $0, label: $0, detail: "") }
        try await show([item("p", .init(ask: .plan, title: "", text: String(repeating: "- step\n", count: 6000), choices: choices))])
        #expect(screen.place("This is too long to show here in full") != nil)
        #if os(macOS)
            #expect(choices.map(\.label).filter { screen.button($0) != nil } == ["keep"])
        #endif
    }

    private func answered(_ item: Item, _ outcome: String) -> Item.Request {
        var request = item.request!
        request.outcome = outcome
        return request
    }

    @Test func aRequestOfAnUnknownKindKeepsItsCard() async throws {
        let choices = [Item.Choice(id: "allow", label: "Allow", detail: "")]
        try await show([item("r", .init(ask: .unknown, title: "Claude wants something new", command: "new", choices: choices))])
        #expect(screen.place("new") != nil)
        #if os(macOS)
            #expect(screen.button("Allow") != nil)
        #endif
    }

    @Test func aCommandThatIsCutSaysSo() async throws {
        var cut: Set<Bool> = []
        for lines in 11...15 {
            try await show([command("r", (1...lines).map { "echo \($0)" }.joined(separator: "\n"))])
            let text = try #require(screen.allTexts.first { $0.text.hasPrefix("echo 1\n") })
            let isCut = text.bottom - text.top > 240
            #expect((screen.place("Scroll to see all of it") != nil) == isCut, "\(lines) lines, \(text.bottom - text.top)")
            cut.insert(isCut)
        }
        #expect(cut == [true, false])
    }

    @Test func aLongLineOfADiffWrapsAndCounts() async throws {
        func edit(_ words: Int) -> Item {
            let diff = "@@ -1 +1 @@\n+" + String(repeating: "word ", count: words) + "end"
            return item("r", .init(ask: .edit, title: "Claude wants to change a file", changes: [.init(path: "a.go", diff: diff)]))
        }
        try await show([edit(3)])
        #expect(screen.place("Scroll to see all of it") == nil)
        try await show([edit(2000)])
        let diff = try #require(screen.allTexts.first { $0.text.hasPrefix("@@") })
        #expect(diff.text.hasSuffix("word end"))
        #expect(diff.right <= 500 && diff.bottom - diff.top > 1000)
        #expect(screen.place("Scroll to see all of it") != nil)
    }

    @Test func aCardSaysThatItsOrderMayDiffer() async throws {
        let note = "Contains right-to-left text."
        func ask(command: String? = nil, path: String = "a", diff: String = "", detail: String = "") -> Item {
            item(
                "r",
                .init(
                    ask: .command, title: "", command: command, changes: [.init(path: path, diff: diff)], text: "שלום",
                    warning: "Dangerous", choices: [.init(id: "allow", label: "Allow", detail: detail)]))
        }
        for request in [ask(command: "cat א > ב"), ask(path: "ש/main.go"), ask(diff: "+א"), ask(detail: "cat א")] {
            try await show([request])
            #expect(try #require(screen.place(note)) > #require(screen.place("Dangerous")))
        }
        for request in [ask(command: "ls -la > a"), ask(command: "echo 👩‍💻"), ask(diff: "+a", detail: "ls *")] {
            try await show([request])
            #expect(screen.place(note) == nil)
        }
    }

    @Test func aWarningStandsBelowTheCommand() async throws {
        try await show([dangerous])
        #expect(try #require(screen.place("Dangerous rm")) > #require(screen.place("rm -rf *")))
    }

    private var dangerous: Item {
        item(
            "r",
            .init(
                ask: .command, title: "Claude wants to run a command", command: "rm -rf *", text: "Empty the folder",
                warning: "Dangerous rm operation", choices: [.init(id: "allow", label: "Allow", detail: "")]))
    }

    @Test func onlyThePlainAllowIsLight() {
        func light(_ ids: String..., warning: String? = nil) -> [String] {
            let request = Item.Request(
                ask: .command, title: "", warning: warning, choices: ids.map { .init(id: $0, label: "", detail: "") })
            let card = RequestCard(session: session, id: "r", request: request, look: TextLook(size: 15))
            return request.choices.filter(card.isLight).map(\.id)
        }
        #expect(light("allow", "always", "deny") == ["allow"])
        #expect(light("always", "allow") == ["allow"])
        #expect(light("always", "deny") == [])
        #expect(light("allow", "deny", warning: "Dangerous") == [])
    }

    private let mark = "\u{202E}"

    /// With a mark that turns the direction in everything the agent wrote.
    private var marked: [Item] {
        let choice = Item.Choice(id: "allow", label: "Allow\(mark)", detail: "all\(mark)")
        let options = [Item.Option(label: "Red\(mark)", detail: "bright\(mark)")]
        let change = Item.Change(path: "a\(mark).go", diff: "@@ -1 +1 @@\n-a\(mark)\n+b\n")
        func questions(_ count: Int) -> [Item.Question] {
            [.init(title: "", text: "Colour\(mark)", options: options, several: false)]
                + (1..<count).map { _ in .init(title: "", text: "Why\(mark)", options: [], several: false) }
        }
        return [
            item(
                "1",
                .init(
                    ask: .command, title: "Run\(mark)", command: "ls\(mark)", changes: [change], text: "Why\(mark)",
                    warning: "Danger\(mark)", choices: [choice])),
            item("2", .init(ask: .plan, title: "Plan", text: "Do\(mark) &#8238;\n\n```\nls\(mark)\n```\n\n| a |\n|---|\n| &#8238; |", choices: [choice])),
            item("3", .init(ask: .question, title: "Ask", questions: questions(1))),
            item("4", .init(ask: .question, title: "Ask", questions: questions(2))),
        ]
    }

    @Test func nothingOnACardIsShownInAnotherOrder() async throws {
        try await show(marked)
        #expect(screen.allTexts.contains { $0.text == #"ls\u{202E}"# })
        #expect(screen.allTexts.filter { $0.text.contains(mark) }.map(\.text) == [])
        #if os(macOS)
            #expect(screen.button(#"Allow\u{202E}, all\u{202E}"#) != nil)
            #expect(screen.spoken.filter { $0.contains(mark) } == [])
        #endif
    }

    @Test func norInTheListAfterwards() async throws {
        screen.show(MessageList(session: session, fontSize: 15).environment(InputRouter()))
        let step = Item(
            id: "s", kind: .step,
            step: .init(verb: .run, title: "ls\(mark)", state: .done, changes: [.init(path: "a\(mark)", diff: "+b\(mark)")]))
        session.opened = ["s"]
        connect(
            marked.map { waiting in
                var request = waiting.request!
                request.outcome = request.ask == .question ? "answered" : "deny"
                request.answers = [["Red\(mark)"]]
                return item(waiting.id, request)
            } + [step])
        try await screen.rests()
        #expect(screen.allTexts.contains { $0.text.contains(#"\u{202E}"#) })
        #expect(screen.allTexts.filter { $0.text.contains(mark) }.map(\.text) == [])
    }

    @Test func theAnswerHasTheOptionAsItCame() {
        let card = card(question("Colour?", "Red\(mark)"))
        card.pick("Red\(mark)", at: 0)
        #expect(answers == [[["Red\(mark)"]]])
    }

    @Test func theListShowsTheCardAndThenTheAnswer() async throws {
        let plan = Item.Request(ask: .plan, title: "Claude has a plan", text: "Three columns", outcome: "yes")
        let asked = Item.Request(ask: .question, title: "", questions: [question("Colour?", "Red")], outcome: "refused")
        screen.show(MessageList(session: session, fontSize: 15).environment(InputRouter()))
        connect([command("r", "make all")])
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

        private func serve() throws -> Workspace {
            let workspace = try Workspace.holding(.conversation(session))
            router.serve(workspace)
            return workspace
        }

        @Test func commandReturnAllowsOnlyWhatIsOnScreen() async throws {
            let workspace = try serve()
            defer { withExtendedLifetime(workspace) {} }
            arming.above = 2000
            try await show([command("r")])
            try await eventually { self.works("Allow r") }
            _ = screen.pressCommandReturn()
            #expect(choices == [], "it is below the edge")
            arming.position.scrollTo(edge: .bottom)
            try await screen.rests()
            #expect(screen.pressCommandReturn())
            #expect(choices == ["r allow"])
        }

        @Test func commandReturnAllowsTheFirstOnceItWorks() async throws {
            let workspace = try serve()
            defer { withExtendedLifetime(workspace) {} }
            try await show([command("one"), command("two")], armedAfter: .seconds(60))
            _ = screen.pressCommandReturn()
            #expect(choices == [])
            arming.delay = .zero
            try await show([command("one"), command("two")])
            try await eventually { self.works("Allow one") }
            #expect(screen.pressCommandReturn())
            #expect(choices == ["one allow"])
            try await eventually { !self.works("Allow one") }
            _ = screen.pressCommandReturn()
            #expect(choices == ["one allow"], "the next one has to be read first")
        }

        private func showConversation(_ status: ConversationState.Status, _ items: [Item]) async throws {
            screen.show(MessageList(session: session, fontSize: 15).environment(router))
            screen.orderBack()
            tell(status, items)
            try await screen.rests()
        }

        private func tell(_ status: ConversationState.Status, _ items: [Item]?) {
            session.role = .active
            connection.say(conversationState(status, tasks: runningTasks(1)), items: items)
        }

        @Test func theListOfTasksClosesForANewRequest() async throws {
            defer { screen.close() }
            try await showConversation(.working, [Item(id: "m", kind: .text, text: "Hello")])
            press("Working · 1 running task")
            try await eventually { self.screen.popover != nil }
            connection.onEvent?(.message(.item(command("r"))))
            tell(.waiting, nil)
            try await eventually { self.screen.popover == nil }
        }

        @Test func commandReturnAllowsNothingUnderTheListOfTasks() async throws {
            let workspace = try serve()
            defer { withExtendedLifetime(workspace) { screen.close() } }
            try await showConversation(.waiting, [command("r")])
            try await eventually { self.works("Allow r") }
            press("1 running task")
            try await eventually { self.screen.popover != nil }
            try await screen.rests()
            _ = screen.pressCommandReturn()
            #expect(choices == [])
            #expect(screen.popover != nil)
        }

        @Test func commandReturnAllowsNothingDangerousOrInAnotherWindow() async throws {
            let workspace = try serve()
            try await show([dangerous])
            try await eventually { self.works("Allow") }
            _ = screen.pressCommandReturn()
            workspace.close(testRef)
            #expect(router.session == nil)
            try await show([command("r")])
            try await eventually { self.works("Allow r") }
            _ = screen.pressCommandReturn()
            #expect(choices == [])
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

        @Test func aWarningIsReadFirst() async throws {
            try await show([dangerous])
            let spoken = screen.spoken
            let first = try #require(spoken.firstIndex { $0.contains("Claude warns: this may be dangerous") })
            let second = try #require(spoken.firstIndex { $0.contains("Dangerous rm") })
            #expect(first < second)
            for text in ["Claude wants to run a command", "Empty the folder", "rm -rf *", "Allow"] {
                #expect(try #require(spoken.firstIndex(of: text)) > second, "\(text)")
            }
        }

        /// Two lines are no higher than a button with one on a Mac, and three buttons
        /// that share the width equally would need three here.
        @Test func choicesStandSideBySideOnlyIfNoneWraps() async throws {
            let labels = ["Allow", "Always", "Don't allow it now or later, or ever at all in this project"]
            let request = Item.Request(ask: .command, title: "", choices: labels.map { .init(id: $0, label: $0, detail: "") })
            var isBeside: Set<Bool> = []
            for width in [400.0, 500, 550, 1100] {
                arming.width = width
                try await show([item("r", request)])
                let frames = labels.compactMap { screen.button($0)?.accessibilityFrame?() }
                try #require(frames.count == 3)
                #expect(frames.allSatisfy { $0.height == 44 && abs($0.width - frames[0].width) < 1.5 }, "\(width): \(frames)")
                isBeside.insert(frames[0].minY == frames[2].minY)
            }
            #expect(isBeside == [true, false])
        }
    #endif
}

@MainActor @Observable private final class Arming {
    var delay = Duration.zero
    var width: CGFloat?
    /// What there is to read before the cards.
    var above: CGFloat = 0
    var position = ScrollPosition()
}

private struct Cards: View {
    let session: ConversationSession
    @Bindable var arming: Arming

    var body: some View {
        ScrollView {
            VStack {
                Color.clear.frame(height: arming.above)
                ForEach(session.waiting) { item in
                    RequestCard(
                        session: session, id: item.id, request: item.request!, look: TextLook(size: 15), armedAfter: arming.delay)
                }
            }
            .frame(width: arming.width)
        }
        .scrollPosition($arming.position)
    }
}
