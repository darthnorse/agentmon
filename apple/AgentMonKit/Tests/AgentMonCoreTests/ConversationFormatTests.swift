@testable import AgentMonCore
import Foundation
import Testing

@Suite struct ConversationFormatTests {
    @Test func theFirstStateHasTheItems() throws {
        guard case .state(let state, let items?, let earlier) = IncomingMessage(Sample.firstState) else {
            throw NotUnderstood()
        }
        #expect(state.agent == "claude")
        #expect(state.id == "ffe0c115-977a-4e9f-b983-b2481f42e9ff")
        #expect(state.model == "claude-standin")
        #expect(state.mode == "default")
        #expect(state.status == .waiting)
        #expect(state.models[1] == .init(id: "opus", name: "Opus", detail: "For hard work"))
        #expect(state.modes.filter(\.unsafe).map(\.id) == ["bypassPermissions"])
        #expect(state.commands[0] == Command(name: "compact", detail: "Shorten the conversation", hint: "[instructions]"))
        #expect(state.tasks == [])
        #expect(items.map(\.kind) == [.user, .text, .step, .request])
        #expect(items.map(\.isWaiting) == [false, false, false, true])
        #expect(items[2].step == Item.Step(verb: .run, title: "npm view left-pad version", state: .running))
        #expect(items[3].request?.ask == .command)
        #expect(items[3].request?.command == "npm view left-pad version")
        #expect(items[3].request?.choices[1]
            == .init(id: "always", label: "Always allow in this project", detail: "npm view *"))
        #expect(!earlier)
    }

    @Test func aLaterStateHasNoItems() throws {
        guard case .state(let state, items: nil, _) = IncomingMessage(Sample.laterState) else { throw NotUnderstood() }
        #expect(state.status == .working)
        #expect(state.tasks == [
            .init(id: "b0f0d47f0_2", kind: .shell, title: "Check the links", started: 1_798_094_870_845, state: .running),
        ])
    }

    @Test func items() throws {
        #expect(try item(Sample.unreadMessage)
            == Item(id: "79a1c2b5-1192-4bb3-9ec5-6daaaa406163", kind: .user, text: "steps please", unread: true))
        #expect(try item(Sample.replyBegins) == Item(id: "msg_89868001_1", kind: .text, text: "I'll read the brief, "))
        #expect(try item(Sample.notice)
            == Item(id: "9d262fae-215c-434e-8ed5-360d1ebba7b7", kind: .notice, text: "Stopped"))
        #expect(try item(Sample.failedStep).step == Item.Step(
            verb: .run, title: "ls missing.txt", state: .failed,
            output: "Exit code 1\nls: missing.txt: No such file or directory"))
        let change = try #require(try item(Sample.editStep).step?.changes.first)
        #expect(change.path == "/work/docs/brief.md")
        #expect(change.diff.hasPrefix("@@ -1,3 +1,4 @@\n # Brief\n"))
        #expect(try item(Sample.edit).request?.changes.map(\.path) == ["/work/notes.md"])
    }

    @Test func anAnsweredQuestion() throws {
        let item = try item(Sample.question)
        let request = try #require(item.request)
        #expect(!item.isWaiting)
        #expect(request.ask == .question)
        #expect(request.choices == [])
        #expect(request.questions.map(\.several) == [false, true])
        #expect(request.questions[0].options[1] == .init(label: "Blue", detail: "Matches the links."))
        #expect(request.outcome == "answered")
        #expect(request.answers == [["Red"], ["Home"]])
    }

    @Test func theOtherMessages() throws {
        #expect(IncomingMessage(Sample.replyGoesOn) == .text(id: "msg_89868001_1", "then make the change."))
        #expect(IncomingMessage(Sample.output) == .output(task: "b0f0d47f0_2", ""))
        #expect(IncomingMessage(Sample.refused) == .refused(id: "gone", reason: "This no longer waits for an answer."))
        guard case .older(let items, earlier: false) = IncomingMessage(Sample.older) else { throw NotUnderstood() }
        #expect(items.map(\.kind) == [.user, .text])
        guard case .full(let item) = IncomingMessage(Sample.full) else { throw NotUnderstood() }
        #expect(item.step?.output == "1\t# Brief\n2\t\n3\tThe grid has two columns.\n")
    }

    @Test(arguments: [
        #"{"t":"quit","id":"1"}"#, #"{"t":"new"}"#, #"{"t":"item","item":{"id":"1","kind":"new"}}"#, "nonsense", "",
    ])
    func anUnknownMessageIsSkipped(_ text: String) {
        #expect(IncomingMessage(text) == nil)
    }

    @Test func whatIsUnknownIsLeftOutAndTheRestIsKept() throws {
        let text = Sample.firstState
            .replacing(#""kind":"text","#, with: #""kind":"new","#)
            .replacing(#""verb":"run""#, with: #""verb":"new","new":{"a":[1]}"#)
            .replacing(#""ask":"command""#, with: #""ask":"new""#)
            .replacing(#""status":"waiting""#, with: #""status":"new","new":true"#)
        guard case .state(let state, let items?, _) = IncomingMessage(text) else { throw NotUnderstood() }
        #expect(state.status == .idle)
        #expect(state.commands.count == 2)
        #expect(items.map(\.kind) == [.user, .step, .request])
        #expect(items[1].step == Item.Step(verb: .other, title: "npm view left-pad version", state: .running))
        #expect(items[2].request?.ask == .unknown)
        #expect(items[2].request?.isAnsweredAtOnce == false)
        #expect(items[2].request?.choices.count == 3)
    }

    @Test func aStateNeedsOnlyWhatTheAppReads() throws {
        var text = Sample.firstState
        for field in [#""version":1,"#, #""folder":"/work","#, #""since":1798094962,"#, #""turns":0,"#, #""changes":2,"#] {
            text = text.replacing(field, with: "")
        }
        #expect(text != Sample.firstState)
        #expect(IncomingMessage(text) == IncomingMessage(Sample.firstState))
    }

    @Test func theEffortAndWhatThereIsToChoose() throws {
        let text = Sample.firstState
            .replacing(#""mode":"default","status""#, with: #""mode":"default","effort":"xhigh","appliesLater":true,"status""#)
            .replacing(#""detail":"For hard work"}"#, with: #""detail":"For hard work","efforts":["low","xhigh"]}"#)
        guard case .state(let state, _, _) = IncomingMessage(text) else { throw NotUnderstood() }
        #expect(state.effort == "xhigh")
        #expect(state.appliesLater == true)
        #expect(state.models.map(\.efforts) == [nil, ["low", "xhigh"], nil])
        guard case .state(let older, _, _) = IncomingMessage(Sample.firstState) else { throw NotUnderstood() }
        #expect(older.effort == nil)
        #expect(older.appliesLater == nil)
    }

    @Test func theUsageOfThePlan() throws {
        let limits = #""limits":[{"window":"five_hour","used":12,"resets":1000},{"window":"week","used":61,"resets":2000},{"window":"month","used":1,"resets":3000}]"#
        let text = Sample.firstState.replacing(#""tasks":[]"#, with: #""tasks":[],"# + limits)
        guard case .state(let state, _, _) = IncomingMessage(text) else { throw NotUnderstood() }
        #expect(state.limits == [
            .init(window: .fiveHours, used: 12, resets: 1000), .init(window: .week, used: 61, resets: 2000),
            .init(window: .unknown, used: 1, resets: 3000),
        ])
        guard case .state(let older, _, _) = IncomingMessage(Sample.firstState) else { throw NotUnderstood() }
        #expect(older.limits == nil)
    }

    @Test func anUnknownOfferIsNone() throws {
        #expect(try item(#"{"t":"item","item":{"id":"1","kind":"notice","text":"a","offer":"restart"}}"#).offer == .restart)
        #expect(try item(#"{"t":"item","item":{"id":"1","kind":"notice","text":"a","offer":"new"}}"#)
            == Item(id: "1", kind: .notice, text: "a"))
    }

    @Test(arguments: [
        (OutgoingMessage(.send, id: "1", text: "hi"), #"{"id":"1","t":"send","text":"hi"}"#),
        (OutgoingMessage(.answer, id: "r", choice: "allow"), #"{"choice":"allow","id":"r","t":"answer"}"#),
        (OutgoingMessage(.answer, id: "r", answers: [["Blue"], ["A", "B"]]),
         #"{"answers":[["Blue"],["A","B"]],"id":"r","t":"answer"}"#),
        (OutgoingMessage(.stop), #"{"t":"stop"}"#),
        (OutgoingMessage(.restart, stop: true), #"{"stop":true,"t":"restart"}"#),
        (OutgoingMessage(.stopTask, id: "b"), #"{"id":"b","t":"stopTask"}"#),
        (OutgoingMessage(.model, value: "opus"), #"{"t":"model","value":"opus"}"#),
        (OutgoingMessage(.effort, value: "high"), #"{"t":"effort","value":"high"}"#),
        (OutgoingMessage(.older, before: "1"), #"{"before":"1","t":"older"}"#),
    ])
    func whatTheAppSends(_ message: OutgoingMessage, _ json: String) {
        #expect(message.json == json)
    }

    private struct NotUnderstood: Error {}

    private func item(_ text: String) throws -> Item {
        guard case .item(let item) = IncomingMessage(text) else { throw NotUnderstood() }
        return item
    }
}
