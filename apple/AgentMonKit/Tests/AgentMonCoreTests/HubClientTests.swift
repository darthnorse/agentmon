@testable import AgentMonCore
import Foundation
import Testing
import TestSupport

private let key = SessionKey(serverID: "s1", target: "default", session: "api")

@Suite struct HubClientTests {
    @Test func signInStoresTheTokenAndSendsIt() async throws {
        let hub = try hub(
            token: nil,
            .json(me, headers: ["Set-Cookie": "agentmon_session=T1; Path=/; HttpOnly; Secure; SameSite=Lax"]),
            .json("[]"))
        let info = try await hub.client.login(username: "dev", password: "pw")
        _ = try await hub.client.servers()

        #expect(info.csrfToken == "csrf-1")
        #expect(hub.tokens.load() == "T1")
        let sent = hub.script.received
        #expect(sent[0].method == "POST")
        #expect(sent[0].url.hasSuffix("/api/v1/auth/login"))
        #expect(sent[0].headers["Cookie"] == nil)
        #expect(sent[0].body.contains(#""password":"pw""#))
        #expect(sent[1].headers["Cookie"] == "agentmon_session=T1")
        #expect(sent.allSatisfy { $0.headers["Origin"] == nil })
    }

    @Test func onlyChangesCarryTheCSRFToken() async throws {
        let hub = try hub(.json(me), .json("", status: 204), .json("[]"))
        _ = try await hub.client.me()
        try await hub.client.markSeen(key)
        _ = try await hub.client.servers()

        let sent = hub.script.received
        #expect(sent[1].headers["X-CSRF-Token"] == "csrf-1")
        #expect(sent[0].headers["X-CSRF-Token"] == nil)
        #expect(sent[2].headers["X-CSRF-Token"] == nil)
    }

