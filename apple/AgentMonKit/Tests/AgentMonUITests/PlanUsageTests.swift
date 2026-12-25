import Foundation
import SwiftUI
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite struct PlanUsageTests {
    private typealias Limit = ConversationState.Limit

    private let now = Date(timeIntervalSince1970: 1_000)
    private let week = Limit(window: .week, used: 71, resets: 2_000)
    private let hours = Limit(window: .fiveHours, used: 12, resets: 1_500)

    private func usage(_ limits: [Limit]?, after seconds: Double = 0) -> [Limit] {
        var state = conversationState()
        state.limits = limits
        return state.usage(at: now + seconds)
    }

    @Test func theWeekComesFirst() {
        #expect(usage([hours, week]) == [week, hours])
        #expect(usage([week]) == [week])
    }

    @Test func whatIsOverIsNotShown() {
        #expect(usage([hours, week], after: 499) == [week, hours])
        #expect(usage([hours, week], after: 500) == [week])
        #expect(usage([hours, week], after: 1_000) == [])
    }

    @Test func withoutAWeekNothingIsShown() {
        #expect(usage(nil) == [])
        #expect(usage([]) == [])
        #expect(usage([hours, Limit(window: .unknown, used: 3, resets: 2_000)]) == [])
    }

    @Test(arguments: [(0, Palette.secondaryText), (79, Palette.secondaryText), (80, Palette.working), (94, Palette.working),
        (95, Palette.blocked), (100, Palette.blocked)])
    func itsColorWarns(used: Int, color: Color) { #expect(usageColor(used) == color) }

    /// Friday 25 December 2026, 11:00 in London.
    @Test(arguments: [
        ("en_GB", "Europe/London", "71% of this week used · resets Fri 11:00"),
        ("en_US", "America/New_York", "71% of this week used · resets Fri 6:00\u{202F}AM"),
        ("sv_SE", "Europe/Stockholm", "71\u{A0}% of this week used · resets fre 12:00"),
    ])
    func itIsSaidInTheUsersOwnWay(locale: String, zone: String, text: String) throws {
        let limit = Limit(window: .week, used: 71, resets: 1_798_196_400)
        #expect(usageText(limit, locale: Locale(identifier: locale), timeZone: try #require(TimeZone(identifier: zone))) == text)
    }

    @Test func theFiveHoursAreNamed() {
        #expect(usageText(hours).hasPrefix("\(12.formatted(.percent)) of the five hours used · resets "))
    }

    // MARK: The label beside it

    private func labels(
        mode: String = "ask", model: String = "opus", effort: String? = "high"
    ) -> [String] {
        var state = conversationState(
            model: model, mode: mode, models: [.init(id: "opus", name: "Opus", detail: "")],
            modes: [
                .init(id: "ask", name: "Asks first", unsafe: false), .init(id: "skip", name: "Skips all checks", unsafe: true),
            ])
        state.effort = effort
        return state.labels
    }

    @Test func theModeIsLeftOutFirstUnlessItIsUnsafe() {
        #expect(labels() == ["Asks first · Opus · High", "Opus · High"])
        #expect(labels(mode: "skip") == ["Skips all checks · Opus · High"])
    }

    @Test func whatIsUnknownIsNotThere() {
        #expect(labels(effort: nil) == ["Asks first · Opus", "Opus"])
        #expect(labels(model: "") == ["Asks first"])
        #expect(labels(model: "claude-opus-1") == ["Asks first · claude-opus-1 · High", "claude-opus-1 · High"])
        #expect(labels(mode: "other") == [])
    }

    @Test(arguments: [("low", "Low"), ("medium", "Medium"), ("xhigh", "Extra high"), ("ultra", "Ultra"), ("", "")])
    func effortsAreWords(effort: String, name: String) { #expect(effortName(effort) == name) }
}
