@testable import AgentMonCore
import Foundation
import Testing

@MainActor @Suite struct NewSessionTests {
    private let settings = Settings(UserDefaults(suiteName: UUID().uuidString)!)

    private func server(_ programs: [Provider]?, id: String = "s1") -> ServerSummary {
        ServerSummary(id: id, name: id, conversations: programs)
    }

    @Test(arguments: [
        (nil, [.claude, .codex], .claude), ("codex", [.claude, .codex], .codex), ("codex", [.claude], .claude),
        ("claude", [.codex], .codex), (nil, [.codex], .codex), ("terminal", [.claude, .codex], nil), ("terminal", [.codex], nil),
        ("claude", [], nil), ("claude", nil, nil),
    ] as [(String?, [Provider]?, Provider?)])
    func itStartsWithTheLastKind(last: String?, programs: [Provider]?, expected: Provider?) {
        settings.lastKind = last
        #expect(NewSession(on: server(programs), settings: settings).agent == expected)
    }

    @Test func anotherServerKeepsTheKindWhereItCan() {
        var new = NewSession(on: server([.claude, .codex]), settings: settings)
        new.agent = .codex
        new.server = server(nil, id: "old")
        #expect(new.agent == nil)
        new.server = server([.claude, .codex], id: "s3")
        #expect(new.agent == .codex)
        new.agent = nil
        new.server = server([.claude], id: "s4")
        #expect(new.agent == nil)
    }

    @Test func eachProgramHasItsOwnPermissions() {
        var new = NewSession(on: server([.claude, .codex]), settings: settings)
        #expect(new.skipsChecks)
        new.skipsChecks = false
        new.agent = .codex
        #expect(new.skipsChecks)
        new.agent = .claude
        #expect(!new.skipsChecks)
        new.agent = nil
        #expect(!new.skipsChecks)
    }

    @Test func itSaysWhatToKnow() {
        var new = NewSession(on: server([.claude]), settings: settings)
        #expect(new.note == "Starting an agent in a folder lets that folder\u{2019}s own settings run.")
        new.agent = nil
        #expect(new.note == nil)
        new.server = server([])
        #expect(new.note == "Neither Claude nor Codex was found on this server.")
        new.server = server(nil)
        #expect(new.note == "Only terminals here. The server may be offline, or its agent too old for conversations.")
        new.server = nil
        #expect(new.note == nil)
    }
}
