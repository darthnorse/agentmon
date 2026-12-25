@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

@MainActor @Suite struct ConversationSessionTests {
    @MainActor final class Fixture {
        let connection = RecordingConversation()
        var refreshes = 0
        var draft = Draft()
        private(set) var session: ConversationSession!

        init(_ items: [Item]? = [], earlier: Bool = false, patience: Duration = .seconds(10)) {
            session = ConversationSession(
                ref: testRef, connection: connection, patience: patience,
                refresh: { [weak self] in self?.refreshes += 1 })
            session.editDraft = { [weak self] change in if let self { change(&draft) } }
            session.role = .active
            if let items { connect(items, earlier: earlier) }
        }

        func emit(_ event: ConversationEvent) { connection.onEvent?(event) }
        func receive(_ message: IncomingMessage) { emit(.message(message)) }

        func connect(_ items: [Item], earlier: Bool = false) {
            emit(.connecting)
            emit(.open)
            receive(.state(state(), items: items, earlier: earlier))
        }

        /// Returns the id it was sent with.
        @discardableResult
        func send(_ text: String) -> String {
            guard session.takesText else { return "" }
            draft.text = text
            let id = draft.sending(text)
            session.send(text, id: id)
            return id
        }

        /// Whether the host has it, as far as the draft knows.
        var isListed: [Bool] { draft.sent.map(\.isListed) }

        var texts: [String] { session.items.map(\.text) }
    }

    // MARK: Items

    @Test func aStateReplacesEverythingButWhatItLeavesOut() {
        let it = Fixture([text("a"), text("b")], earlier: true)
        it.receive(.state(state(.working), items: nil, earlier: false))
        #expect(it.session.state?.status == .working)
        #expect(it.texts == ["a", "b"])
        #expect(it.session.hasEarlier)
        it.receive(.state(state(), items: [text("c")], earlier: false))
        #expect(it.texts == ["c"])
        #expect(!it.session.hasEarlier)
        it.receive(.state(state(), items: [], earlier: false))
        #expect(it.texts == [])
    }

    @Test func anItemReplacesTheOneWithItsIdOrComesLast() {
        let it = Fixture([text("a"), text("b")])
        it.receive(.item(Item(id: "a", kind: .text, text: "A")))
        it.receive(.item(text("c")))
        #expect(it.texts == ["A", "b", "c"])
    }

    @Test func textIsAddedToItsItem() {
        let it = Fixture([text("a"), text("b")])
        it.receive(.text(id: "a", "bc"))
        it.receive(.text(id: "gone", "x"))
        #expect(it.texts == ["abc", "b"])
    }

    @Test func aReplyThatFinishedWhileDisconnectedIsThereOnce() {
        let it = Fixture([text("a")])
        it.receive(.item(Item(id: "b", kind: .text, text: "half")))
        it.receive(.text(id: "b", " a"))
        it.emit(.dropped)
        #expect(it.texts == ["a", "half a"])
        it.connect([text("a"), Item(id: "b", kind: .text, text: "half a reply")])
        #expect(it.texts == ["a", "half a reply"])
    }

    // MARK: Earlier items

    @Test func earlierItemsComeFirst() {
        let it = Fixture([text("c"), text("d")], earlier: true)
        it.session.loadEarlier()
        it.session.loadEarlier()
        #expect(it.connection.sent == [OutgoingMessage(.older, before: "c")])
        it.receive(.older([text("a"), text("b")], earlier: false))
        #expect(it.texts == ["a", "b", "c", "d"])
        #expect(!it.session.hasEarlier)
        it.session.loadEarlier()
        #expect(it.connection.sent.count == 1)
    }

    @Test func earlierItemsStayWhileTheyJoinOn() {
        let it = Fixture([text("c"), text("d")], earlier: true)
        it.session.loadEarlier()
        it.receive(.older([text("a"), text("b")], earlier: false))
        it.emit(.dropped)
        it.connect([text("d"), text("e")], earlier: true)
        #expect(it.texts == ["a", "b", "c", "d", "e"])
        #expect(!it.session.hasEarlier)
        it.emit(.dropped)
        it.connect([text("f"), text("g")], earlier: true)
        #expect(it.texts == ["f", "g"])
        #expect(it.session.hasEarlier)
    }

