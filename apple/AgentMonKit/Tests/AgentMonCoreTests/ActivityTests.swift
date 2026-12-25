import Testing

@testable import AgentMonCore

private func step(
    _ verb: Item.Step.Verb, _ title: String, _ state: Item.Step.State = .done, id: String = "", paths: [String] = []
) -> Item {
    Item(
        id: id.isEmpty ? title : id, kind: .step,
        step: .init(verb: verb, title: title, state: state, changes: paths.map { .init(path: $0, diff: "") }))
}

private func said(_ id: String, _ kind: Item.Kind = .text) -> Item { Item(id: id, kind: kind, text: id) }

private func request(
    _ id: String, _ ask: Item.Request.Ask, _ outcome: String?, command: String? = nil, paths: [String] = []
) -> Item {
    Item(
        id: id, kind: .request,
        request: .init(
            ask: ask, title: id, command: command, changes: paths.map { .init(path: $0, diff: "") }, outcome: outcome))
}

@Suite struct FoldingTests {
    private func shape(_ items: Item...) -> [String] {
        entries(items).map {
            switch $0 {
            case .message(let item): item.id
            case .activity(let id, let items): "\(id): " + items.map(\.id).joined(separator: " ")
            }
        }
    }

    private let a = step(.read, "a"), b = step(.edit, "b"), c = step(.run, "c")

    @Test func consecutiveStepsAreOne() {
        #expect(shape(a, b, c) == ["a: a b c"])
        #expect(shape() == [])
    }

    @Test func aMessageEndsThem() {
        #expect(shape(a, said("hi"), b, c) == ["a: a", "hi", "b: b c"])
        #expect(shape(said("go", .user), a, said("Stopped", .notice), b) == ["go", "a: a", "Stopped", "b: b"])
    }

    @Test(arguments: [Item.Request.Ask.command, .edit, .tool, .question, .plan])
    func anOpenRequestEndsThem(ask: Item.Request.Ask) {
        #expect(shape(a, request("ask", ask, nil), b) == ["a: a", "ask", "b: b"])
    }

    @Test(arguments: [Item.Request.Ask.command, .edit, .tool])
    func whatWasAllowedIsAmongThem(ask: Item.Request.Ask) {
        #expect(shape(a, request("ask", ask, "allow"), b) == ["a: a ask b"])
        #expect(shape(a, request("ask", ask, "always"), b) == ["a: a ask b"])
        #expect(shape(request("ask", ask, "allow"), b) == ["ask", "b: b"])
    }

    @Test(arguments: [Item.Request.Ask.command, .edit, .tool], ["deny", "refused", "cancelled", "something new"])
    func whatWasNotAllowedIsAMessage(ask: Item.Request.Ask, outcome: String) {
        #expect(shape(a, request("ask", ask, outcome), b) == ["a: a", "ask", "b: b"])
    }

    @Test(arguments: [Item.Step.State.failed, .running], ["deny", "refused", "cancelled"])
    func whatWasRefusedIsNotAmongWhatWasDone(state: Item.Step.State, outcome: String) {
        let rm = step(.run, "rm -rf build", state)
        let ask = request("ask", .command, outcome, command: "rm -rf build")
        #expect(shape(rm, ask) == ["ask"])
        #expect(shape(a, rm, ask, b) == ["a: a", "ask", "b: b"])
        #expect(shape(a, rm, b, ask) == ["a: a b", "ask"])
        #expect(shape(a, rm, request("ask", .command, "allow", command: "rm -rf build")) == ["a: a rm -rf build ask"])
    }

    /// The card shows it.
    @Test func whatWaitsToBeAllowedIsNotAmongWhatRuns() {
        let running = step(.run, "make", .running, id: "running")
        #expect(shape(a, running, request("ask", .command, nil, command: "make")) == ["a: a", "ask"])
        #expect(shape(a, running, request("ask", .command, nil, command: "ls")) == ["a: a running", "ask"])
        #expect(shape(a, running, request("ask", .command, "allow", command: "make")) == ["a: a running ask"])
        let failed = step(.run, "make", .failed, id: "failed")
        #expect(shape(failed, request("ask", .command, nil, command: "make")) == ["failed: failed", "ask"])
        #expect(shape(failed, running, request("ask", .command, nil, command: "make")) == ["failed: failed", "ask"])
    }

