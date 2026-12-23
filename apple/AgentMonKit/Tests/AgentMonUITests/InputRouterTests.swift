import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite struct InputRouterTests {
    private func router() -> (InputRouter, RecordingConnection, TerminalSession) {
        let keys = RecordingConnection()
        let session = TerminalSession(
            ref: testRef, connection: keys,
            snapshot: { .init() }, refresh: {}, onState: { _ in })
        session.role = .active
        let router = InputRouter()
        router.session = session
        return (router, keys, session)
    }

    @Test func shortPastesGoStraightIn() {
        let (router, keys, _) = router()
        router.pasteText()("ls")
        #expect(keys.sent == Array("ls".utf8))
        #expect(router.pendingPaste == nil)
    }

    @Test func longPastesAskFirst() {
        let (router, keys, _) = router()
        router.pasteText()("one\ntwo")
        #expect(keys.sent == [])
        #expect(router.pendingPaste?.question == "Paste 7 characters in 2 lines?")
        router.confirmPaste()
        #expect(keys.sent == Array("one\ntwo".utf8))
        #expect(router.pendingPaste == nil)
    }

    @Test func aConfirmedPasteGoesWhereItWasAsked() {
        let (router, keys, first) = router()
        let (other, otherKeys, second) = self.router()
        router.pasteText()("one\ntwo")
        router.session = second
        router.confirmPaste()
        #expect(keys.sent == Array("one\ntwo".utf8))
        #expect(otherKeys.sent == [])
        withExtendedLifetime((first, other)) {}
    }

    @Test func textThatArrivesLateGoesWhereItWasAsked() {
        let (router, keys, first) = router()
        let (other, otherKeys, second) = self.router()
        let paste = router.pasteText()
        router.session = second
        paste("ls")
        #expect(keys.sent == Array("ls".utf8))
        #expect(otherKeys.sent == [])
        withExtendedLifetime((first, other)) {}
    }

    @Test func aLinkThatHidesItsAddressAsksFirst() {
        let (router, _, session) = router()
        router.follow("https://evil.example/login", isHidden: true)
        #expect(router.pendingLink?.absoluteString == "https://evil.example/login")
        router.pendingLink = nil
        router.follow("file:///etc/passwd", isHidden: true)
        #expect(router.pendingLink == nil)
        withExtendedLifetime(session) {}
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