    @Test(arguments: [
        Item(id: "a", kind: .request, request: Item.Request(ask: .command, title: "?")),
        Item(id: "a", kind: .step, step: Item.Step(verb: .run, title: "make", state: .running)),
        Item(id: "a", kind: .user, text: "hi", unread: true),
    ])
    func earlierItemsThatMayHaveChangedMeanwhileGo(_ item: Item) {
        let it = Fixture([item, text("b")])
        it.emit(.dropped)
        it.connect([text("b"), text("c")], earlier: true)
        #expect(it.texts == ["b", "c"])
        #expect(it.session.hasEarlier)
    }

    @Test func earlierItemsForAnotherListAreLeftOut() {
        let it = Fixture([text("c")], earlier: true)
        it.session.loadEarlier()
        it.receive(.state(state(), items: [text("x")], earlier: true))
        it.receive(.older([text("a"), text("b")], earlier: false))
        #expect(it.texts == ["x"])
        #expect(it.session.hasEarlier)
        it.session.loadEarlier()
        #expect(it.connection.sent.last == OutgoingMessage(.older, before: "x"))
    }

    @Test(arguments: [true, false])
    func earlierItemsCanBeAskedForAgainAfterAFailure(dropped: Bool) {
        let it = Fixture([text("c")], earlier: true)
        it.session.loadEarlier()
        if dropped {
            it.emit(.dropped)
            it.connect([text("c")], earlier: true)
        } else {
            it.receive(.refused(id: "c", reason: "This is not in the conversation."))
            #expect(it.session.refusal == nil)
        }
        it.session.loadEarlier()
        #expect(it.connection.sent.count == 2)
    }

    // MARK: Sending

    @Test func aMessageIsConfirmedByItsItem() {
        let it = Fixture()
        let id = it.send("hi")
        #expect(it.connection.sent == [OutgoingMessage(.send, id: id, text: "hi")])
        #expect(it.session.isSending)
        it.receive(.item(message("another", "hi")))
        #expect(it.isListed == [false])
        it.send("more")
        #expect(it.connection.sent.count == 1)
        it.receive(.item(message(id, "hi")))
        #expect(!it.session.isSending)
        #expect(it.draft.text == "" && it.isListed == [true])
        it.receive(.item(Item(id: id, kind: .user, text: "hi")))
        #expect(it.draft.text == "" && it.isListed == [])
    }

    @Test func aMessageThatWasCutOffIsNotSentAgain() {
        let it = Fixture()
        it.send("hi")
        it.emit(.dropped)
        #expect(!it.session.isSending)
        it.connect([])
        #expect(it.draft.text == "hi")
        #expect(it.connection.sent.count == 1)
    }

    @Test func aMessageThatArrivedAfterAllIsConfirmed() {
        let it = Fixture()
        let id = it.send("hi")
        it.emit(.dropped)
        it.connect([message(id, "hi")])
        #expect(it.draft.text == "")
    }

    @Test(arguments: [true, false])
    func aMessageOlderThanTheLatestItemsIsLookedFor(arrived: Bool) {
        let it = Fixture()
        let id = it.send("hi")
        it.emit(.dropped)
        it.connect([text("z")], earlier: true)
        #expect(it.connection.sent.last == OutgoingMessage(.open, id: id))
        it.send("hi")
        #expect(it.connection.sent.last == OutgoingMessage(.send, id: id, text: "hi"))
        if arrived {
            it.receive(.full(message(id, "hi")))
        } else {
            it.receive(.refused(id: id, reason: "This is not in the conversation."))
            #expect(it.session.isSending)
            #expect(it.session.refusal == nil)
            it.receive(.item(message(id, "hi")))
        }
        #expect(!it.session.isSending)
        #expect(it.draft.text == "")
    }

    @Test func aMessageIsLookedForOnceAtATime() {
        let it = Fixture()
        let id = it.send("hi")
        it.emit(.dropped)
        it.connect([text("y")], earlier: true)
        it.receive(.state(state(), items: [text("z")], earlier: true))
        #expect(it.connection.sent.count { $0 == OutgoingMessage(.open, id: id) } == 1)
        it.send("hi")
        for _ in it.connection.sent.filter({ $0.t == .open }) {
            it.receive(.refused(id: id, reason: "This is not in the conversation."))
        }
        #expect(it.session.refusal == nil)
        #expect(it.session.isSending)
    }