    @Test func onlyTheStepThatWasRefusedIsLeftOut() {
        let ask = request("ask", .command, "deny", command: "make")
        let ran = step(.run, "make", .failed, id: "ran"), refused = step(.run, "make", .failed, id: "refused")
        #expect(shape(ran, refused, ask) == ["ran: ran", "ask"])
        #expect(shape(step(.run, "make", .done, id: "ran"), ask) == ["ran: ran", "ask"])
        #expect(shape(step(.run, "make all", .failed), ask) == ["make all: make all", "ask"])
        #expect(shape(ran, refused, ask, request("again", .command, "deny", command: "make")) == ["ask", "again"])
    }

    /// The host lists a message that was sent while the agent works after the steps
    /// that wait then.
    @Test func aMessageInBetweenDoesNotHideWhatWasRefused() {
        let rm = step(.run, "rm -rf build", .failed)
        let allowed = request("allowed", .command, "allow", command: "make")
        let ask = request("ask", .command, "deny", command: "rm -rf build")
        #expect(
            shape(step(.run, "make"), rm, allowed, said("wait", .user), ask) == ["make: make allowed", "wait", "ask"])
        #expect(summary([step(.run, "make"), allowed]) == "Ran make")
    }

    /// The host lists what a helper asks for, but not its steps.
    @Test func whatFailedWithAnExitCodeDidRun() {
        var own = step(.run, "make", .failed, id: "own")
        own.step?.output = "Exit code 2\nmake: *** No rule"
        #expect(shape(own, said("hi"), request("ask", .command, "deny", command: "make")) == ["own: own", "hi", "ask"])
        own.step?.output = "Exit was refused"
        #expect(shape(own, said("hi"), request("ask", .command, "deny", command: "make")) == ["hi", "ask"])
    }

    /// Each took more than ten times as long when it grew with the square of the steps, or
    /// with the size of what a refused tool was given.
    @Test func aLongConversationIsFoldedQuickly() {
        let steps = (0..<10_000).map { step(.run, "make \($0)") }
        let input = #"{"text":"\#(String(repeating: "x", count: 100_000))"}"#
        let refused = (0..<5).map { request("Use \($0)", .tool, "deny", command: input) }
        for items in [steps, steps.suffix(1000) + refused] {
            let time = ContinuousClock().measure { _ = entries(items) }
            #expect(time < .seconds(1), "\(time)")
        }
    }

    @Test func theSameCommandCanBeRefusedTwice() {
        func rm(_ id: String) -> Item { step(.run, "rm", .failed, id: id) }
        func ask(_ id: String) -> Item { request(id, .command, "deny", command: "rm") }
        #expect(shape(rm("1"), ask("a"), said("no", .user), rm("2"), ask("b")) == ["a", "no", "b"])
        #expect(shape(rm("1"), rm("2"), ask("a"), said("no", .user), ask("b")) == ["a", "no", "b"])
    }

    @Test func refusedEditsAndToolsAreRecognised() {
        #expect(shape(step(.edit, "a.go", .failed), request("ask", .edit, "deny", paths: ["/x/a.go"])) == ["ask"])
        #expect(
            shape(step(.edit, "a.go, b.go", .failed), request("ask", .edit, "deny", paths: ["a.go", "/x/b.go"])) == ["ask"])
        #expect(shape(step(.edit, "b.go", .failed), request("ask", .edit, "deny", paths: ["a.go"])) == ["b.go: b.go", "ask"])
        let fetch = request("Claude wants to use WebFetch", .tool, "deny", command: #"{"url": "https://a.example/\"x"}"#)
        #expect(shape(step(.web, #"https://a.example/"x"#, .failed), fetch) == [fetch.id])
        let read = request("Claude wants to use Read", .tool, "deny", command: #"{"file_path": "/etc/passwd"}"#)
        #expect(shape(step(.read, "passwd", .failed), read) == [read.id])
        let other = request("Claude wants to use Skill", .tool, "deny", command: "{}")
        #expect(shape(step(.other, "Skill", .failed), other) == [other.id])
        // Codex names the file that a command reads.
        let cat = request("ask", .command, "deny", command: "cat secret.txt")
        #expect(shape(step(.read, "secret.txt", .failed), cat) == ["ask"])
    }

    @Test func theAnswerSaysWhatItWasAbout() {
        func answer(_ item: Item) -> String? { item.request?.answer }
        let command = "rm -rf build &&\n  make"
        #expect(answer(request("ask", .command, "allow", command: command)) == "You allowed \(command)")
        #expect(answer(request("ask", .command, "always", command: "ls")) == "You allowed ls")
        #expect(answer(request("ask", .command, "deny", command: "ls")) == "You didn’t allow ls")
        #expect(answer(request("ask", .command, "refused", command: "ls")) == "You didn’t allow ls")
        #expect(answer(request("ask", .command, "cancelled", command: "ls")) == "Withdrawn before you allowed ls")
        #expect(answer(request("ask", .edit, "allow", paths: ["/x/a.go", "b.go"])) == "You allowed changes to /x/a.go, b.go")
        #expect(
            answer(request("Claude wants to use WebFetch", .tool, "deny", command: "{}"))
                == "You didn’t allow this: Claude wants to use WebFetch\n{}")
        #expect(answer(request("ask", .command, nil, command: "ls")) == nil)
    }

    @Test func aWiderAnswerSaysHowFarItReaches() {
        func answer(_ choice: Item.Choice) -> String? {
            Item.Request(ask: .command, title: "", command: "npm view a", choices: [choice], outcome: "always").answer
        }
        #expect(
            answer(.init(id: "always", label: "Always allow in this project", detail: "npm view *"))
                == "You allowed npm view a\nAlways allow in this project: npm view *")
        #expect(
            answer(.init(id: "always", label: "Allow all edits in this conversation", detail: ""))
                == "You allowed npm view a\nAllow all edits in this conversation")
    }

    @Test(arguments: [
        ("edits", "You approved the plan"), ("ask", "You approved the plan"), ("yes", "You approved the plan"),
        ("keep", "You asked for more planning"), ("cancelled", "Stopped"), ("refused", nil), ("something new", nil), (nil, nil),
    ])
    func theAnswerToAPlan(outcome: String?, answer: String?) {
        #expect(request("ask", .plan, outcome).request?.answer == answer)
    }

    @Test func theAnswerToQuestions() {
        func answer(_ outcome: String?, _ answers: [[String]] = []) -> String? {
            Item.Request(ask: .question, title: "", outcome: outcome, answers: answers).answer
        }
        #expect(answer("answered", [["Blue"]]) == "You answered: Blue")
        #expect(answer("answered", [["Blue"], ["Home", "Menu"]]) == "You answered: Blue; Home, Menu")
        #expect(answer("cancelled") == "Stopped")
        #expect(answer("refused") == nil)
        #expect(answer(nil) == nil)
    }

    @Test(arguments: [Item.Request.Ask.question, .plan])
    func whatTheOwnerAnsweredIsAMessage(ask: Item.Request.Ask) {
        #expect(shape(a, request("ask", ask, "answered"), b) == ["a: a", "ask", "b: b"])
    }

    @Test func itKeepsItsIdWhileItGrows() {
        #expect(entries([a]).map(\.id) == ["a"])
        #expect(entries([a, b, c]).map(\.id) == ["a"])
        #expect(entries([said("hi"), a]).map(\.id) == ["hi", "a"])
    }
}

