import AgentMonCore
import Foundation
import Testing

@testable import AgentMonUI

@Suite struct StatusTextTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func saysHowLong() {
        #expect(statusText(.blocked, since: now - 130, now: now) == "Needs you 2 min")
        #expect(statusText(.working, since: now - 20, now: now) == "Working")
        #expect(statusText(.working, since: now - 7300, now: now) == "Working 2 h")
        #expect(statusText(.idle, since: now - 7300, now: now) == "Idle")
        #expect(statusText(.unknown, since: nil, now: now) == "Unknown")
        #expect(statusText(.working, since: nil, now: now) == "Working")
    }

    @Test func doneSaysWhen() {
        let time = (now - 600).formatted(date: .omitted, time: .shortened)
        #expect(statusText(.done, since: now - 600, now: now) == "Done \(time)")
    }
}