    @Test func aMessageThatWasFoundCanStillBeRefused() {
        let it = Fixture()
        let id = it.send("hi")
        it.emit(.dropped)
        it.connect([text("z")], earlier: true)
        it.receive(.full(message(id, "hi")))
        it.receive(.refused(id: id, reason: "Claude is not running."))
        #expect(it.session.refusal?.reason == "Claude is not running.")
        #expect(it.draft.text == "hi")
    }

    @Test func onlyTheSameTextKeepsItsId() {
        let it = Fixture()
        let first = it.send("hi")
        it.emit(.dropped)
        it.connect([])
        #expect(it.send("hi") == first)
        it.emit(.dropped)
        it.connect([])
        let changed = it.send("hi there")
        #expect(changed != first)
        it.receive(.item(message(changed, "hi there")))
        #expect(it.send("hi there") != changed)
    }

    @Test func aRefusedMessageStaysUnconfirmed() {
        let it = Fixture()
        let id = it.send("hi")
        it.receive(.refused(id: id, reason: "The agent is not running."))
        #expect(!it.session.isSending)
        #expect(it.session.refusal?.reason == "The agent is not running.")
        #expect(it.draft.text == "hi")
    }

    @Test func aMessageRefusedAfterItWasConfirmedIsTakenBack() {
        let it = Fixture()
        let first = it.send("one")
        it.receive(.item(message(first, "one")))
        let second = it.send("two")
        // As the host tells it: the item goes, and then it says why.
        it.receive(.state(state(), items: [], earlier: false))
        it.receive(.refused(id: first, reason: "Claude is not running."))
        #expect(it.draft.text == "one\ntwo")
        #expect(it.session.refusal?.reason == "Claude is not running.")
        #expect(it.session.isSending)
        it.receive(.item(message(second, "two")))
        #expect(it.isListed == [false, true])
    }

    /// Among more than the host lists at once, where a look-up in vain has the same id.
    @Test func soItIsInALongConversation() {
        let it = Fixture([text("a")], earlier: true)
        let id = it.send("hi")
        it.receive(.item(message(id, "hi")))
        it.receive(.state(state(), items: [text("a")], earlier: true))
        #expect(!it.connection.sent.contains(OutgoingMessage(.open, id: id)))
        it.receive(.refused(id: id, reason: "Claude is not running."))
        #expect(it.session.refusal?.reason == "Claude is not running.")
        #expect(it.draft.text == "hi")
    }

    @Test(arguments: [true, false])
    func aMessageTakenBackWhileDisconnectedReturns(isLookedUp: Bool) {
        let it = Fixture()
        let one = it.send("one")
        it.receive(.item(message(one, "one")))
        let two = it.send("two")
        it.receive(.item(message(two, "two")))
        #expect(it.draft.text == "")
        it.draft.text = "three"
        it.emit(.dropped)
        it.connect(isLookedUp ? [text("z")] : [], earlier: isLookedUp)
        if isLookedUp {
            let asked = it.connection.sent.filter { $0.t == .open }.compactMap(\.id)
            #expect(Set(asked) == [one, two])
            for id in asked { it.receive(.refused(id: id, reason: "This is not in the conversation.")) }
        }
        #expect(it.draft.text == "one\ntwo\nthree")
        #expect(it.session.refusal == nil)
    }

    @Test(arguments: [true, false], [true, false])
    func aMessageThatIsStillThereDoesNotReturn(isRead: Bool, isLookedUp: Bool) {
        let it = Fixture()
        let id = it.send("hi")
        it.receive(.item(message(id, "hi")))
        it.emit(.dropped)
        let item = Item(id: id, kind: .user, text: "hi", unread: !isRead)
        it.connect([isLookedUp ? text("z") : item], earlier: isLookedUp)
        if isLookedUp { it.receive(.full(item)) }
        #expect(it.draft.text == "")
        #expect(it.isListed == (isRead ? [] : [true]))
    }

    /// Its item can be gone with the old program, as after /clear.
    @Test func aMessageThatWasReadDoesNotReturn() {
        let it = Fixture()
        let id = it.send("hi")
        it.receive(.item(message(id, "hi")))
        it.receive(.item(Item(id: id, kind: .user, text: "hi")))
        it.emit(.dropped)
        it.connect([])
        #expect(it.draft.text == "")
    }

