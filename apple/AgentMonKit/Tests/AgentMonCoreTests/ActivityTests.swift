import Testing

@testable import AgentMonCore

private func step(
    _ verb: Item.Step.Verb, _ title: String, _ state: Item.Step.State = .done, id: String = ""
) -> Item {
    Item(id: id.isEmpty ? title : id, kind: .step, step: .init(verb: verb, title: title, state: state))
}

private func said(_ id: String, _ kind: Item.Kind = .text) -> Item { Item(id: id, kind: kind, text: id) }

private func request(_ id: String, _ ask: Item.Request.Ask, _ outcome: String?) -> Item {
    Item(id: id, kind: .request, request: .init(ask: ask, title: id, outcome: outcome))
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
    func anAnsweredApprovalIsAmongThem(ask: Item.Request.Ask) {
        #expect(shape(a, request("ask", ask, "allow"), b) == ["a: a ask b"])
        #expect(shape(request("ask", ask, "refused"), b) == ["ask", "b: b"])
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