    @Test func aStaleCSRFTokenIsRefreshedOnce() async throws {
        let hub = try hub(.json(#"{"error":"csrf"}"#, status: 403), .json(me), .json("", status: 204))
        try await hub.client.markSeen(key)
        #expect(hub.script.received.map(\.method) == ["POST", "GET", "POST"])
        #expect(hub.script.received[2].headers["X-CSRF-Token"] == "csrf-1")
    }

    @Test func aSecondCSRFRefusalIsReported() async throws {
        let refused = StubURLProtocol.Reply.json(#"{"error":"csrf"}"#, status: 403)
        let hub = try hub(refused, .json(me), refused)
        await #expect(throws: HubError.rejected(status: 403, message: "csrf")) {
            try await hub.client.markSeen(key)
        }
        #expect(hub.script.received.count == 3)
    }

    @Test func anExpiredSessionClearsTheToken() async throws {
        let hub = try hub(.json(#"{"error":"unauthorized"}"#, status: 401), .json("[]"))
        await #expect(throws: HubError.unauthorized) { try await hub.client.servers() }
        #expect(hub.tokens.load() == nil)
        _ = try await hub.client.servers()
        #expect(hub.script.received[1].headers["Cookie"] == nil)
    }

    @Test func aLateRefusalLeavesANewerSignInAlone() async throws {
        let hub = try hub(.json(#"{"error":"unauthorized"}"#, status: 401))
        hub.tokens.save("newer")
        await #expect(throws: HubError.unauthorized) { try await hub.client.servers() }
        #expect(hub.tokens.load() == "newer")
    }

    @Test func aWrongPasswordIsNotAnExpiredSession() async throws {
        let hub = try hub(
            .json(#"{"error":"invalid credentials"}"#, status: 401),
            .json(#"{"error":"current password is incorrect"}"#, status: 401))
        await #expect(throws: HubError.rejected(status: 401, message: "invalid credentials")) {
            try await hub.client.login(username: "dev", password: "pw")
        }
        await #expect(throws: HubError.rejected(status: 401, message: "current password is incorrect")) {
            try await hub.client.changePassword(current: "a", new: "b")
        }
        #expect(hub.tokens.load() == "T0")
    }

    @Test func reportsWhatWentWrong() async throws {
        let hub = try hub(
            .json(#"{"error":"too many attempts"}"#, status: 429),
            .json(#"{"error":"name is taken"}"#, status: 400),
            .json("<html>Bad gateway</html>", status: 502),
            .init(failure: .networkConnectionLost),
            .json("not json"))
        await #expect(throws: HubError.tooManyAttempts) {
            try await hub.client.login(username: "dev", password: "pw")
        }
        await #expect(throws: HubError.rejected(status: 400, message: "name is taken")) {
            try await hub.client.createSession(serverID: "s1", name: "a", cwd: nil, command: nil)
        }
        await #expect(throws: HubError.rejected(status: 502, message: "The hub answered with error 502.")) {
            try await hub.client.servers()
        }
        await #expect(throws: HubError.unreachable) { try await hub.client.servers() }
        await #expect(throws: HubError.rejected(status: 200, message: "The hub sent an answer this app does not understand.")) {
            try await hub.client.servers()
        }
        #expect(hub.tokens.load() == "T0")
    }

    @Test func neverFollowsARedirectWithTheToken() async throws {
        let hub = try hub(.json("", status: 302, headers: ["Location": "https://elsewhere.example/"]))
        await #expect(throws: HubError.rejected(status: 302, message: "The hub answered with error 302.")) {
            try await hub.client.servers()
        }
        #expect(hub.script.received.count == 1)
    }

    @Test func killingASessionThatIsGoneSucceeds() async throws {
        let hub = try hub(.json(#"{"error":"no such session"}"#, status: 404))
        try await hub.client.killSession(key)
        #expect(hub.script.received[0].body == #"{"name":"api"}"#)
    }

    @Test func signingOutForgetsTheTokenEvenOffline() async throws {
        let hub = try hub(.init(failure: .notConnectedToInternet))
        await #expect(throws: HubError.unreachable) { try await hub.client.logout() }
        #expect(hub.tokens.load() == nil)
    }

    @Test func signingOutForgetsTheStoredTokenBeforeTheHubAnswers() async throws {
        var slow = StubURLProtocol.Reply.json("", status: 204)
        slow.delay = 0.3
        let hub = try hub(slow)
        let logout = Task { try await hub.client.logout() }
        try await eventually { !hub.script.received.isEmpty }
        #expect(hub.tokens.load() == nil)
        #expect(hub.script.received[0].headers["Cookie"]?.hasPrefix("agentmon_session=") == true)
        hub.tokens.save("newer")
        try await logout.value
        #expect(hub.tokens.load() == "newer")
    }

    @Test func sessionRequests() async throws {
        let session = #"{"name":"b","server":"s1","target":"work","cwd":"/","command":"bash","windows":[]}"#
        let hub = try hub(.json("[\(session)]"), .json(session), .json(session))
        #expect(try await hub.client.sessions(serverID: "s 1/x").map(\.name) == ["b"])
        _ = try await hub.client.createSession(serverID: "s1", name: "b", cwd: "/tmp", command: nil)
        _ = try await hub.client.renameSession(SessionKey(serverID: "s1", target: "work", session: "a"), to: "b")

        let sent = hub.script.received
        #expect(sent[0].url.hasSuffix("/api/v1/servers/s%201%2Fx/sessions"))
        #expect(sent[1].body == #"{"cwd":"\/tmp","name":"b"}"#)
        #expect(sent[2].url.hasSuffix("/api/v1/servers/s1/sessions/rename?target=work"))
        #expect(sent[2].body == #"{"from":"a","to":"b"}"#)
    }

    @Test func startingAConversationCanSkipTheChecks() async throws {
        let session = #"{"name":"b","server":"s1","target":"work","cwd":"/","command":"claude","windows":[]}"#
        let hub = try hub(
            .json(session), .json(session), .json(#"{"error":"codex was not found on this host"}"#, status: 400))
        _ = try await hub.client.createSession(serverID: "s1", name: "b", cwd: nil, command: nil, agent: .claude, skipChecks: true)
        _ = try await hub.client.createSession(serverID: "s1", name: "b", cwd: nil, command: nil, agent: .codex, skipChecks: false)
        await #expect(throws: HubError.rejected(status: 400, message: "codex was not found on this host")) {
            try await hub.client.createSession(serverID: "s1", name: "b", cwd: nil, command: nil, agent: .codex)
        }
        #expect(hub.script.received.prefix(2).map(\.body) == [
            #"{"agent":"claude","name":"b","skipChecks":true}"#, #"{"agent":"codex","name":"b"}"#,
        ])
    }

    @Test func switchingTheView() async throws {
        let session = #"{"name":"api","server":"s1","target":"default","cwd":"/","command":"claude","windows":[]}"#
        let hub = try hub(.json(session, status: 201), .json(session, status: 201))
        try await hub.client.setView(key, conversation: true, stop: false)
        try await hub.client.setView(key, conversation: false, stop: true)
        let sent = hub.script.received
        #expect(sent.allSatisfy { $0.url.hasSuffix("/api/v1/servers/s1/sessions/view?target=default") })
        #expect(sent.map(\.body) == [
            #"{"name":"api","view":"conversation"}"#, #"{"name":"api","stop":true,"view":"terminal"}"#,
        ])
        #expect(sent.allSatisfy { $0.timeout > 45 }, "25 s for the switch, 20 s for the list after it")
    }

    @Test(arguments: [409, 501, 502]) func whyTheViewStayedIsPassedOn(status: Int) async throws {
        let hub = try hub(.json(#"{"error":"The agent is working."}"#, status: status))
        let error = await #expect(throws: HubError.self) {
            try await hub.client.setView(key, conversation: true, stop: false)
        }
        #expect(error?.localizedDescription == "The agent is working.")
    }

    @Test func buildsWebSocketRequests() async throws {
        let hub = try hub()
        let request = try await hub.client.request(
            path: ["servers", "s1", "panes", "%12", "io"], query: ["target": "a+b&c"], webSocket: true)
        #expect(request.url!.scheme == "wss")
        #expect(request.url!.absoluteString.hasSuffix("/api/v1/servers/s1/panes/%2512/io?target=a%2Bb%26c"))
        #expect(request.value(forHTTPHeaderField: "Cookie") == "agentmon_session=T0")
    }

    @Test func errorsCarryNoSecrets() async throws {
        let hub = try hub(token: "secret-token", .init(failure: .timedOut), .json("oops", status: 500))
        for _ in 0..<2 {
            do {
                _ = try await hub.client.login(username: "dev", password: "secret-password")
                Issue.record("expected an error")
            } catch {
                let text = String(describing: error) + String(reflecting: error) + error.localizedDescription
                #expect(!text.contains("secret"))
            }
        }
    }
}