    /// The host sends what was not read again when the program starts again.
    @Test func aMessageThatCameBackAndIsListedAfterAllLeavesAgain() {
        let it = Fixture()
        let id = it.send("hi")
        it.receive(.item(message(id, "hi")))
        it.receive(.state(state(), items: [], earlier: false))
        #expect(it.draft.text == "hi")
        #expect(it.draft.sending("hi") == id)
        it.receive(.item(message(id, "hi")))
        #expect(it.draft.text == "")
    }

    @Test func twoSessionsConfirmTheirOwn() {
        let one = Fixture(), two = Fixture()
        let first = one.send("one"), second = two.send("two")
        two.receive(.item(message(second, "two")))
        #expect(one.draft.text == "one")
        #expect(one.session.isSending)
        one.receive(.item(message(first, "one")))
        #expect(one.draft.text == "")
        #expect(two.draft.text == "")
    }

    @Test func stoppingLeavesAnUnreadMessageAlone() {
        let it = Fixture([message("m", "later")])
        it.session.stop()
        #expect(it.connection.sent == [OutgoingMessage(.stop)])
        #expect(it.session.items == [message("m", "later")])
    }

    // MARK: Requests and refusals

    @Test func aRequestAnsweredElsewhereNoLongerWaits() {
        let it = Fixture([request("r1"), request("r2")])
        #expect(it.session.waiting.map(\.id) == ["r1", "r2"])
        it.receive(.item(request("r1", outcome: "allow")))
        #expect(it.session.waiting.map(\.id) == ["r2"])
    }

    @Test func aRefusalShowsUntilTheNextAction() {
        let it = Fixture([request("r")])
        it.session.answer("r", choice: "allow", answers: nil)
        it.receive(.refused(id: "r", reason: "This no longer waits for an answer."))
        #expect(it.session.refusal == .init(id: "r", reason: "This no longer waits for an answer."))
        it.session.stop()
        #expect(it.session.refusal == nil)
        it.receive(.refused(id: "", reason: "No"))
        #expect(it.session.refusal?.reason == "No")
    }

    @Test func aRefusedAnswerToWhatWasAnsweredElsewhereSaysSo() {
        let it = Fixture([request("r")])
        for (outcome, refusal) in [("allow", "Already answered"), ("cancelled", "No longer waits")] {
            it.session.answer("r", choice: "allow", answers: nil)
            it.receive(.item(request("r", outcome: outcome)))
            it.receive(.refused(id: "r", reason: "No longer waits"))
            #expect(it.session.refusal?.reason == refusal)
        }
    }

    @Test func anAnswerIsOnItsWayUntilTheHostSaysMore() {
        let it = Fixture([request("r"), request("other")])
        func answer() {
            it.session.answer("r", choice: "allow", answers: nil)
            #expect(it.session.answering == ["r"])
        }
        answer()
        it.receive(.item(request("other", outcome: "allow")))
        #expect(it.session.answering == ["r"])
        it.receive(.refused(id: "r", reason: "Broken pipe"))
        #expect(it.session.answering == [])
        answer()
        it.receive(.item(request("r", outcome: "allow")))
        // Codex can turn an answer down later, and then asks again.
        it.receive(.item(request("r")))
        #expect(it.session.answering == [])
        answer()
        it.emit(.dropped)
        #expect(it.session.answering == [])
        it.session.answer("r", choice: "allow", answers: nil)
        #expect(it.session.answering == [])
    }

