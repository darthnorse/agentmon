@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

extension AppModelTests {
    @MainActor @Suite struct ManageSessionsTests {
        private func ready() async throws -> AppModelTests.Fixture {
            let it = AppModelTests.Fixture()
            await it.app.launch()
            try await eventually { it.app.fleet?.rows.count == 1 }
            return it
        }

        private let created = #"{"name":"new","server":"s1","target":"default","cwd":"/","command":"bash","windows":[]}"#

        @Test func aCreatedSessionCanBeOpened() async throws {
            let it = try await ready()
            it.hub.set("servers/s1/sessions", listing([("api", "%1"), ("new", "%7")]))
            it.hub.set("POST servers/s1/sessions", .json(created))
            let key = try await it.app.createSession(name: "new", as: it.new(folder: " /srv/new "))
            #expect(it.app.workspace?.open == [])
            await it.app.open(key)
            #expect(it.app.workspace?.active == PaneRef(serverID: "s1", target: "default", paneID: "%7"))
            let post = try #require(it.hub.received.first { $0.method == "POST" && $0.url.hasSuffix("/sessions") })
            let body = try JSONDecoder().decode([String: String].self, from: Data(post.body.utf8))
            #expect(body == ["name": "new", "cwd": "/srv/new"])
        }

        @Test func theHubsReasonIsPassedOn() async throws {
            let it = try await ready()
            it.hub.set("POST servers/s1/sessions", .json(#"{"error":"no such directory: /srv/x"}"#, status: 400))
            await #expect(throws: HubError.rejected(status: 400, message: "no such directory: /srv/x")) {
                try await it.app.createSession(name: "new", as: it.new(folder: "/srv/x"))
            }
            #expect(it.app.workspace?.open == [])
        }

        @Test func renamingShowsAtOnce() async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            let row = try #require(it.app.fleet?.row(for: testRef))
            it.hub.set("servers/s1/sessions/rename?target=default", .json(created))
            it.hub.set("servers/s1/sessions", listing([("web", "%1")]))
            try await it.app.rename(row.key, to: "web")
            #expect(it.app.fleet?.row(for: testRef)?.session.name == "web")
            #expect(it.app.workspace?.open == [testRef])
        }

        @Test func killingClosesTheTab() async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            let row = try #require(it.app.fleet?.row(for: testRef))
            it.hub.set("servers/s1/sessions/kill?target=default", .json("{}", status: 500))
            await #expect(throws: HubError.self) { try await it.app.kill(row) }
            #expect(it.app.workspace?.open == [testRef])
            it.hub.set("servers/s1/sessions/kill?target=default", .json("{}", status: 404))
            it.hub.set("servers/s1/sessions", listing([]))
            try await it.app.kill(row)
            #expect(it.app.workspace?.open == [])
            #expect(it.app.fleet?.rows.isEmpty == true)
        }

        @Test(arguments: [true, false]) func killingDropsTheDraft(whileOpen: Bool) async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            it.app.workspace?.drafts[testRef] = Draft(text: "for the old one")
            if !whileOpen { it.app.workspace?.close(testRef) }
            it.hub.set("servers/s1/sessions/kill?target=default", .json("", status: 204))
            try await it.app.kill(try #require(it.app.fleet?.row(for: testRef)))
            #expect(it.app.workspace?.drafts.isEmpty == true)
        }

        @Test func anExpiredSignInWhileManagingAsksAgain() async throws {
            let it = try await ready()
            it.hub.set("servers/s1/sessions/kill?target=default", .json("{}", status: 401))
            await #expect(throws: HubError.unauthorized) {
                try await it.app.kill(try #require(it.app.fleet?.row(for: testRef)))
            }
            #expect(it.app.phase == .signedOut)
        }

