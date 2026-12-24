@testable import AgentMonCore
import Testing

@Suite struct SessionRulesTests {
    private let server = ServerSummary(id: "s1", name: "alpha")

    private func session(_ name: String, command: String = "bash", windows: [Window]) -> Session {
        Session(name: name, target: "default", cwd: "/", command: command,
                windows: windows, state: .unknown, sizedBy: 0)
    }

    private func window(_ panes: (id: String, command: String)...) -> Window {
        Window(panes: panes.map {
            Pane(id: $0.id, command: $0.command, cwd: "/", width: nil, height: nil)
        })
    }

    @Test func onlyDoneIsMasked() {
        #expect(presented(.done, seen: false, focused: false) == .done)
        #expect(presented(.done, seen: true, focused: false) == .idle)
        #expect(presented(.done, seen: false, focused: true) == .idle)
        for state in SessionState.allCases where state != .done {
            #expect(presented(state, seen: true, focused: true) == state)
        }
    }

    @Test func blockedFirstIsStable() {
        let items: [(id: String, state: SessionState)] = [
            ("a", .idle), ("b", .blocked), ("c", .done), ("d", .blocked), ("e", .idle),
        ]
        #expect(blockedFirst(items, state: \.state).map(\.id) == ["b", "d", "c", "a", "e"])
    }

    @Test func alertsOnEnteringBlocked() {
        for previous in [nil, .working, .done, .idle, .unknown] as [SessionState?] {
            #expect(isAlertTransition(from: previous, to: .blocked, isFocused: false, alertOnDone: false))
        }
        #expect(!isAlertTransition(from: .blocked, to: .blocked, isFocused: false, alertOnDone: true))
        #expect(!isAlertTransition(from: .working, to: .blocked, isFocused: true, alertOnDone: false))
    }

    @Test func alertsOnDoneOnlyWhenAsked() {
        #expect(isAlertTransition(from: .working, to: .done, isFocused: false, alertOnDone: true))
        #expect(isAlertTransition(from: nil, to: .done, isFocused: false, alertOnDone: true))
        #expect(!isAlertTransition(from: .working, to: .done, isFocused: false, alertOnDone: false))
        #expect(!isAlertTransition(from: .working, to: .done, isFocused: true, alertOnDone: true))
        #expect(!isAlertTransition(from: .done, to: .done, isFocused: false, alertOnDone: true))
    }

    @Test func otherStatesNeverAlert() {
        #expect(!isAlertTransition(from: .blocked, to: .working, isFocused: false, alertOnDone: true))
        #expect(!isAlertTransition(from: .done, to: .idle, isFocused: false, alertOnDone: true))
        #expect(!isAlertTransition(from: nil, to: .unknown, isFocused: false, alertOnDone: true))
    }

    @Test func sessionNames() {
        for name in ["a", "7", "api-refactor_2", String(repeating: "a", count: 64)] {
            #expect(isValidSessionName(name), "\(name)")
        }
        for name in ["", "-a", "_a", "a b", "a.b", "a:b", "é", "a\n", String(repeating: "a", count: 65)] {
            #expect(!isValidSessionName(name), "\(name)")
        }
    }

    @Test func oneRowPerSessionShowingItsFirstPane() {
        let rows = sessionRows([server], ["s1": [
            session("split", command: "codex", windows: [
                window(("%1", "claude"), ("%2", "codex")), window(("%3", "bash")),
            ]),
            session("empty", windows: []),
            session("bare", windows: [window()]),
        ], "gone": [session("x", windows: [window(("%9", "claude"))])]])

        #expect(rows.count == 1)
        #expect(rows[0].ref == PaneRef(serverID: "s1", target: "default", paneID: "%1"))
        #expect(rows[0].key == SessionKey(serverID: "s1", target: "default", session: "split"))
        #expect(rows[0].paneCount == 2)
        #expect(rows[0].provider == .claude)
    }

    @Test func providerMatchesExactProcessNamesOnly() {
        #expect(Provider(command: "claude") == .claude)
        #expect(Provider(command: "codex") == .codex)
        for command in ["node", "bash", "", "claude-wrapper"] {
            #expect(Provider(command: command) == nil)
        }
    }

    @Test(arguments: [("claude", "node", Provider.claude), ("codex", "claude", .codex), (nil, "claude", .claude), (nil, "node", nil)])
    func aConversationNamesItsProvider(conversation: String?, command: String, expected: Provider?) {
        let pane = Pane(
            id: "%1", command: command, cwd: "/", width: nil, height: nil,
            conversation: conversation.flatMap(Provider.init(rawValue:)))
        let row = SessionRow(server: server, session: session("a", windows: []), pane: pane, paneCount: 1)
        #expect(row.provider == expected)
    }

    @Test func keysDoNotCollide() {
        #expect(SessionKey(serverID: "s", target: "a", session: "b c") != SessionKey(serverID: "s", target: "a b", session: "c"))
    }
}