@Suite struct SummaryTests {
    @Test func theTable() {
        #expect(
            summary([step(.read, "a"), step(.read, "b"), step(.read, "c"), step(.edit, "brief.md")])
                == "Read 3 files, edited brief.md")
        #expect(summary([step(.read, "a.go")]) == "Read a.go")
        #expect(summary([step(.run, "ls"), step(.run, "pwd")]) == "Ran 2 commands")
        #expect(summary([step(.run, "go test ./...")]) == "Ran go test ./...")
        #expect(summary([step(.search, "two"), step(.web, "swift")]) == "Searched the code, searched the web")
        #expect(summary([step(.helper, "2 helpers")]) == "Started 2 helpers")
        #expect(summary([step(.run, "go test ./...", .failed)]) == "Ran go test ./... (failed)")
        #expect(summary([step(.edit, "brief.md"), step(.edit, "brief.md")]) == "Edited brief.md")
    }

    @Test func whatIsDoneAgainCounts() {
        #expect(summary([step(.run, "make"), step(.run, "make")]) == "Ran 2 commands")
        #expect(summary([step(.search, "a"), step(.search, "b")]) == "Searched the code")
        #expect(summary([step(.helper, "1 helper"), step(.helper, "2 helpers")]) == "Started 3 helpers")
    }

    @Test func theSameKindIsNamedOnce() {
        #expect(
            summary([step(.read, "a"), step(.edit, "b"), step(.read, "c"), step(.edit, "b")]) == "Read 2 files, edited b")
    }

    @Test func oneStepCanEditSeveralFiles() {
        #expect(summary([step(.edit, "a.go, b.go"), step(.edit, "b.go")]) == "Edited 2 files")
    }

    @Test func filesWithOneNameAreToldApartByTheirPaths() {
        #expect(
            summary([step(.edit, "index.ts", paths: ["/a/index.ts"]), step(.edit, "index.ts", paths: ["/b/index.ts"])])
                == "Edited 2 files")
        #expect(summary([step(.edit, "index.ts, index.ts", paths: ["/a/index.ts", "/b/index.ts"])]) == "Edited 2 files")
        #expect(
            summary([step(.edit, "a.go", .failed), step(.edit, "a.go", paths: ["/x/a.go"])]) == "Edited a.go")
        #expect(
            summary([step(.edit, "a.go", paths: ["/x/a.go"]), step(.edit, "a.go", .failed)]) == "Edited a.go (failed)")
    }

    @Test func aFailureShowsAlsoInItsMark() {
        #expect(!hasFailed([step(.run, "a"), step(.read, "b")]))
        #expect(hasFailed([step(.run, "a"), step(.run, "b", .failed)]))
        #expect(!hasFailed([step(.edit, "a", .failed), step(.edit, "a")]))
        #expect(!hasFailed([step(.run, "a", .running)]))
    }

    @Test func otherTools() {
        #expect(summary([step(.other, "github: create_issue")]) == "Used github: create_issue")
        #expect(summary([step(.other, "image"), step(.other, "Skill")]) == "Used 2 tools")
    }

    @Test func failures() {
        #expect(summary([step(.run, "a"), step(.run, "b", .failed), step(.run, "c")]) == "Ran 3 commands (1 failed)")
        #expect(summary([step(.read, "a", .failed), step(.run, "b")]) == "Read a (failed), ran b")
        #expect(summary([step(.edit, "a", .failed), step(.edit, "a")]) == "Edited a")
        #expect(summary([step(.edit, "a"), step(.edit, "a", .failed)]) == "Edited a (failed)")
    }

    @Test(arguments: [
        (Item.Step.Verb.read, "Reading x"), (.edit, "Editing x"), (.run, "Running x"), (.search, "Searching the code"),
        (.web, "Searching the web"), (.helper, "Started x"), (.other, "Using x"),
    ])
    func whatGoesOnIsNotSaidToBeDone(verb: Item.Step.Verb, line: String) {
        #expect(summary([step(verb, "x", .running)]) == line)
    }

    @Test func whatGoesOnComesLast() {
        #expect(
            summary([step(.run, "a"), step(.run, "make", .running), step(.read, "b")]) == "Ran a, read b, running make")
    }

    /// The host has it as running until it is allowed.
    @Test(arguments: [nil, "deny", "refused"]) func whatWasNotAllowedIsNotWhatGoesOn(outcome: String?) {
        let asked = [step(.run, "rm -rf /", .running), request("ask", .command, outcome, command: "rm -rf /")]
        #expect(doing(asked) == nil)
        #expect(doing([step(.run, "make", .running)] + asked) == "Running make")
    }

    @Test func aLongCommandLeavesRoomForTheRest() {
        let line = summary([step(.run, "cat <<EOF\n" + String(repeating: "x ", count: 500), .failed), step(.read, "a")])
        #expect(line.hasPrefix("Ran cat <<EOF x x"))
        #expect(line.hasSuffix("… (failed), read a"))
        #expect(line.count < 100)
    }

    @Test func anAnswerAmongTheStepsIsNotCounted() {
        #expect(summary([step(.run, "ls"), request("ask", .command, "allow")]) == "Ran ls")
    }
}
