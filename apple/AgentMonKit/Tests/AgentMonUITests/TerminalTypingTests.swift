#if os(iOS)
    import Testing
    import TestSupport
    import UIKit

    @testable import AgentMonCore
    @testable import AgentMonUI

    @MainActor @Suite struct TerminalTypingTests {
        private let keys = RecordingConnection()
        private let session: TerminalSession
        private var view: SessionTerminalView { TerminalHost.host(for: session).view }
        private var sent: String { String(decoding: keys.sent, as: UTF8.self) }

        init() {
            session = TerminalSession(
                ref: testRef, connection: keys, settle: .zero, snapshot: { Data() }, refresh: {}, onState: { _ in })
            session.role = .active
            keys.onEvent?(.open)
        }

        @Test func dictatedTextArrivesWithItsCorrections() throws {
            view.insertText("list the flies")
            #expect(sent == "list the flies")
            let end = view.endOfDocument
            let word = try #require(view.position(from: end, offset: -5).flatMap { view.textRange(from: $0, to: end) })
            view.replace(word, withText: "files")
            #expect(sent == "list the flies" + String(repeating: "\u{7f}", count: 5) + "files")
        }

        @Test func aWordBeingComposedArrivesOnceFinished() {
            view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0))
            view.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0))
            #expect(sent == "")
            view.unmarkText()
            #expect(sent == "日本")
        }

        @Test func nothingIsCorrectedByItself() {
            #expect(view.autocorrectionType == .no)
            #expect(view.inlinePredictionType == .no)
            #expect(view.smartQuotesType == .no)
            #expect(view.smartDashesType == .no)
        }

        @Test func theKeyRowComesWithItsKeyboard() {
            TerminalHost.host(for: session).router = InputRouter()
            #expect(view.inputAccessoryView is KeyboardBar)
        }
    }
#endif
