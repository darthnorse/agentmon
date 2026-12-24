#if os(macOS)
    import AppKit
    import SwiftUI
    import Testing
    import TestSupport

    @testable import AgentMonCore
    @testable import AgentMonUI

    @MainActor @Suite final class ModeMenuTests {
        private let connection = RecordingConversation()
        private lazy var session = ConversationSession(ref: testRef, connection: connection, refresh: {})
        private let screen = ListScreen()
        private var questions: [ModeChoices.Question] = []

        /// Shows the menu's rows in a window, as a menu that is open blocks everything else.
        private func report(
            mode: String = "ask", model: String = "opus", agent: String = "claude", status: String = "idle"
        ) throws {
            session.role = .visible
            let json = #"""
                {"t":"state","version":1,"agent":"\#(agent)","id":"a","folder":"/","model":"\#(model)","mode":"\#(mode)",
                "status":"\#(status)","since":0,"turns":0,"changes":0,"endedBecause":"","commands":[],"tasks":[],
                "models":[{"id":"sonnet","name":"Sonnet","detail":""},{"id":"opus","name":"Opus","detail":""}],
                "modes":[{"id":"plan","name":"Plans only","unsafe":false},{"id":"ask","name":"Asks first","unsafe":false},
                {"id":"skip","name":"Skips all checks","unsafe":true},{"id":"skip2","name":"Skips too","unsafe":true}]}
                """#
            connection.onEvent?(.message(try #require(IncomingMessage(json))))
            let state = try #require(session.state)
            screen.show(VStack { ModeChoices(session: session, state: state) { self.questions.append($0) } })
        }

        private func press(_ name: String) throws {
            _ = try #require(screen.toggles.first { $0.accessibilityLabel?() == name }).accessibilityPerformPress?()
        }

        private var rows: [String] {
            screen.toggles.map { toggle in
                let value: (() -> Any?)? = toggle.accessibilityValue
                return (value?() as? Int == 1 ? "✓ " : "") + (toggle.accessibilityLabel?() ?? "")
            }
        }

        private let sent = { (kind: OutgoingMessage.Kind, value: String) in OutgoingMessage(kind, value: value) }

        @Test func itListsWhatTheHostOffers() throws {
            try report()
            #expect(rows == ["Plans only", "✓ Asks first", "Skips all checks", "Skips too", "Sonnet", "✓ Opus"])
        }

        @Test func aChoiceShowsOnceTheHostReportsIt() throws {
            try report()
            let before = rows
            try press("Plans only")
            try press("Sonnet")
            #expect(connection.sent == [sent(.mode, "plan"), sent(.model, "sonnet")])
            #expect(rows == before)
            try report(mode: "plan", model: "sonnet")
            #expect(rows == ["✓ Plans only", "Asks first", "Skips all checks", "Skips too", "✓ Sonnet", "Opus"])
        }

        @Test func theCurrentOneIsNotSentAgain() throws {
            try report()
            try press("Asks first")
            try press("Opus")
            try report(mode: "skip")
            try press("Skips all checks")
            #expect(connection.sent == [])
            #expect(questions.isEmpty)
        }

        @Test func skippingAllChecksAsksFirst() throws {
            try report()
            try press("Skips all checks")
            #expect(connection.sent == [])
            let question = try #require(questions.first)
            #expect(question.session === session)
            question.confirm()
            #expect(connection.sent == [sent(.mode, "skip")])
        }

        @Test(arguments: [("Asks first", "ask"), ("Skips too", "skip2")])
        func leavingItDoesNotAsk(name: String, id: String) throws {
            try report(mode: "skip")
            try press(name)
            #expect(questions.isEmpty)
            #expect(connection.sent == [sent(.mode, id)])
        }

        @Test func aModelThatCannotBeChosenIsNamedAbove() throws {
            try report()
            #expect(screen.says("Model"))
            try report(model: "claude-opus-1")
            #expect(screen.says("Model: claude-opus-1"))
            #expect(rows.suffix(2) == ["Sonnet", "Opus"])
        }

        @Test(arguments: [
            ("codex", "working", true), ("codex", "waiting", true), ("codex", "idle", false), ("codex", "done", false),
            ("claude", "working", false),
        ])
        func codexAppliesItFromTheNextTurn(agent: String, status: String, isLater: Bool) throws {
            try report(agent: agent, status: status)
            #expect(screen.says("Applies from the next turn") == isLater)
        }
    }
#endif
