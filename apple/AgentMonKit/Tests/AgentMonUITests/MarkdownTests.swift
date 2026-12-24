import Foundation
import Testing

@testable import AgentMonUI

@Suite struct MarkdownTests {
    /// Each block's text, with the marks that say how it looks.
    private func shown(_ markdown: String) -> [String] {
        blocks(markdown).map {
            switch $0 {
            case .text(let text): marked(text)
            case .code(let language, let code): "[\(language ?? "")]\n\(code)"
            case .table(let rows): rows.map { "| " + $0.map(marked).joined(separator: " | ") + " |" }.joined(separator: "\n")
            }
        }
    }

    private func marked(_ text: AttributedString) -> String {
        text.runs.map { run in
            let words = String(text[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var marks = ""
            if intent.contains(.stronglyEmphasized) { marks += "b" }
            if intent.contains(.emphasized) { marks += "i" }
            if intent.contains(.code) { marks += "c" }
            if intent.contains(.strikethrough) { marks += "s" }
            if let link = run.link { marks += "→\(link.absoluteString)" }
            return marks.isEmpty ? words : "<\(marks) \(words)>"
        }.joined()
    }

    /// The first look of each line.
    private func lines(_ markdown: String) -> [Line] {
        guard case .text(let text) = blocks(markdown).first else { return [] }
        var lines: [Line] = []
        var start = text.startIndex
        while start < text.endIndex {
            lines.append(text[start...].runs.first![LineKey.self]!)
            let newline = text.characters[start...].firstIndex(of: "\n") ?? text.endIndex
            start = newline == text.endIndex ? newline : text.characters.index(after: newline)
        }
        return lines
    }

    @Test func paragraphsAreOneTextSoASelectionCanSpanThem() {
        #expect(shown("One.\n\nTwo.") == ["One.\nTwo."])
        #expect(lines("One.\n\nTwo.").map(\.gap) == [.none, .paragraph])
        #expect(shown("") == [])
    }

    @Test func linesStayLines() {
        #expect(shown("One\ntwo  \nthree") == ["One\ntwo\nthree"])
        #expect(lines("One\ntwo").map(\.gap) == [.none, .none])
    }

    @Test func headings() {
        #expect(shown("# Plan\nText\n\n### Step *one*") == ["Plan\nText\nStep <i one>"])
        #expect(lines("# Plan\nText\n\n### Step").map(\.heading) == [1, 0, 3])
    }

    @Test func nestedAndNumberedLists() {
        let list = "- a\n  - b\n\n    more\n- c\n\n3. x\n4. y"
        #expect(shown(list) == ["•\ta\n•\tb\nmore\n•\tc\n3.\tx\n4.\ty"])
        #expect(lines(list).map(\.indent) == [1, 2, 2, 1, 1, 1])
        #expect(lines(list).map(\.hasMarker) == [true, true, false, true, true, true])
        #expect(shown("- [ ] a\n- [x] b") == ["☐\ta\n☑\tb"])
    }

    @Test func aSecondLineOfAnItemStandsBelowTheFirst() {
        #expect(lines("- a\n  b").map(\.hasMarker) == [true, false])
        #expect(lines("- a\n  b").map(\.indent) == [1, 1])
    }

    @Test func quotes() {
        #expect(shown("> said\n> twice\n\nme") == ["said\ntwice\nme"])
        #expect(lines("> said\n> twice\n\nme").map(\.isQuote) == [true, true, false])
        #expect(lines("> said\n> twice\n\nme").map(\.indent) == [1, 1, 0])
    }

    @Test func wordsInALine() {
        #expect(shown("**b** *i* `c` ~~s~~ ***both***") == ["<b b> <i i> <c c> <s s> <bi both>"])
        #expect(shown("**run `make`**") == ["<b run ><bc make>"])
    }

    @Test func whatIsCopiedBackIntoAShellIsLeftAlone() {
        for text in ["run --name=\"my repo\"", "it's fine...", "a -- b --- c", "(c) 1 &lt; 2".replacing("&lt;", with: "<")] {
            #expect(shown(text) == [text])
        }
    }

    @Test func onlyWebAddressesAreLinks() {
        #expect(shown("[a](https://a.example/x) <http://b.example>")
            == ["<→https://a.example/x a> <→http://b.example http://b.example>"])
        #expect(shown("[**a** b](HTTPS://a.example)") == ["<b→HTTPS://a.example a><→HTTPS://a.example  b>"])
        for address in [
            "javascript:alert(1)", "file:///etc/passwd", "agentmon://x", "/etc/passwd", "docs/a.md", "mailto:a@b.example",
            "tel:1", "https:", "",
        ] {
            #expect(shown("[a](\(address))") == ["a"])
        }
        #expect(shown("[a][1]\n\n[1]: file:///x") == ["a"])
    }

    @Test func anImageIsALinkToIt() {
        #expect(shown("![A cat](https://a.example/cat.png)") == ["<→https://a.example/cat.png A cat>"])
        #expect(shown("![](https://a.example/cat.png)")
            == ["<→https://a.example/cat.png https://a.example/cat.png>"])
        #expect(shown("![A cat](cat.png)") == ["A cat"])
    }