    @Test func onlyTheOldestRequestCanBeAllowedWithTheKeyboard() {
        let it = Fixture()
        func allowable(_ requests: Item.Request...) -> String? {
            it.connect(requests.enumerated().map { Item(id: "\($0)", kind: .request, request: $1) })
            return it.session.allowable?.id
        }
        func ask(_ ask: Item.Request.Ask, warning: String? = nil, choice: String = "allow", outcome: String? = nil) -> Item.Request {
            .init(ask: ask, title: "?", warning: warning, choices: [.init(id: choice, label: "", detail: "")], outcome: outcome)
        }
        for approval in [Item.Request.Ask.command, .edit, .tool] { #expect(allowable(ask(approval), ask(.edit)) == "0") }
        #expect(allowable() == nil)
        #expect(allowable(ask(.command, outcome: "deny"), ask(.edit)) == "1")
        #expect(allowable(ask(.question), ask(.command)) == nil)
        #expect(allowable(ask(.plan), ask(.command)) == nil)
        #expect(allowable(ask(.unknown), ask(.command)) == nil)
        #expect(allowable(ask(.command, warning: "Dangerous"), ask(.command)) == nil)
        #expect(allowable(ask(.command, choice: "deny")) == nil)
        #expect(allowable(ask(.command), ask(.command)) == "0")
        it.session.answer("0", choice: "allow", answers: nil)
        #expect(it.session.allowable == nil)
    }

    @Test func everyActionIsSent() {
        let it = Fixture([request("r")])
        it.session.answer("r", choice: "allow", answers: nil)
        it.session.answer("r", choice: nil, answers: [["Blue"], []])
        it.session.restart()
        it.session.restart(stopping: true)
        it.session.setModel("opus")
        it.session.setMode("plan")
        it.session.stopTask("b1")
        #expect(it.connection.sent == [
            OutgoingMessage(.answer, id: "r", choice: "allow"),
            OutgoingMessage(.answer, id: "r", answers: [["Blue"], []]),
            OutgoingMessage(.restart, stop: false), OutgoingMessage(.restart, stop: true),
            OutgoingMessage(.model, value: "opus"), OutgoingMessage(.mode, value: "plan"),
            OutgoingMessage(.stopTask, id: "b1"),
        ])
    }

    @Test func aTaskIsBeingStoppedUntilItEndsOrTheHostRefuses() {
        let it = Fixture()
        func say(_ states: ConversationState.Task.State...) {
            it.receive(.state(state(tasks: states.enumerated().map { task("\($0)", $1) }), items: nil, earlier: false))
        }
        say(.running, .running)
        it.session.stopTask("0")
        it.session.stopTask("1")
        say(.running, .running)
        #expect(it.session.stopping == ["0", "1"])
        say(.stopped, .running)
        #expect(it.session.stopping == ["1"])
        say(.running, .running)
        #expect(it.session.stopping == ["1"], "a helper that runs again")
        it.receive(.refused(id: "1", reason: "Broken pipe"))
        #expect(it.session.stopping == [])
        #expect(it.session.refusal?.reason == "Broken pipe")
        it.session.stopTask("1")
        #expect(it.session.refusal == nil)
        it.emit(.dropped)
        #expect(it.session.stopping == [])
        it.session.stopTask("1")
        #expect(it.session.stopping == [], "not connected")
    }

    @Test func anOutputThatIsRefusedIsNoRefusalToShow() async throws {
        let it = Fixture()
        it.receive(.state(state(tasks: [task("b1", .running)]), items: nil, earlier: false))
        async let output = it.session.output(of: "b1")
        try await eventually { it.connection.sent.count == 1 }
        it.receive(.refused(id: "b1", reason: "There is no output to show."))
        #expect(await output == nil)
        #expect(it.session.refusal == nil)
    }

    @Test func anOutputRefusedAfterStopWasPressedIsNoRefusedStop() async throws {
        let it = Fixture()
        it.receive(.state(state(tasks: [task("b1", .running)]), items: nil, earlier: false))
        async let output = it.session.output(of: "b1")
        try await eventually { it.connection.sent.count == 1 }
        it.session.stopTask("b1")
        it.receive(.refused(id: "b1", reason: "There is no output to show."))
        #expect(await output == nil)
        #expect(it.session.stopping == ["b1"])
        #expect(it.session.refusal == nil)
        it.receive(.refused(id: "b1", reason: "Broken pipe"))
        #expect(it.session.stopping == [])
        #expect(it.session.refusal?.reason == "Broken pipe")
    }

    @Test func anOutputRefusedAfterARestartIsNoRefusalToShow() async throws {
        let it = Fixture()
        it.receive(.state(state(tasks: [task("b1", .running)]), items: nil, earlier: false))
        async let output = it.session.output(of: "b1")
        try await eventually { it.connection.sent.count == 1 }
        it.receive(.state(state(), items: nil, earlier: false))
        it.receive(.refused(id: "b1", reason: "There is no output to show."))
        #expect(await output == nil)
        #expect(it.session.refusal == nil)
    }

    /// With Codex a task has the id of its command's step.
    @Test func aStepOfATaskThatCannotBeOpenedSaysWhy() async throws {
        let it = Fixture()
        it.receive(.state(state(tasks: [task("b1", .running)]), items: nil, earlier: false))
        async let whole = it.session.loadWhole("b1")
        try await eventually { it.connection.sent.count == 1 }
        it.receive(.refused(id: "b1", reason: "This is not in the conversation."))
        #expect(await whole == nil)
        #expect(it.session.refusal?.reason == "This is not in the conversation.")
    }

    @Test func nothingIsSentUnlessLive() async {
        let it = Fixture(nil)
        func tryAll() async {
            it.send("hi")
            it.session.answer("r", choice: "allow", answers: nil)
            it.session.stop()
            it.session.loadEarlier()
            #expect(await it.session.loadWhole("a") == nil)
            #expect(!it.session.isSending)
        }
        await tryAll()
        it.emit(.open)
        await tryAll()
        it.connect([text("a")], earlier: true)
        it.emit(.dropped)
        await tryAll()
        it.connect([text("a")], earlier: true)
        it.session.suspend()
        await tryAll()
        it.session.end()
        await tryAll()
        #expect(it.connection.sent == [])
    }

    @Test(arguments: [ConversationEvent.dropped, .tooMany])
    func nothingWorksOrWaitsWithoutAConnection(event: ConversationEvent) {
        for status in [ConversationState.Status.working, .waiting] {
            let it = Fixture()
            it.receive(.state(state(status), items: nil, earlier: false))
            #expect(it.session.isWorking == (status == .working))
            #expect(it.session.isWaiting == (status == .waiting))
            #expect(it.session.canStop)
            it.emit(event)
            #expect(!it.session.isWorking && !it.session.isWaiting && !it.session.canStop)
        }
        let ended = Fixture()
        ended.receive(.state(state(.working), items: nil, earlier: false))
        ended.session.end()
        #expect(!ended.session.isWorking)
    }

    /// As in what the host reports when it does not know what is asked.
    @Test func aWaitWithoutARequestCanBeStopped() {
        let it = Fixture()
        it.receive(.state(state(.waiting), items: [Item(id: "n", kind: .notice, text: "?")], earlier: false))
        #expect(it.session.canStop)
        it.receive(.item(request("r")))
        #expect(!it.session.canStop)
        it.receive(.item(request("r", outcome: "allow")))
        #expect(it.session.canStop)
    }

    /// With quotes, which take two bytes each on their way.
    @Test func aMessageThatNoHopTakesIsRefusedHere() {
        let it = Fixture()
        it.send(String(repeating: "\"", count: 1 << 19))
        #expect(it.connection.sent == [])
        #expect(it.session.refusal?.reason == "This message is too long")
        #expect(!it.session.isSending)
        it.send(String(repeating: "\"", count: 1 << 18))
        #expect(it.connection.sent.count == 1)
        #expect(it.session.refusal == nil)
    }

    // MARK: Asking

    @Test func aWholeItemAndTheOutputOfATask() async throws {
        let it = Fixture([text("a")])
        async let whole = it.session.loadWhole("a")
        async let again = it.session.loadWhole("a")
        async let output = it.session.output(of: "b1")
        try await eventually { it.connection.sent.count == 3 }
        #expect(it.connection.sent.contains(OutgoingMessage(.output, id: "b1")))
        it.receive(.full(text("other")))
        it.receive(.full(Item(id: "a", kind: .text, text: "all of it")))
        it.receive(.output(task: "b1", "tick"))
        #expect(await whole?.text == "all of it")
        #expect(await again?.text == "all of it")
        #expect(await output == "tick")
        #expect(it.texts == ["all of it"])
    }

    @Test func aWholeItemStaysWholeAfterAReconnect() async throws {
        func step(_ output: String, cut: Bool, _ state: Item.Step.State = .done) -> Item {
            var step = Item.Step(verb: .run, title: "make", state: state)
            step.output = output
            step.cut = cut
            return Item(id: "a", kind: .step, step: step)
        }
        for state in [Item.Step.State.done, .running] {
            let it = Fixture([step("on", cut: true, state)])
            let whole = Task { await it.session.loadWhole("a") }
            try await eventually { !it.connection.sent.isEmpty }
            it.receive(.full(step("one", cut: false, state)))
            #expect(await whole.value != nil)
            it.emit(.dropped)
            it.connect([step("on", cut: true, state), text("b")])
            // One that ran has more by now.
            #expect(it.session.items.first?.step?.output == (state == .done ? "one" : "on"))
            it.receive(.item(step("two", cut: true)))
            it.emit(.dropped)
            it.connect([step("two", cut: true)])
            #expect(it.session.items.first?.step?.output == "two")
        }
    }

    @Test(arguments: [
        ConversationEvent.dropped, .message(.refused(id: "a", reason: "This is not in the conversation.")),
    ])
    func nothingComesOfAQuestionCutOff(_ event: ConversationEvent) async throws {
        let it = Fixture()
        let start = ContinuousClock.now
        async let whole = it.session.loadWhole("a")
        async let output = it.session.output(of: "a")
        try await eventually { it.connection.sent.count == 2 }
        // The host refuses each of the two.
        for _ in 1...2 { it.emit(event) }
        #expect(await whole == nil)
        #expect(await output == nil)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func aQuestionHasALimit() async {
        let it = Fixture(patience: .milliseconds(20))
        #expect(await it.session.loadWhole("a") == nil)
        #expect(await it.session.output(of: "b1") == nil)
    }

    // MARK: Connection

    @Test func itIsLiveOnceItsStateIsThere() {
        let it = Fixture(nil)
        #expect(it.session.phase == .connecting)
        it.emit(.dropped)
        it.emit(.connecting)
        #expect(it.session.phase == .connecting)
        it.emit(.open)
        #expect(it.session.phase == .connecting)
        it.connect([text("a")])
        #expect(it.session.phase == .live)
        it.emit(.dropped)
        it.emit(.connecting)
        it.emit(.open)
        #expect(it.session.phase == .reconnecting)
        #expect(it.texts == ["a"])
        it.emit(.tooMany)
        it.emit(.connecting)
        #expect(it.session.phase == .tooMany)
        it.emit(.unauthorized)
        #expect(it.session.phase == .reconnecting)
        #expect(it.refreshes == 1)
    }

    @Test func onlyAClosedOneDisconnects() {
        let it = Fixture()
        for role in [TerminalSession.Role.visible, .watching, .warm] { it.session.role = role }
        it.session.retryNow()
        #expect(it.connection.log == ["open", "retry"])
        it.session.role = .closed
        it.session.retryNow()
        #expect(it.connection.log == ["open", "retry", "close"])
        #expect(it.session.phase == .reconnecting)
        it.session.role = .warm
        #expect(it.connection.log.last == "open")
    }

    @Test func suspendingClosesUntilResumed() {
        let it = Fixture([text("a")])
        it.send("hi")
        it.session.suspend()
        #expect(!it.session.isSending)
        it.session.role = .visible
        #expect(it.connection.log == ["open", "close"])
        it.session.resume()
        #expect(it.connection.log == ["open", "close", "open"])
        #expect(it.texts == ["a"])
    }

    @Test func anEndedOneStaysClosed() {
        let it = Fixture()
        it.session.end()
        it.session.role = .visible
        it.session.resume()
        #expect(it.session.phase == .ended)
        #expect(it.connection.log == ["open", "close"])
    }
}

private func state(
    _ status: ConversationState.Status = .idle, tasks: [ConversationState.Task] = []
) -> ConversationState {
    ConversationState(
        agent: "claude", id: "c1", model: "opus", mode: "default", status: status, endedBecause: "", models: [], modes: [],
        commands: [], tasks: tasks)
}

private func task(_ id: String, _ state: ConversationState.Task.State) -> ConversationState.Task {
    ConversationState.Task(id: id, kind: .shell, title: "Serve", started: 0, state: state)
}

private func text(_ id: String) -> Item { Item(id: id, kind: .text, text: id) }

private func message(_ id: String, _ text: String) -> Item { Item(id: id, kind: .user, text: text, unread: true) }

private func request(_ id: String, outcome: String? = nil) -> Item {
    Item(id: id, kind: .request, request: Item.Request(ask: .command, title: "?", outcome: outcome))
}
