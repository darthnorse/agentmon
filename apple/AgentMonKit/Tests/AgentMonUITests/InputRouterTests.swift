import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite final class InputRouterTests {
    /// A router does not keep the one it serves.
    private var kept: [Workspace] = []

    private func serve(_ session: OpenSession, with router: InputRouter) throws {
        let workspace = try Workspace.holding(session)
        kept.append(workspace)
        router.serve(workspace)
    }

    private func router() throws -> (InputRouter, RecordingConnection, TerminalSession) {
        let keys = RecordingConnection()
        let session = TerminalSession(
            ref: testRef, connection: keys,
            snapshot: { .init() }, refresh: {}, onState: { _ in })
        let router = InputRouter()
        try serve(.terminal(session), with: router)
        return (router, keys, session)
    }

    @Test func shortPastesGoStraightIn() throws {
        let (router, keys, _) = try router()
        router.pasteText()("ls")
        #expect(keys.sent == Array("ls".utf8))
        #expect(router.pendingPaste == nil)
    }

    @Test func longPastesAskFirst() throws {
        let (router, keys, _) = try router()
        router.pasteText()("one\ntwo")
        #expect(keys.sent == [])
        #expect(router.pendingPaste?.question == "Paste 7 characters in 2 lines?")
        router.confirmPaste()
        #expect(keys.sent == Array("one\ntwo".utf8))
        #expect(router.pendingPaste == nil)
    }

    @Test func aConfirmedPasteGoesWhereItWasAsked() throws {
        let (router, keys, first) = try router()
        let (other, otherKeys, second) = try self.router()
        router.pasteText()("one\ntwo")
        try serve(.terminal(second), with: router)
        router.confirmPaste()
        #expect(keys.sent == Array("one\ntwo".utf8))
        #expect(otherKeys.sent == [])
        withExtendedLifetime((first, other)) {}
    }

    @Test func textThatArrivesLateGoesWhereItWasAsked() throws {
        let (router, keys, first) = try router()
        let (other, otherKeys, second) = try self.router()
        let paste = router.pasteText()
        try serve(.terminal(second), with: router)
        paste("ls")
        #expect(keys.sent == Array("ls".utf8))
        #expect(otherKeys.sent == [])
        withExtendedLifetime((first, other)) {}
    }

    @Test func aConversationTakesNothingMeantForATerminal() throws {
        let (router, keys, terminal) = try router()
        let connection = RecordingConversation()
        let conversation = ConversationSession(ref: testRef, connection: connection, refresh: {})
        try serve(.conversation(conversation), with: router)
        router.perform(.esc)
        router.perform(.newline)
        router.copy()
        router.pasteText()("ls")
        router.pasteText()("one\ntwo")
        router.attach([IncomingFile(data: .init(), name: "a.txt")])
        #expect(router.pendingPaste == nil)
        #expect(kept.last?.typedFiles.isEmpty == true && kept.last?.drafts.isEmpty == true)
        #expect(keys.sent == [])
        #expect(connection.sent == [])
        withExtendedLifetime(terminal) {}
    }

    @Test func aLinkShowsItsAddressFirst() throws {
        let (router, _, session) = try router()
        router.follow("https://evil.example/login")
        #expect(router.pendingLink?.absoluteString == "https://evil.example/login")
        router.pendingLink = nil
        router.follow("file:///etc/passwd")
        #expect(router.pendingLink == nil)
        withExtendedLifetime(session) {}
    }

    @Test func commands() throws {
        let (router, keys, _) = try router()
        router.perform(.esc)
        router.perform(.newline)
        #expect(keys.sent == [0x1b, 0x0a])
        let workspace = try #require(kept.last)
        workspace.close(testRef)
        #expect(router.session == nil)
    }
}
