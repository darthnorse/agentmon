@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

extension WorkspaceTests {
    @MainActor @Suite struct OpenConversationTests {
        private func ref(_ number: Int) -> PaneRef { PaneRef(serverID: "s1", target: "default", paneID: "%\(number)") }

        private let file = IncomingFile(data: Data("x".utf8), name: "a.txt")

        /// Every session is one of these, unless the program is nil.
        private func list(_ it: Fixture, as program: String?, panes: ClosedRange<Int> = 1...6) async {
            it.hub.set("servers/s1/sessions", listing(panes.map { ("session\($0)", "%\($0)") }, conversation: program))
            await it.fleet.refresh()
        }

        private func conversations(_ presentation: Presentation = .wide, open: Int = 0) async throws -> Fixture {
            let it = try Fixture(presentation)
            it.hub.set("me", .json(me))
            it.hub.set("servers/s1/uploads?name=a.txt", .json(#"{"path":"/up/a.txt","size":1}"#, status: 201))
            await list(it, as: "claude")
            for number in 0..<open {
                it.open(number + 1)
                connect(it, number + 1)
            }
            return it
        }

        /// Uploads are answered once the gate opens.
        private func holdUploads(_ it: Fixture) -> StubURLProtocol.Gate {
            let gate = StubURLProtocol.Gate()
            it.hub.set("me", .json(me))
            it.hub.set(
                "servers/s1/uploads?name=a.txt", .init(status: 201, body: #"{"path":"/up/a.txt","size":1}"#, gate: gate))
            return gate
        }

        private func uploadHasBegun(_ it: Fixture) async throws {
            try await eventually { it.hub.received.contains { $0.url.contains("/uploads?") } }
        }

        private func connect(_ it: Fixture, _ number: Int) {
            it.conversations[ref(number)]?.onEvent?(.open)
            receive(it, number, IncomingMessage(Sample.firstState)!)
        }

        private func receive(_ it: Fixture, _ number: Int, _ message: IncomingMessage) {
            it.conversations[ref(number)]?.onEvent?(.message(message))
        }

        /// The host has the last message sent, which it lists as unread at first.
        private func confirm(_ it: Fixture, _ number: Int, unread: Bool = true) throws {
            let sent = try #require(it.conversations[ref(number)]?.sent.last)
            receive(it, number, .item(Item(id: try #require(sent.id), kind: .user, text: sent.text ?? "", unread: unread)))
        }

        private func refuse(_ it: Fixture, _ number: Int) throws {
            let id = try #require(it.conversations[ref(number)]?.sent.last?.id)
            receive(it, number, .refused(id: id, reason: "No."))
        }

        // MARK: Which kind

        @Test func theListingSaysWhichKindOpens() async throws {
            let it = try await conversations()
            it.open(1)
            #expect(it.workspace.conversation(for: ref(1))?.role == .active)
            #expect(it.workspace.terminal(for: ref(1)) == nil)
            #expect(it.conversations[ref(1)]?.log == ["open"])
            #expect(it.connections.isEmpty)
        }

        @Test func anUnknownProgramIsATerminal() async throws {
            let it = try Fixture()
            await list(it, as: "other")
            it.open(1)
            #expect(it.workspace.terminal(for: ref(1)) != nil)
            #expect(it.conversations.isEmpty)
        }

        @Test func aRememberedConversationOpensAsOneBeforeAnyListing() async throws {
            let defaults = UserDefaults(suiteName: UUID().uuidString)!
            let first = try Fixture(defaults: defaults)
            first.open(1)
            await list(first, as: "claude")
            first.open(2)
            #expect(first.settings.conversationPanes == [ref(1), ref(2)])
            first.workspace.close(ref(2))
            #expect(first.settings.conversationPanes == [ref(1)])

            let second = try Fixture(defaults: defaults)
            #expect(second.conversations[ref(1)]?.log == ["open"])
            #expect(second.connections.isEmpty)
            await list(second, as: "claude")
            #expect(second.conversations[ref(1)]?.log == ["open"])
        }

        @Test func aRememberedConversationThatIsATerminalNowBecomesOne() async throws {
            let defaults = UserDefaults(suiteName: UUID().uuidString)!
            Settings(defaults).openPanes = [ref(1), ref(2)]
            Settings(defaults).conversationPanes = [ref(1)]
            let it = try Fixture(defaults: defaults)
            await list(it, as: nil)
            #expect(it.conversations[ref(1)]?.log == ["open", "close"])
            #expect(it.connections[ref(1)]?.log == ["open"])
            #expect(it.settings.conversationPanes == [])
            #expect(it.settings.openPanes == [ref(1), ref(2)])
        }

        @Test func whatStaysTheSameRedrawsNothing() async throws {
            let it = try await conversations(open: 2)
            let changes = countChanges { _ = (it.settings.conversationPanes, it.workspace.session(for: ref(1))) }
            await list(it, as: "claude")
            it.workspace.activate(ref(1))
            #expect(changes() == 0)
        }

        // MARK: Changing kind

        @Test func aSwitchElsewhereChangesTheWindowOver() async throws {
            let it = try Fixture()
            let gate = holdUploads(it)
            it.open(1, 2, 3)
            it.workspace.activate(ref(2))
            await list(it, as: "claude")
            it.workspace.drafts[ref(2)] = Draft(text: "half")
            it.workspace.attach([file], to: ref(2))
            let attachment = try #require(it.workspace.drafts[ref(2)]?.attachments.first)
            try await uploadHasBegun(it)

            for program in [nil, "codex"] {
                let changes = countChanges { _ = it.workspace.session(for: ref(2)) }
                await list(it, as: program)
                #expect(changes() == 1, "announced to the views")
                #expect((it.workspace.conversation(for: ref(2)) != nil) == (program != nil))
                #expect(it.roles == [.visible, .active, .visible])
                #expect(it.workspace.active == ref(2))
                #expect(it.workspace.open == [ref(1), ref(2), ref(3)])
                #expect(it.connections[ref(2)]?.log == (program == nil ? ["open"] : ["open", "close"]))
                #expect(it.conversations[ref(2)]?.log == (program == nil ? ["open", "close"] : ["open"]))
                #expect(it.workspace.drafts[ref(2)]?.text == "half")
                #expect(it.workspace.drafts[ref(2)]?.attachments.first === attachment)
                #expect(attachment.path == nil, "still uploading")
            }
            gate.open()
            try await eventually { it.workspace.drafts[ref(2)]?.message == "half /up/a.txt" }
        }

        @Test func thePreviewChangesKindToo() async throws {
            let it = try Fixture(.narrowHome)
            await list(it, as: nil)
            it.workspace.preview = ref(6)
            await list(it, as: "claude")
            #expect(it.connections[ref(6)]?.log == ["open", "close"])
            #expect(it.workspace.conversation(for: ref(6))?.role == .watching)
            #expect(it.workspace.open == [])
            #expect(it.settings.conversationPanes == [])
            await list(it, as: nil)
            #expect(it.workspace.terminal(for: ref(6))?.role == .watching)
        }

        @Test func aPathIsNotTypedOnceTheTerminalIsAConversation() async throws {
            let it = try Fixture()
            let gate = holdUploads(it)
            await list(it, as: nil)
            it.open(1)
            it.connections[ref(1)]?.onEvent?(.open)
            it.workspace.attach([file], to: ref(1))
            let attachment = try #require(it.workspace.typedFiles[ref(1)]?.first)
            try await uploadHasBegun(it)
            await list(it, as: "claude")
            #expect(it.workspace.typedFiles.isEmpty)
            gate.open()
            let next = Attachment(file, after: attachment) { _, _ in "" }
            try await eventually { next.path != nil }
            #expect(it.connections[ref(1)]?.sent == [])
            #expect(it.conversations[ref(1)]?.sent == [])
        }

        @Test func aConversationWhosePaneHasGoneEnds() async throws {
            let it = try await conversations(open: 2)
            it.workspace.drafts[ref(2)] = Draft(text: "for the old one")
            await list(it, as: "claude", panes: 1...1)
            #expect(it.workspace.conversation(for: ref(2))?.phase == .ended)
            #expect(it.conversations[ref(2)]?.log == ["open", "close"])

            await list(it, as: nil)
            #expect(it.workspace.conversation(for: ref(2))?.phase == .ended, "another session has its id")
            it.open(2)
            #expect(it.workspace.terminal(for: ref(2))?.role == .active)
            #expect(it.workspace.drafts.isEmpty)
        }

        @Test(arguments: [true, false]) func aDraftDoesNotReachANewSessionWithTheSameID(isClosedFirst: Bool) async throws {
            let it = try await conversations(open: 2)
            it.workspace.drafts[ref(2)] = Draft(text: "for the old one")
            if isClosedFirst { it.workspace.close(ref(2)) }
            await list(it, as: "claude", panes: 1...1)
            it.hub.set("servers/s1/sessions", listing([("session1", "%1"), ("another", "%2")], conversation: "claude"))
            await it.fleet.refresh()
            it.open(2)
            #expect(it.workspace.conversation(for: ref(2))?.phase == .connecting)
            #expect(it.workspace.drafts[ref(2)] == nil)
        }

        @Test func aClosedWindowKeepsItsDraftWhileTheSessionIsThere() async throws {
            let it = try await conversations(open: 2)
            it.workspace.drafts[ref(2)] = Draft(text: "half")
            it.workspace.close(ref(2))
            await list(it, as: "claude")
            it.open(2)
            #expect(it.workspace.drafts[ref(2)]?.text == "half")
        }

        // MARK: Connections

        @Test func theSameOnesAreConnectedAsForTerminals() async throws {
            let it = try await conversations(.narrowSession, open: 6)
            #expect(it.roles == [.closed, .closed, .warm, .warm, .warm, .active])
            #expect((1...6).map { it.conversations[ref($0)]?.log.last } == ["close", "close", "open", "open", "open", "open"])
            it.workspace.suspend()
            #expect(it.conversations.values.allSatisfy { $0.log.last == "close" })
            it.workspace.resume()
            #expect((1...6).map { it.conversations[ref($0)]?.log.last } == ["close", "close", "open", "open", "open", "open"])
            it.workspace.retryNow()
            #expect(it.conversations.values.count { $0.log.last == "retry" } == 4)
            it.workspace.closeAll()
            #expect(it.conversations.values.allSatisfy { $0.log.last == "close" })
        }

        // MARK: Sending

        @Test func aDraftStaysUntilTheHostHasIt() async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.attach([file], to: ref(1))
            it.workspace.sendDraft(ref(1))
            #expect(it.conversations[ref(1)]?.sent == [], "the file is not there yet")
            try await eventually { it.workspace.drafts[ref(1)]?.message != nil }
            it.workspace.sendDraft(ref(1))
            #expect(it.conversations[ref(1)]?.sent.map(\.text) == ["look /up/a.txt"])
            #expect(it.workspace.drafts[ref(1)]?.message == "look /up/a.txt")
            try confirm(it, 1)
            #expect(it.workspace.drafts[ref(1)]?.isEmpty == true)
            try confirm(it, 1, unread: false)
            #expect(it.workspace.drafts[ref(1)] == nil)
        }

        @Test func blankTextIsSentOnlyWithAFile() async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: " \n")
            #expect(!it.workspace.canSend(ref(1)))
            it.workspace.sendDraft(ref(1))
            #expect(it.conversations[ref(1)]?.sent == [])
            it.workspace.attach([file], to: ref(1))
            try await eventually { it.workspace.canSend(ref(1)) }
        }

        @Test(arguments: [
            ("look and more", " and more"), ("first look", "first look"), ("lo ok", "lo ok"), ("", nil),
            ("looking good", "looking good"), ("an outlook", "an outlook"), ("looks like a look", "looks like a look"), ("do not\nlook", "do not\nlook"),
        ])
        func onlyWhatWasSentIsTakenAway(box: String, left: String?) async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            it.workspace.drafts[ref(1)]?.text = box
            try confirm(it, 1, unread: false)
            #expect(it.workspace.drafts[ref(1)]?.text == left)
        }

        @Test func aFileAddedMeanwhileStays() async throws {
            let it = try await conversations(open: 1)
            it.workspace.attach([file], to: ref(1))
            try await eventually { it.workspace.drafts[ref(1)]?.message != nil }
            it.workspace.sendDraft(ref(1))
            it.workspace.attach([file], to: ref(1))
            let added = try #require(it.workspace.drafts[ref(1)]?.attachments.last)
            try confirm(it, 1)
            #expect(it.workspace.drafts[ref(1)]?.attachments.map(\.id) == [added.id])
        }

        @Test func aDropBeforeTheHostHasItLeavesItAll() async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            it.conversations[ref(1)]?.onEvent?(.dropped)
            #expect(it.workspace.drafts[ref(1)]?.text == "look")
            it.workspace.sendDraft(ref(1))
            connect(it, 1)
            #expect(it.conversations[ref(1)]?.sent.count { $0.text == "look" } == 1, "never sent again by itself")
            #expect(it.workspace.drafts[ref(1)]?.text == "look")
        }

        @Test func aMessageFoundAfterReconnectingIsTakenAway() async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            it.conversations[ref(1)]?.onEvent?(.dropped)
            it.workspace.drafts[ref(1)]?.text = "look here"
            connect(it, 1)
            try confirm(it, 1)
            #expect(it.workspace.drafts[ref(1)]?.text == " here")
        }

        @Test(arguments: [("", "look"), ("next", "look\nnext"), (" here", "look here")])
        func aMessageRefusedAfterAllComesBack(typed: String, expected: String) async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.attach([file], to: ref(1))
            try await eventually { it.workspace.drafts[ref(1)]?.message != nil }
            let sent = try #require(it.workspace.drafts[ref(1)]?.attachments.first)
            it.workspace.sendDraft(ref(1))
            try confirm(it, 1)
            it.workspace.drafts[ref(1)]?.text = typed
            it.workspace.attach([file], to: ref(1))
            let added = try #require(it.workspace.drafts[ref(1)]?.attachments.first)
            try refuse(it, 1)
            #expect(it.workspace.drafts[ref(1)]?.text == expected)
            #expect(it.workspace.drafts[ref(1)]?.attachments.map(\.id) == [sent.id, added.id])
        }

