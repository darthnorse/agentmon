import AgentMonCore
import Testing

@Suite struct TextInputTests {
    @Test func framesText() {
        #expect(textFrames("a\r\nb", bracketedPaste: true) == [Array("\u{1b}[200~a\nb\u{1b}[201~".utf8)])
        #expect(textFrames("a\rb", bracketedPaste: false) == [Array("a\nb".utf8)])
        #expect(textFrames("x", bracketedPaste: false) == [Array("x".utf8)])
        #expect(textFrames("", bracketedPaste: true) == [])
    }

    @Test func escapeCodesArriveAsText() {
        #expect(textFrames("a\u{1b}[201~\u{03}b\tc", bracketedPaste: true)
            == [Array("\u{1b}[200~a[201~b\tc\u{1b}[201~".utf8)])
        #expect(textFrames("a\u{7f}\u{9b}201~b", bracketedPaste: false) == [Array("a201~b".utf8)])
        #expect(textFrames("\u{1b}", bracketedPaste: true) == [])
    }

    @Test func confirmsLongOrMultilinePastes() {
        #expect(!needsPasteConfirmation(String(repeating: "a", count: 200)))
        #expect(needsPasteConfirmation(String(repeating: "a", count: 201)))
        for text in ["a\nb", "a\rb", "a\r\nb"] {
            #expect(needsPasteConfirmation(text))
        }
    }
}