    @Test func htmlIsText() {
        #expect(shown("a <b>b</b> <script>x</script>") == ["a <b>b</b> <script>x</script>"])
        #expect(shown("<div onclick=\"x\">\n<img src=x>\n</div>\n\nend") == ["<div onclick=\"x\">\n<img src=x>\n</div>\nend"])
    }

    @Test func codeBlocks() {
        #expect(shown("Run:\n\n```sh title=x\nls -l\n\npwd\n```\nDone") == ["Run:", "[sh]\nls -l\n\npwd", "Done"])
        #expect(shown("~~~\n<b>\n~~~") == ["[]\n<b>"])
        #expect(shown("1. a\n   ```\n   x\n   ```\n2. b") == ["1.\ta", "[]\nx", "2.\tb"])
    }

    @Test func tables() {
        #expect(
            shown("| Name | Use |\n|---|:-:|\n| **a** | `x` |\n| [b](https://b.example) | |")
                == ["| Name | Use |\n| <b a> | <c x> |\n| <→https://b.example b> |  |"])
    }

    @Test(arguments: [
        ("```", "[]\n"), ("```sw", "[sw]\n"), ("```swift\nlet a", "[swift]\nlet a"), ("```\na\n\nb\n", "[]\na\n\nb"),
    ])
    func codeStillBeingWritten(written: String, code: String) {
        #expect(shown("So:\n\n" + written) == ["So:", code])
    }

    @Test(arguments: [
        ("| A", "| A |"), ("| A | B |", "| A | B |"), ("| A | B |\n", "| A | B |"), ("| A | B |\n|", "| A | B |"),
        ("| A | B |\n| :-", "| A | B |"), ("| A | B |\n|---|--", "| A | B |"), ("| A | B |\n|---|---|", "| A | B |"),
        ("| A | B |\n|---|---|\n| 1", "| A | B |\n| 1 |  |"), ("| a \\| b | `c` |", "| a | b | <c c> |"),
    ])
    func aTableStillBeingWritten(written: String, table: String) {
        #expect(shown("So:\n\n" + written) == ["So:", table])
        #expect(shown("So:\n" + written) == ["So:", table])
    }

    @Test func aLineWithABarElsewhereIsNoTable() {
        #expect(shown("| a |\n\nend") == ["| a |\nend"])
        #expect(shown("a | b") == ["a | b"])
        #expect(shown("```\n| a |") == ["[]\n| a |"])
        #expect(shown("|") == ["|"])
    }

    /// On a stack like that of an iPhone's main thread, as this crashed the app.
    @Test(arguments: [
        (">", ""), ("> - ", ""), ("> 1. ", ""), ("- ", ""), ("*a ", " a*"), ("**a ", " a**"), ("_a ", " a_"),
        ("~~a ", " a~~"), ("*a **a ", " a** a*"), ("(*a ", " a*)"), ("*a\n", " a*\n"), ("![", "](https://a.example)"),
        ("[", "](https://a.example)"), ("[![", "](https://a.example)](https://a.example)"), ("<b>", "</b>"), ("**", "**"),
        ("*a_a~~a", "a~~a_a*"),
    ])
    func deepNestingIsHarmless(open: String, close: String) async {
        for count in [40, 400, 10_000] {
            let text = String(repeating: open, count: count) + "x" + String(repeating: close, count: count)
            let isShown = await withCheckedContinuation { done in
                let thread = Thread { done.resume(returning: !blocks(text).isEmpty) }
                thread.stackSize = 1 << 20
                thread.start()
            }
            #expect(isShown)
        }
    }

    @Test func manyMarksThatDoNotNestStillWork() {
        let code = String(repeating: "/* one */ int *a; char* b; // .*\n", count: 20)
        #expect(shown("**b**\n```c\n\(code)```") == ["<b b>", "[c]\n\(code.dropLast())"])
        #expect(shown(String(repeating: "**b** ", count: 40) + "\n\n" + String(repeating: "*i* ", count: 40)).count == 1)
        #expect(shown(">>> a") == ["a"])
    }

    @Test func aLongTextIsQuick() {
        let part = """
            ## Heading

            A paragraph with **bold**, *slanted* and `code`, and [a link](https://a.example/page). It goes on for a
            while, as they do.

            - one item
              - another with `code`
            1. first

            ```swift
            let answer = 42
            print(answer)
            ```

            | Name | Use |
            |---|---|
            | a | **b** |


            """
        let text = String(repeating: part, count: 200_000 / part.utf8.count + 1)
        // 90 ms on an M-series Mac in a release build, which is what the rule is about.
        #if DEBUG
            let limit = Duration.seconds(1)
        #else
            let limit = Duration.milliseconds(100)
        #endif
        let took = (0..<3).map { _ in ContinuousClock().measure { _ = blocks(text) } }.min()!
        #expect(took < limit)
    }
}
