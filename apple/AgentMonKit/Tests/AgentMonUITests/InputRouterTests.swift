import Testing

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite struct InputRouterTests {
    private func router() -> (InputRouter, SentKeys, TerminalSession) {
        let keys = SentKeys()
        let session = TerminalSession(
            ref: PaneRef(serverID: "s", target: "t", paneID: "%1"), connection: keys,
            snapshot: { .init() }, refresh: {}, onState: { _ in })
        session.role = .active
        let router = InputRouter()
        router.session = session
        return (router, keys, session)
    }

    @Test func shortPastesGoStraightIn() {
        let (router, keys, _) = router()
        router.paste("ls")
        #expect(keys.sent == Array("ls".utf8))
        #expect(router.pendingPaste == nil)
    }

    @Test func longPastesAskFirst() {
        let (router, keys, _) = router()
        router.paste("one\ntwo")
        #expect(keys.sent == [])
        #expect(router.pendingPaste?.question == "Paste 7 characters in 2 lines?")
        router.confirmPaste()
        #expect(keys.sent == Array("one\ntwo".utf8))
        #expect(router.pendingPaste == nil)
    }

    @Test func aConfirmedPasteGoesWhereItWasAsked() {
        let (router, keys, first) = router()
        let (other, otherKeys, second) = self.router()
        router.paste("one\ntwo")
        router.session = second
        router.confirmPaste()
        #expect(keys.sent == Array("one\ntwo".utf8))
        #expect(otherKeys.sent == [])
        withExtendedLifetime((first, other)) {}
    }

    @Test func commands() {
        let (router, keys, _) = router()
        var picked: [Int] = []
        router.onSelectTile = { picked.append($0) }
        router.perform(.esc)
        router.perform(.newline)
        router.perform(.selectTile(3))
        #expect(keys.sent == [0x1b, 0x0a])
        #expect(picked == [3])
    }
}
