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
            mode: String = "ask", model: String = "opus", effort: String? = nil, efforts: [String]? = nil,
            appliesLater: Bool? = nil
        ) throws {
            session.role = .visible
            var said = conversationState(
                model: model, mode: mode,
                models: [
                    .init(id: "sonnet", name: "Sonnet", detail: ""),
                    .init(id: "opus", name: "Opus", detail: "", efforts: efforts),
                ],
                modes: [
                    .init(id: "plan", name: "Plans only", unsafe: false), .init(id: "ask", name: "Asks first", unsafe: false),
                    .init(id: "skip", name: "Skips all checks", unsafe: true),
                    .init(id: "skip2", name: "Skips too", unsafe: true),
                ])
            (said.effort, said.appliesLater) = (effort, appliesLater)
            connection.say(said)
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

        @Test(arguments: [
            ("claude-opus-5-6", "Opus 5.6"), ("claude-opus-5", "Opus 5"), ("claude-haiku-4-5-20251001", "Haiku 4.5"),
            ("claude-opus-4-20250514", "Opus 4"), ("claude-sonnet-5-6[1m]", "Sonnet 5.6[1m]"),
            ("claude-standin", "claude-standin"), ("gpt-6-luna", "gpt-6-luna"),
        ])
        func aFullNameIsShownInShort(id: String, name: String) {
            #expect(modelName(id) == name)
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
            try report(model: "claude-opus-5-6")
            #expect(screen.says("Model: Opus 5.6"))
            #expect(rows.suffix(2) == ["Sonnet", "Opus"])
        }

        /// An older host does not say it.
        @Test(arguments: [true, false, nil]) func theHostSaysWhatAppliesFromTheNextTurn(isLater: Bool?) throws {
            try report(appliesLater: isLater)
            #expect(screen.says("Applies from the next turn") == (isLater == true))
        }

        @Test func anEffortIsChosenWhereTheModelOffersSome() throws {
            try report(effort: "high", efforts: ["low", "high", "xhigh"])
            #expect(screen.says("Effort") && screen.says("Model"))
            #expect(rows.suffix(3) == ["Low", "✓ High", "Extra high"])
            try press("Extra high")
            try press("High")
            #expect(connection.sent == [sent(.effort, "xhigh")])
        }

        @Test(arguments: [nil, []] as [[String]?]) func elseItIsOnlyNamed(efforts: [String]?) throws {
            try report(effort: "xhigh", efforts: efforts)
            #expect(screen.says("Model · Extra high"))
            #expect(!screen.says("Effort"))
        }

        // MARK: The row under the message box

        /// Whether the row shows this much in a width.
        private func shows(_ label: String, in width: CGFloat) throws -> Bool {
            screen.show(ModeMenu(session: session, name: "api").frame(width: width))
            return abs(try #require(screen.menuWidth) - self.width(label)) < 1
        }

        private func width(_ label: String) -> CGFloat {
            (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width + 10
        }

        private let full = "Asks first · Opus · High", short = "Opus · High", unsafe = "Skips all checks · Opus · High"

        @Test func theModeGoesFirst() throws {
            try report(effort: "high")
            #expect(try shows(full, in: width(full) + 2))
            #expect(try shows(short, in: width(full) - 2))
        }

        @Test func anUnsafeModeStays() throws {
            try report(mode: "skip", effort: "high")
            #expect(try shows(unsafe, in: width(unsafe) + 2))
            #expect(try !shows(short, in: width(unsafe) - 20))
        }
    }
#endif
