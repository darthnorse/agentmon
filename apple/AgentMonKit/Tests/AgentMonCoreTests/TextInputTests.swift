import AgentMonCore
import Testing

@Suite struct TextInputTests {
    @Test func framesText() {
        #expect(textFrames("a\r\nb", bracketedPaste: true, submit: true)
            == [Array("\u{1b}[200~a\nb\u{1b}[201~".utf8), [0x0d]])
        #expect(textFrames("a\rb", bracketedPaste: false, submit: true) == [Array("a\nb".utf8), [0x0d]])
        #expect(textFrames("x", bracketedPaste: false, submit: false) == [Array("x".utf8)])
        #expect(textFrames("", bracketedPaste: true, submit: true) == [[0x0d]])
        #expect(textFrames("", bracketedPaste: true, submit: false) == [])
    }

    @Test func escapeCodesArriveAsText() {
        #expect(textFrames("a\u{1b}[201~\u{03}b\tc", bracketedPaste: true, submit: false)
            == [Array("\u{1b}[200~a[201~b\tc\u{1b}[201~".utf8)])
        #expect(textFrames("a\u{7f}\u{9b}201~b", bracketedPaste: false, submit: false) == [Array("a201~b".utf8)])
        #expect(textFrames("\u{1b}", bracketedPaste: true, submit: false) == [])
    }

    @Test func confirmsLongOrMultilinePastes() {
        #expect(!needsPasteConfirmation(String(repeating: "a", count: 200)))
        #expect(needsPasteConfirmation(String(repeating: "a", count: 201)))
        for text in ["a\nb", "a\rb", "a\r\nb"] {
            #expect(needsPasteConfirmation(text))
        }
    }
}
