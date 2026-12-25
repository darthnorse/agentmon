@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

private let mustChange = #"{"principalId":"p","username":"dev","displayName":"Dev","csrfToken":"c","mustChangePassword":true}"#
private let oneServer = StubURLProtocol.Reply.json(#"[{"id":"s1","name":"one","labels":[],"enabled":true}]"#)
private let expired = StubURLProtocol.Reply.json(#"{"error":"unauthorized"}"#, status: 401)

@MainActor @Suite struct AppModelTests {
    @MainActor final class Fixture {
        let hub = StubHub()
        let tokens: MemoryTokenStore
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        var connections: [RecordingConnection] = []
        var conversations: [RecordingConversation] = []
        private(set) var app: AppModel!

        init(token: String? = "T", savedAddress: Bool = true, patience: Duration = .seconds(10)) {
            let tokens = MemoryTokenStore(token)
            self.tokens = tokens
            if savedAddress { defaults.set("https://\(hub.host)", forKey: "hubAddress") }
            hub.set("me", .json(me))
            hub.set("seen", .json("", status: 204))
            hub.set("auth/logout", .json("", status: 204))
            // Says nothing while a test runs. Each answer would clear every status.
            hub.set("events", StubURLProtocol.Reply(body: "", delay: 60))
            hub.set("servers", oneServer)
            hub.set("servers/s1/sessions", listing([("api", "%1")]))
            app = AppModel(
                settings: Settings(defaults), allowLocalHTTP: false, configuration: hub.configuration, patience: patience,
                makeTokens: { _ in tokens },
                makeConnection: { [weak self] _, _ in
                    let connection = RecordingConnection()
                    self?.connections.append(connection)
                    return connection
                },
                makeConversation: { [weak self] _, _ in
                    let connection = RecordingConversation()
                    self?.conversations.append(connection)
                    return connection
                })
        }

        func openFirst() async throws {
            await app.launch()
            try await eventually { self.app.fleet?.rows.isEmpty == false }
            app.workspace?.presentation = .narrowSession
            app.workspace?.openSession(testRef)
        }

        var seenPosts: Int { hub.received.count { $0.url.hasSuffix("/seen") } }
    }

    @Test func aStoredSignInGoesStraightToTheSessions() async throws {
        let it = Fixture()
        #expect(it.app.phase == .launching)
        await it.app.launch()
        #expect(it.app.phase == .ready)
        try await eventually { it.app.fleet?.rows.count == 1 }
    }

    @Test func withoutASignInTheAddressIsStillRemembered() async {
        let it = Fixture(token: nil)
        await it.app.launch()
        #expect(it.app.phase == .signedOut)
        #expect(it.app.settings.hubAddress == "https://\(it.hub.host)")
        #expect(it.hub.received.isEmpty)
        let new = Fixture(token: nil, savedAddress: false)
        await new.app.launch()
        #expect(new.app.phase == .signedOut)
    }

    @Test func anExpiredSignInAtLaunchAsksAgain() async {
        let it = Fixture()
        it.hub.set("me", expired)
        await it.app.launch()
        #expect(it.app.phase == .signedOut)
        #expect(it.tokens.load() == nil)
    }

    @Test func anExpiredSignInLaterClosesEverything() async throws {
        let it = Fixture()
        try await it.openFirst()
        #expect(it.connections[0].log == ["open"])
        it.hub.set("servers", expired)
        await it.app.fleet?.refresh()
        #expect(it.app.phase == .signedOut)
        #expect(it.connections[0].log == ["open", "close"])
        #expect(it.app.workspace == nil)
        #expect(it.app.fleet == nil)
    }

    @Test func anUnreachableHubIsNotASignOut() async throws {
        let it = Fixture()
        it.hub.set("me", .init(failure: .cannotFindHost))
        it.hub.set("servers", .init(failure: .cannotFindHost))
        await it.app.launch()
        #expect(it.app.phase == .ready)
        try await eventually { it.app.fleet?.isOffline == true }
        #expect(it.tokens.load() == "T")
    }

    @Test func signingInRemembersTheHub() async throws {
        let it = Fixture(token: nil, savedAddress: false)
        it.hub.set("auth/login", .json(me, headers: ["Set-Cookie": "agentmon_session=T1; Path=/"]))
        await it.app.launch()
        try await it.app.signIn(address: it.hub.host, username: "dev", password: "pw")
        #expect(it.app.phase == .ready)
        #expect(it.tokens.load() == "T1")
        #expect(it.defaults.string(forKey: "hubAddress") == "https://\(it.hub.host)")
    }

    @Test func anotherHubStartsWithoutTheLastOnesPanes() async throws {
        let it = Fixture(token: nil)
        it.hub.set("auth/login", .json(me, headers: ["Set-Cookie": "agentmon_session=N; Path=/"]))
        it.app.settings.openPanes = [testRef]
        it.app.settings.conversationPanes = [testRef]
        try await it.app.signIn(address: it.hub.host, username: "dev", password: "p")
        #expect(it.app.settings.openPanes == [testRef])
        #expect(it.app.settings.conversationPanes == [testRef])
        it.app.settings.hubAddress = "https://other.example"
        try await it.app.signIn(address: it.hub.host, username: "dev", password: "p")
        #expect(it.app.settings.openPanes == [])
        #expect(it.app.settings.conversationPanes == [])
    }

    @Test func aSessionOpenedInTheBackgroundWaits() async throws {
        let it = Fixture()
        it.hub.set("servers/s1/sessions", listing([("api", "%1"), ("web", "%2")]))
        try await it.openFirst()
        it.app.enteredBackground()
        it.app.workspace?.openSession(PaneRef(serverID: "s1", target: "default", paneID: "%2"))
        #expect(it.connections.last?.log == [])
        it.app.enteredForeground()
        #expect(it.connections.last?.log == ["open"])
    }

    @Test func aConversationOpenedInTheBackgroundWaits() async throws {
        let it = Fixture()
        it.hub.set("servers/s1/sessions", listing([("api", "%1")], conversation: "codex"))
        await it.app.launch()
        try await eventually { it.app.fleet?.rows.isEmpty == false }
        it.app.enteredBackground()
        it.app.workspace?.openSession(testRef)
        #expect(it.conversations.map(\.log) == [[]])
        it.app.enteredForeground()
        #expect(it.conversations.map(\.log) == [["open"]])
        #expect(it.connections.isEmpty)
    }

    @Test func theListCountsAfterTheBackground() async throws {
        let it = Fixture()
        await it.app.launch()
        it.app.states.isConnected = true
        it.app.enteredBackground()
        #expect(!it.app.states.isConnected)
    }

    @Test func aFailedSignInStaysOnTheForm() async throws {
        let it = Fixture(token: nil)
        it.hub.set("auth/login", .json(#"{"error":"invalid credentials"}"#, status: 401))
        await it.app.launch()
        await #expect(throws: HubError.rejected(status: 401, message: "invalid credentials")) {
            try await it.app.signIn(address: it.hub.host, username: "dev", password: "pw")
        }
        await #expect(throws: HubAddress.Problem.insecure) {
            try await it.app.signIn(address: "http://\(it.hub.host)", username: "dev", password: "pw")
        }
        #expect(it.app.phase == .signedOut)
    }

    @Test func aPasswordThatMustChangeComesFirst() async throws {
        let it = Fixture()
        it.hub.set("me", .json(mustChange))
        it.hub.set("auth/password", .json("", status: 204))
        await it.app.launch()
        #expect(it.app.phase == .mustChangePassword)
        #expect(!it.hub.received.contains { $0.url.hasSuffix("/servers") })
        try await it.app.changePassword(current: "old", new: "new password")
        #expect(it.app.phase == .ready)
    }

    @Test func signingOutForgetsEverything() async throws {
        let it = Fixture()
        try await it.openFirst()
        await it.app.signOut()
        #expect(it.app.phase == .signedOut)
        #expect(it.tokens.load() == nil)
        #expect(it.connections[0].log == ["open", "close"])
        #expect(it.app.fleet == nil && it.app.workspace == nil)
        #expect(it.hub.received.contains { $0.url.hasSuffix("/auth/logout") })
    }

    private func signInAgain(_ it: Fixture) async throws {
        it.hub.set("servers", oneServer)
        it.hub.set("auth/login", .json(me, headers: ["Set-Cookie": "agentmon_session=T2; Path=/"]))
        try await it.app.signIn(address: it.hub.host, username: "dev", password: "pw")
    }

    @Test func anExpiredSignInKeepsTheDrafts() async throws {
        let it = Fixture()
        try await it.openFirst()
        it.app.workspace?.drafts[testRef] = Draft(text: "half")
        it.hub.set("servers", expired)
        await it.app.fleet?.refresh()
        #expect(it.app.phase == .signedOut)
        try await signInAgain(it)
        #expect(it.app.workspace?.drafts[testRef]?.text == "half")
        await it.app.signOut()
        try await signInAgain(it)
        #expect(it.app.workspace?.drafts.isEmpty == true)
    }

    @Test func aMessageSentBeforeTheSignInExpiredKeepsItsId() async throws {
        let it = Fixture()
        it.hub.set("servers/s1/sessions", listing([("api", "%1")], conversation: "claude"))
        try await it.openFirst()
        it.conversations.last?.onEvent?(.message(IncomingMessage(Sample.firstState)!))
        it.app.workspace?.drafts[testRef] = Draft(text: "look")
        it.app.workspace?.sendDraft(testRef)
        let sent = try #require(it.conversations.last?.sent.last)
        it.hub.set("servers", expired)
        await it.app.fleet?.refresh()
        try await signInAgain(it)
        it.app.workspace?.presentation = .narrowSession
        it.conversations.last?.onEvent?(.message(IncomingMessage(Sample.firstState)!))
        it.app.workspace?.sendDraft(testRef)
        #expect(it.conversations.count == 2)
        #expect(it.conversations.last?.sent == [sent])
    }

    @Test func aLateRefusalDoesNotUndoANewerSignIn() async throws {
        let it = Fixture()
        try await it.openFirst()
        it.hub.set("servers", .init(status: 401, body: "{}", delay: 0.3))
        let before = it.hub.received.count
        let old = try #require(it.app.fleet)
        let slow = Task { await old.refresh() }
        try await eventually { it.hub.received.count > before }
        await it.app.signOut()
        try await signInAgain(it)
        await slow.value
        #expect(it.app.phase == .ready)
    }

    @Test func theBackgroundGivesSizesBack() async throws {
        let it = Fixture()
        try await it.openFirst()
        it.app.enteredBackground()
        #expect(it.connections[0].log == ["open", "close"])
        it.app.enteredForeground()
        #expect(it.connections[0].log == ["open", "close", "open"])
    }

    @Test func openingASessionMarksItSeen() async throws {
        let it = Fixture()
        let key = SessionKey(serverID: "s1", target: "default", session: "api")
        try await it.openFirst()
        try await eventually { it.seenPosts == 1 }
        it.app.receive(.change(StateEventFrame(server: "s1", target: "default", session: "api", state: .done)))
        #expect(it.app.states.state(of: key, listed: nil) == .idle)
        try await eventually { it.seenPosts == 2 }
        it.app.workspace?.close(testRef)
        it.app.receive(.change(StateEventFrame(server: "s1", target: "default", session: "api", state: .done)))
        #expect(it.app.states.state(of: key, listed: nil) == .done)
    }

    private let api = SessionKey(serverID: "s1", target: "default", session: "api")
    private func frame(_ state: SessionState) -> StateEventFrame {
        StateEventFrame(server: "s1", target: "default", session: "api", state: state)
    }

    @Test func whatWasWatchedToTheEndStaysSeen() async throws {
        let it = Fixture()
        try await it.openFirst()
        try await eventually { it.seenPosts == 1 }
        it.app.receive(.change(frame(.working)))
        it.app.receive(.change(frame(.done)))
        it.app.workspace?.presentation = .narrowHome
        #expect(it.app.states.state(of: api, listed: nil) == .idle)
    }

    @Test func finishingWhileTheStreamWasDownIsSeenToo() async throws {
        let it = Fixture()
        try await it.openFirst()
        try await eventually { it.seenPosts == 1 }
        it.app.receive(.snapshot([frame(.done)]))
        try await eventually { it.seenPosts == 2 }
        it.app.workspace?.presentation = .narrowHome
        #expect(it.app.states.state(of: api, listed: nil) == .idle)
    }

    @Test func aMacThatIsNotInFrontStartsItsStreamInTheBackground() async throws {
        let it = Fixture()
        it.app.isInFront(false)
        await it.app.launch()
        try await eventually { it.hub.received.contains { $0.url.contains("/events") } }
        #expect(it.hub.received.first { $0.url.contains("/events") }?.url.hasSuffix("?background=1") == true)
    }

    @Test func aPhoneThatLeftDuringLaunchStaysQuiet() async throws {
        let it = Fixture()
        it.app.settings.openPanes = [testRef]
        it.app.enteredBackground()
        await it.app.launch()
        #expect(it.app.phase == .ready)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!it.hub.received.contains { $0.url.hasSuffix("/servers") || $0.url.contains("/events") })
        #expect(it.connections.allSatisfy { $0.log.last != "open" })
        it.app.enteredForeground()
        try await eventually { it.hub.received.contains { $0.url.hasSuffix("/servers") } }
    }

    @Test func theFocusFollowsARename() async throws {
        let it = Fixture()
        try await it.openFirst()
        it.hub.set("servers/s1/sessions", listing([("web", "%1")]))
        await it.app.fleet?.refresh()
        it.app.receive(.change(StateEventFrame(server: "s1", target: "default", session: "web", state: .done)))
        #expect(it.app.states.state(of: SessionKey(serverID: "s1", target: "default", session: "web"), listed: nil) == .idle)
    }
}

@Suite struct SessionListTests {
    private let servers = ["a", "b", "c"].map {
        ServerSummary(id: $0, name: "host \($0)")
    }

    private func row(_ server: Int, _ name: String) -> SessionRow {
        let pane = Pane(id: "%\(name)", command: "bash", cwd: "/", width: nil, height: nil)
        let session = Session(
            name: name, target: "t", cwd: "/src/\(name)", command: "bash",
            windows: [], state: .unknown, sizedBy: 0)
        return SessionRow(server: servers[server], session: session, pane: pane, paneCount: 1)
    }

    private func groups(_ states: [String: SessionState], query: String = "", blockedFirst: Bool = true) -> [String] {
        let rows = [row(0, "x"), row(0, "y"), row(1, "z")]
        return hostGroups(servers, rows, query: query, blockedFirst: blockedFirst) { states[$0.session.name] ?? .idle }
            .map { "\($0.server.id): \($0.rows.map(\.session.name).joined(separator: " "))" }
    }

    @Test func groupsByHostAndKeepsEmptyHosts() {
        #expect(groups([:]) == ["a: x y", "b: z", "c: "])
    }

    @Test func blockedSessionsAndTheirHostsComeFirst() {
        #expect(groups(["y": .blocked]) == ["a: y x", "b: z", "c: "])
        #expect(groups(["z": .blocked, "y": .working]) == ["b: z", "a: y x", "c: "])
    }

    @Test func theOrderCanStayPut() {
        #expect(groups(["z": .blocked, "y": .blocked], blockedFirst: false) == ["a: x y", "b: z", "c: "])
    }

    @Test func searchMatchesNameHostAndFolder() {
        #expect(groups([:], query: "Z") == ["b: z"])
        #expect(groups([:], query: "host A") == ["a: x y"])
        #expect(groups([:], query: "src/y") == ["a: y"])
        #expect(groups([:], query: "nothing") == [])
    }
}