        @Test func aNameUsedAgainOpensTheNewSession() async throws {
            let it = try await ready()
            it.hub.set("POST servers/s1/sessions", .json(#"{"name":"api","server":"s1","target":"default","cwd":"/","command":"bash","windows":[]}"#, status: 201))
            it.hub.set("servers/s1/sessions", listing([("api", "%8")]))
            await it.app.open(try await it.app.createSession(name: "api", as: it.new()))
            #expect(it.app.workspace?.active?.paneID == "%8")
        }

        @Test func aSessionGoneBeforeTheAnswerStillLosesItsTab() async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            let row = try #require(it.app.fleet?.row(for: testRef))
            it.hub.set("servers/s1/sessions", listing([]))
            await it.app.fleet?.refresh()
            it.hub.set("servers/s1/sessions/kill?target=default", .json("{}", status: 404))
            try await it.app.kill(row)
            #expect(it.app.workspace?.open == [])
        }

        @Test func anAgentIsAskedForWithItsPermissions() async throws {
            let it = try await ready()
            it.hub.set("POST servers/s1/sessions", .json(created))
            var new = it.new(folder: "/srv", programs: [.claude, .codex])
            new.agent = nil
            new.command = "htop"
            _ = try await it.app.createSession(name: "new", as: new)
            new.agent = .claude
            _ = try await it.app.createSession(name: "new", as: new)
            new.agent = .codex
            new.skipsChecks = false
            _ = try await it.app.createSession(name: "new", as: new)
            let bodies = it.hub.received.filter { $0.method == "POST" && $0.url.hasSuffix("/sessions") }.map(\.body)
            #expect(try bodies.map { try JSONDecoder().decode(Sent.self, from: Data($0.utf8)) } == [
                Sent(cwd: "/srv", command: "htop"),
                Sent(cwd: "/srv", agent: "claude", skipChecks: true),
                Sent(cwd: "/srv", agent: "codex"),
            ])
        }

        private struct Sent: Decodable, Equatable {
            var cwd: String?
            var command: String?
            var agent: String?
            var skipChecks: Bool?
        }

        @Test func aCreatedSessionsChoicesAreRemembered() async throws {
            let it = try await ready()
            var new = it.new(programs: [.claude, .codex])
            new.skipsChecks = false
            new.agent = .codex
            new.skipsChecks = false
            it.hub.set("POST servers/s1/sessions", .json("{}", status: 500))
            await #expect(throws: HubError.self) { try await it.app.createSession(name: "new", as: new) }
            #expect(it.app.settings.lastKind == nil)
            #expect(it.app.settings.usesHostPermissions == [])

            it.hub.set("POST servers/s1/sessions", .json(created))
            _ = try await it.app.createSession(name: "new", as: new)
            #expect(it.app.settings.lastKind == "codex")
            #expect(it.app.settings.usesHostPermissions == ["codex"], "Claude's was changed, but not used")

            new = it.new(programs: [.claude, .codex])
            #expect(new.agent == .codex)
            #expect(!new.skipsChecks)
            new.skipsChecks = true
            _ = try await it.app.createSession(name: "new", as: new)
            #expect(it.app.settings.usesHostPermissions == [])
        }

        @Test(arguments: [(nil, .codex), ("codex", .claude)] as [(String?, Provider)])
        func theOnlyProgramOfAServerIsRememberedToo(last: String?, only: Provider) async throws {
            let it = try await ready()
            it.hub.set("POST servers/s1/sessions", .json(created))
            it.app.settings.lastKind = last
            _ = try await it.app.createSession(name: "new", as: it.new(programs: [only]))
            #expect(it.app.settings.lastKind == only.rawValue)
        }

        // MARK: Conversation or terminal

        private let view = "servers/s1/sessions/view?target=default"

        /// A conversation with two messages that the agent has not read.
        private func unread() async throws -> (AppModelTests.Fixture, SessionRow) {
            let it = AppModelTests.Fixture()
            it.hub.set("servers/s1/sessions", listing([("api", "%1")], conversation: "claude"))
            try await it.openFirst()
            let connection = try #require(it.conversations.first)
            connection.onEvent?(.message(try #require(IncomingMessage(Sample.firstState))))
            for (id, text, unread) in [("a", "read", false), ("b", "first", true), ("c", "second\n/up/a.txt", true)] {
                connection.onEvent?(.message(.item(Item(id: id, kind: .user, text: text, unread: unread))))
            }
            it.app.workspace?.drafts[testRef] = Draft(text: "half")
            return (it, try #require(it.app.fleet?.row(for: testRef)))
        }

        private func box(_ it: AppModelTests.Fixture) -> String? { it.app.workspace?.drafts[testRef]?.text }

        private let putBack = "first\nsecond\n/up/a.txt\nhalf"

        @Test func theWindowChangesOverAtOnce() async throws {
            let it = try await ready()
            it.app.workspace?.openSession(testRef)
            let row = try #require(it.app.fleet?.row(for: testRef))
            it.hub.set(view, .json("{}"))
            for (choice, program) in [(ViewChoice.conversation, "claude"), (.terminal, nil), (.conversation, "codex")] {
                it.hub.set("servers/s1/sessions", listing([("api", "%1")], conversation: program))
                try await it.app.show(row, as: choice, stop: false)
                #expect((it.app.workspace?.conversation(for: testRef) != nil) == (program != nil))
            }
            try await it.app.show(row, as: .restart, stop: true)
            #expect(it.hub.received.filter { $0.url.contains("/view") }.map(\.body) == [
                #"{"name":"api","view":"conversation"}"#, #"{"name":"api","view":"terminal"}"#,
                #"{"name":"api","view":"conversation"}"#, #"{"name":"api","stop":true,"view":"conversation"}"#,
            ])
        }

        /// Another device shows the terminal as well. Switched there, it is that one's.
        @Test(arguments: [true, false]) func aTerminalOpenedHereTakesItsSize(isSwitchedHere: Bool) async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .json("{}"))
            var shared = listing([("api", "%1")])
            shared.body = shared.body.replacingOccurrences(of: #""windows""#, with: #""sizedBy":1,"windows""#)
            it.hub.set("servers/s1/sessions", shared)
            if isSwitchedHere {
                try await it.app.show(row, as: .terminal, stop: true)
            } else {
                await it.app.fleet?.refresh(serverID: "s1")
            }
            let connection = try #require(it.connections.last)
            connection.onEvent?(.open)
            it.app.workspace?.terminal(for: testRef)?.setWanted(GridSize(cols: 50, rows: 40))
            await it.app.fleet?.refresh(serverID: "s1")
            if isSwitchedHere { try await eventually { connection.log == ["open", "reconnect"] } }
            try await Task.sleep(for: .milliseconds(200))
            #expect(connection.log == (isSwitchedHere ? ["open", "reconnect"] : ["open"]))
        }

        @Test(arguments: [409, 501, 502]) func aRefusedSwitchLeavesTheWindowAndSaysWhy(status: Int) async throws {
            let (it, row) = try await unread()
            let session = it.app.workspace?.conversation(for: testRef)
            it.hub.set(view, .json(#"{"error":"Because."}"#, status: status))
            let error = await #expect(throws: HubError.self) { try await it.app.show(row, as: .terminal, stop: true) }
            #expect(error?.localizedDescription == "Because.")
            #expect(it.app.workspace?.conversation(for: testRef) === session)
            // After anything but a refusal the host can still be switching.
            #expect(box(it) == (status == 409 ? "half" : putBack))
        }

        @Test func whatIsReadAndSentDuringTheSwitchCounts() async throws {
            let (it, row) = try await unread()
            let gate = StubURLProtocol.Gate()
            it.hub.set(view, .init(body: "{}", gate: gate))
            let connection = try #require(it.conversations.first)
            async let switched: Void = it.app.show(row, as: .terminal, stop: true)
            try await eventually { it.hub.received.contains { $0.url.contains("/view") } }
            connection.onEvent?(.message(.item(Item(id: "b", kind: .user, text: "first"))))
            connection.onEvent?(.message(.item(Item(id: "d", kind: .user, text: "third", unread: true))))
            it.hub.set("servers/s1/sessions", listing([("api", "%1")]))
            gate.open()
            try await switched
            #expect(box(it) == "second\n/up/a.txt\nthird\nhalf")
        }

        @Test func aRefusalPutsBackIfTheWindowIsATerminalNow() async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .json(#"{"error":"This session is already being switched."}"#, status: 409))
            it.hub.set("servers/s1/sessions", listing([("api", "%1")]))
            try await it.app.show(row, as: .terminal, stop: true)
            #expect(box(it) == putBack)
        }

        @Test func unreadMessagesGoBackToTheMessageBox() async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .json("{}"))
            it.hub.set("servers/s1/sessions", listing([("api", "%1")]))
            try await it.app.show(row, as: .terminal, stop: true)
            #expect(it.app.workspace?.terminal(for: testRef) != nil)
            #expect(box(it) == putBack)
        }

        @Test func aMessageSentHereComesBackOnceAlsoAfterTheWayBack() async throws {
            let (it, row) = try await unread()
            let workspace = try #require(it.app.workspace)
            workspace.sendDraft(testRef)
            let id = try #require(it.conversations.first?.sent.last?.id)
            it.conversations.first?.onEvent?(.message(.item(Item(id: id, kind: .user, text: "half", unread: true))))
            #expect(box(it) == "")
            it.hub.set(view, .json("{}"))
            it.hub.set("servers/s1/sessions", listing([("api", "%1")]))
            try await it.app.show(row, as: .terminal, stop: true)
            #expect(box(it) == putBack)
            it.hub.set("servers/s1/sessions", listing([("api", "%1")], conversation: "claude"))
            try await it.app.show(row, as: .conversation, stop: false)
            #expect(workspace.conversation(for: testRef) != nil)
            #expect(it.conversations.count == 2)
            it.conversations.last?.onEvent?(.message(try #require(IncomingMessage(Sample.firstState))))
            #expect(box(it) == putBack)
        }

        @Test func aSwitchThatOutlastsTheAppsWaitStillCounts() async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .init(failure: .timedOut))
            it.hub.set("servers/s1/sessions", listing([("api", "%1")]))
            try await it.app.show(row, as: .terminal, stop: true)
            #expect(it.app.workspace?.terminal(for: testRef) != nil)
            #expect(box(it) == putBack)
        }

        /// The host may still be at it.
        @Test func unreadMessagesAreKeptIfTheAnswerIsLost() async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .init(failure: .networkConnectionLost))
            await #expect(throws: HubError.unreachable) { try await it.app.show(row, as: .terminal, stop: true) }
            #expect(it.app.workspace?.conversation(for: testRef) != nil)
            #expect(box(it) == putBack)
        }

        @Test(arguments: [200, 409]) func unreadMessagesAreKeptIfTheListingFails(status: Int) async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .json("{}", status: status))
            it.hub.set("servers/s1/sessions", .init(failure: .timedOut))
            try? await it.app.show(row, as: .terminal, stop: true)
            #expect(box(it) == putBack)
        }

        /// A new session can have its id.
        @Test func nothingIsPutBackForASessionThatIsGone() async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .init(failure: .networkConnectionLost))
            it.hub.set("servers/s1/sessions", listing([]))
            await #expect(throws: HubError.unreachable) { try await it.app.show(row, as: .terminal, stop: true) }
            #expect(box(it) == "half")
        }

        @Test func whatAFailedSwitchPutBackIsNotPutBackAgain() async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .json(#"{"error":"Because."}"#, status: 502))
            for _ in 1...2 { try? await it.app.show(row, as: .terminal, stop: true) }
            #expect(it.app.workspace?.conversation(for: testRef) != nil)
            #expect(box(it) == putBack)
        }

        @Test(arguments: [["b", "c"], ["c", "b"]])
        func whatIsReadAfterAFailedSwitchLeavesTheBox(order: [String]) async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .json(#"{"error":"Because."}"#, status: 502))
            try? await it.app.show(row, as: .terminal, stop: true)
            let texts = ["b": "first", "c": "second\n/up/a.txt"]
            for id in order {
                it.conversations.first?.onEvent?(.message(.item(Item(id: id, kind: .user, text: texts[id]!))))
                #expect(box(it)?.contains(texts[id]!) == false)
            }
            #expect(box(it) == "half")
        }

        @Test func whatIsReadDuringTheListingIsNotPutBack() async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .json(#"{"error":"Because."}"#, status: 502))
            let gate = StubURLProtocol.Gate()
            it.hub.set("servers/s1/sessions", .init(body: listing([("api", "%1")], conversation: "claude").body, gate: gate))
            func listings() -> Int { it.hub.received.count { $0.url.contains("/sessions") && $0.method == "GET" } }
            let before = listings()
            async let switched: Void = it.app.show(row, as: .terminal, stop: true)
            try await eventually { listings() > before }
            it.conversations.first?.onEvent?(.message(.item(Item(id: "b", kind: .user, text: "first"))))
            gate.open()
            try? await switched
            #expect(box(it) == "second\n/up/a.txt\nhalf")
        }

        /// The agent has not read them, but the host still has them.
        @Test func whatIsStillListedAfterAFailedSwitchLeavesTheBox() async throws {
            let (it, row) = try await unread()
            it.hub.set(view, .json(#"{"error":"Because."}"#, status: 502))
            try? await it.app.show(row, as: .terminal, stop: true)
            let session = try #require(it.app.workspace?.conversation(for: testRef))
            let state = try #require(session.state)
            it.conversations.first?.onEvent?(.message(.state(state, items: session.items, earlier: false)))
            #expect(box(it) == "half")
        }

        /// Only the last few of many tabs stay connected on a small screen.
        private func disconnected(patience: Duration = .seconds(10)) async throws -> AppModelTests.Fixture {
            let it = AppModelTests.Fixture(patience: patience)
            it.hub.set("servers/s1/sessions", listing((1...6).map { ("api\($0)", "%\($0)") }, conversation: "claude"))
            try await it.openFirst()
            let first = try #require(it.conversations.first)
            first.onEvent?(.message(try #require(IncomingMessage(Sample.firstState))))
            first.onEvent?(.message(.item(Item(id: "b", kind: .user, text: "first", unread: true))))
            for number in 2...6 {
                it.app.workspace?.openSession(PaneRef(serverID: "s1", target: "default", paneID: "%\(number)"))
            }
            #expect(first.log == ["open", "close"])
            return it
        }

        @Test func aTabIsConnectedBeforeItsConversationIsSwitched() async throws {
            let it = try await disconnected()
            async let connected = it.app.connectedConversation(testRef)
            try await eventually { it.conversations.first?.log.starts(with: ["open", "close", "open"]) == true }
            #expect(it.app.workspace?.active == testRef)
            it.conversations.first?.onEvent?(.message(try #require(IncomingMessage(Sample.firstState))))
            let session = try #require(try await connected)
            #expect(session.phase == .live)
            #expect(session.items.count(where: \.unread) == 0, "read meanwhile")
        }

        @Test func aConversationThatDoesNotConnectIsNotSwitched() async throws {
            let it = try await disconnected(patience: .milliseconds(20))
            let error = await #expect(throws: (any Error).self) { try await it.app.connectedConversation(testRef) }
            #expect(error?.localizedDescription == "This conversation is not connected right now.")
        }

        /// Switched by the host, they would be gone.
        @Test(arguments: [true, false]) func aRestartWithUnreadMessagesIsLeftToTheConversation(stop: Bool) async throws {
            let (it, row) = try await unread()
            try await it.app.show(row, as: .restart, stop: stop)
            #expect(it.conversations.first?.sent == [OutgoingMessage(.restart, stop: stop)])
            it.conversations.first?.onEvent?(.dropped)
            let error = await #expect(throws: (any Error).self) { try await it.app.show(row, as: .restart, stop: stop) }
            #expect(error?.localizedDescription == "This conversation is not connected right now.")
            #expect(!it.hub.received.contains { $0.url.contains("/view") })
            #expect(box(it) == "half")
        }

        @Test func aServerWithOnlyTerminalsChangesNoChoice() async throws {
            let it = try await ready()
            it.hub.set("POST servers/s1/sessions", .json(created))
            it.app.settings.lastKind = "codex"
            _ = try await it.app.createSession(name: "new", as: it.new())
            #expect(it.app.settings.lastKind == "codex")
        }
    }
}

extension AppModelTests.Fixture {
    fileprivate func new(folder: String = "", programs: [Provider]? = nil) -> NewSession {
        var new = NewSession(on: ServerSummary(id: "s1", name: "host", conversations: programs), settings: app.settings)
        new.folder = folder
        return new
    }
}