        @Test(arguments: [
            ("second", "first\nsecond"), ("second, not first", "first\nsecond, not first"), ("", "first"),
            ("first and more", "first and more"), ("firstly", "firstly"),
        ])
        func aMessageRefusedAtOnceIsStillThere(box: String, expected: String) async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "first")
            it.workspace.attach([file], to: ref(1))
            try await eventually { it.workspace.canSend(self.ref(1)) }
            let sent = try #require(it.workspace.drafts[ref(1)]?.attachments.first)
            it.workspace.sendDraft(ref(1))
            it.workspace.drafts[ref(1)]?.text = box
            try refuse(it, 1)
            #expect(it.workspace.drafts[ref(1)]?.text == expected)
            #expect(it.workspace.drafts[ref(1)]?.attachments.map(\.id) == [sent.id])
        }

        private func longState(_ range: Range<Int>) -> IncomingMessage {
            let items = range.map { Item(id: "t\($0)", kind: .text, text: "\($0)") }
            return .state(conversationState(), items: items, earlier: true)
        }

        @Test func aMessageBeingLookedForIsNotSentAgainWithMoreText() async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            let id = try #require(sends(it).last?.id)
            it.conversations[ref(1)]?.onEvent?(.dropped)
            receive(it, 1, longState(0..<100))
            #expect(it.conversations[ref(1)]?.sent.last == OutgoingMessage(.open, id: id))
            it.workspace.drafts[ref(1)]?.text = "look here"
            let changes = countChanges { _ = it.workspace.canSend(self.ref(1)) }
            it.workspace.sendDraft(ref(1))
            #expect(sends(it).map(\.text) == ["look"])
            receive(it, 1, .full(Item(id: id, kind: .user, text: "look", unread: true)))
            #expect(changes() == 1, "announced to the button")
            it.workspace.sendDraft(ref(1))
            #expect(sends(it).map(\.text) == ["look", " here"])
        }

        /// The host only takes the item out and adds a notice.
        @Test func aMessageTakenBackLateInALongConversationComesBackOnce() async throws {
            let it = try await conversations(open: 1)
            it.conversations[ref(1)]?.onEvent?(.dropped)
            receive(it, 1, longState(0..<100))
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            let id = try #require(sends(it).last?.id)
            try confirm(it, 1)
            #expect(it.workspace.drafts[ref(1)]?.text == "")
            receive(it, 1, longState(0..<100))
            #expect(it.workspace.drafts[ref(1)]?.text == "look", "at once")
            it.workspace.drafts[ref(1)]?.text = "next"
            it.conversations[ref(1)]?.onEvent?(.dropped)
            receive(it, 1, longState(1..<101))
            receive(it, 1, .refused(id: id, reason: "This is not in the conversation."))
            #expect(it.workspace.drafts[ref(1)]?.text == "next", "not again before what is written by then")
        }

        @Test func sendingGoesToItsOwnSessionWhateverIsActive() async throws {
            let it = try await conversations(open: 2)
            #expect(it.workspace.active == ref(2))
            it.workspace.drafts[ref(1)] = Draft(text: "for one")
            it.workspace.drafts[ref(2)] = Draft(text: "for two")
            it.workspace.sendDraft(ref(1))
            #expect(it.conversations[ref(1)]?.sent.map(\.text) == ["for one"])
            #expect(it.conversations[ref(2)]?.sent == [])
            try confirm(it, 1)
            #expect(it.workspace.drafts[ref(1)]?.isEmpty == true)
            #expect(it.workspace.drafts[ref(2)]?.text == "for two")
        }

        @Test func aSwitchBeforeTheHostHasItLeavesTheDraft() async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            await list(it, as: nil)
            it.connections[ref(1)]?.onEvent?(.open)
            it.workspace.sendDraft(ref(1))
            #expect(it.workspace.drafts[ref(1)]?.text == "look")
            #expect(it.connections[ref(1)]?.sent == [], "a terminal has no message box")
        }

        private func sends(_ it: Fixture) -> [OutgoingMessage] {
            it.conversations[ref(1)]?.sent.filter { $0.t == .send } ?? []
        }

        private enum Leaving: CaseIterable { case closed, droppedAndClosed, switched }

        /// Another session object stands in its place afterwards.
        private func leaveAndReturn(_ it: Fixture, _ how: Leaving) async {
            if how == .droppedAndClosed { it.conversations[ref(1)]?.onEvent?(.dropped) }
            if how == .switched {
                await list(it, as: nil)
                await list(it, as: "claude")
            } else {
                it.workspace.close(ref(1))
                it.open(1)
            }
        }

        @Test(arguments: Leaving.allCases)
        private func theSameMessageKeepsItsIdInANewSession(how: Leaving) async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            let first = try #require(sends(it).last)
            let before = it.workspace.conversation(for: ref(1))
            await leaveAndReturn(it, how)
            #expect(it.workspace.conversation(for: ref(1)) !== before)
            connect(it, 1)
            #expect(it.workspace.drafts[ref(1)]?.text == "look")
            it.workspace.sendDraft(ref(1))
            #expect(sends(it) == [first])
        }

        @Test(arguments: Leaving.allCases)
        private func aNewSessionSettlesWhatWasSent(how: Leaving) async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            let id = try #require(sends(it).last?.id)
            await leaveAndReturn(it, how)
            it.conversations[ref(1)]?.onEvent?(.open)
            guard case .state(let state, _, _) = IncomingMessage(Sample.firstState) else { return }
            receive(it, 1, .state(state, items: [Item(id: id, kind: .user, text: "look", unread: true)], earlier: false))
            #expect(it.workspace.drafts[ref(1)]?.isEmpty == true)
            await leaveAndReturn(it, how)
            it.conversations[ref(1)]?.onEvent?(.open)
            receive(it, 1, .state(state, items: [], earlier: false))
            #expect(it.workspace.drafts[ref(1)]?.text == "look", "the host has lost it")
        }

        @Test func itemsThatWereNotSentFromHereLeaveTheDraftsAlone() async throws {
            let it = try await conversations(open: 1)
            it.workspace.drafts[ref(1)] = Draft(text: "look")
            it.workspace.sendDraft(ref(1))
            try confirm(it, 1)
            it.workspace.drafts[ref(1)]?.text = "next"
            let changes = countChanges { _ = it.workspace.drafts }
            receive(it, 1, .item(Item(id: "a", kind: .text, text: "Some")))
            receive(it, 1, .text(id: "a", " more"))
            receive(it, 1, .item(Item(id: "b", kind: .user, text: "from elsewhere")))
            try confirm(it, 1)
            #expect(changes() == 0)
            try confirm(it, 1, unread: false)
            #expect(changes() == 1)
        }

        /// Its files are let go, and one of the next message goes on being uploaded.
        @Test func aMessageThatWasReadIsForgotten() async throws {
            let it = try await conversations(open: 1)
            it.workspace.attach([file], to: ref(1))
            try await eventually { it.workspace.canSend(self.ref(1)) }
            weak var sent = it.workspace.drafts[ref(1)]?.attachments.first
            it.workspace.sendDraft(ref(1))
            let gate = holdUploads(it)
            it.workspace.attach([file], to: ref(1))
            try await uploadHasBegun(it)
            try confirm(it, 1)
            #expect(sent != nil)
            try confirm(it, 1, unread: false)
            try await eventually { sent == nil }
            gate.open()
            try await eventually { it.workspace.canSend(self.ref(1)) }
        }

        @Test func aConversationHasNoCodeToCopyFromItsScreen() async throws {
            let it = try await conversations(open: 1)
            #expect(it.fleet.row(for: ref(1))?.provider == .claude)
            #expect(!it.workspace.copiesCode(in: ref(1)))
        }
    }
}
