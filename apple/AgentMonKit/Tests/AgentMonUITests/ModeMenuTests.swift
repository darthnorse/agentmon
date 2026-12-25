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
            appliesLater: Bool? = nil, limits: [ConversationState.Limit]? = nil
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
            (said.effort, said.appliesLater, said.limits) = (effort, appliesLater, limits)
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

        private let week = ConversationState.Limit(window: .week, used: 71, resets: Int(Date.now.timeIntervalSince1970) + 9000)

        /// Whether the row shows this much in a width, with the ring if there are numbers.
        private func shows(_ label: String, in width: CGFloat) throws -> Bool {
            screen.show(ModeMenu(session: session, name: "api").environment(InputRouter()).frame(width: width))
            #expect((screen.button(usageText(week)) != nil) == (session.state?.limits != nil))
            return abs(try #require(screen.menuWidth) - self.width(label)) < 1
        }

        private func width(_ label: String) -> CGFloat {
            (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width + 10
        }

        /// It takes all there is then, and the numbers are in the menu.
        private func isCut(in width: CGFloat) throws -> Bool {
            screen.show(ModeMenu(session: session, name: "api").environment(InputRouter()).frame(width: width))
            return screen.menuWidth == width && screen.button(usageText(week)) == nil
        }

        private let full = "Asks first · Opus · High", short = "Opus · High", unsafe = "Skips all checks · Opus · High"

        @Test func theModeGoesFirstAndThenTheRing() throws {
            try report(effort: "high", limits: [week])
            let ring: CGFloat = 30
            #expect(try shows(full, in: width(full) + ring + 2))
            #expect(try shows(short, in: width(full) + ring - 2))
            #expect(try shows(short, in: 160), "beside the text on an iPhone")
            #expect(try shows(short, in: width(short) + ring + 2))
            #expect(try isCut(in: (width(short) + ring - 2).rounded(.down)))
        }

        @Test func anUnsafeModeStays() throws {
            try report(mode: "skip", effort: "high", limits: [week])
            #expect(try shows(unsafe, in: width(unsafe) + 32))
            #expect(try isCut(in: (width(unsafe) + 28).rounded(.down)))
        }

        @Test func withoutNumbersThereIsNoRing() throws {
            try report(effort: "high")
            #expect(try shows(full, in: width(full) + 2))
            #expect(try shows(short, in: width(full) - 2))
            #expect(try isCut(in: (width(short) - 2).rounded(.down)))
        }

        @Test func theRingSaysItsNumbersWhenPressed() async throws {
            let hours = ConversationState.Limit(window: .fiveHours, used: 12, resets: week.resets)
            try report(effort: "high", limits: [hours, week])
            screen.show(ModeMenu(session: session, name: "api").environment(InputRouter()).frame(width: 320))
            screen.orderBack()
            defer { screen.close() }
            screen.press("\(usageText(week)), \(usageText(hours))")
            try await eventually { self.screen.popover != nil }
        }
    }
#endif
