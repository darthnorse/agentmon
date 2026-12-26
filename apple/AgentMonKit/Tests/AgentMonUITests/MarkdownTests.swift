import Foundation
import Testing

@testable import AgentMonUI

@Suite struct MarkdownTests {
    /// Each block's text, with the marks that say how it looks.
    private func shown(_ markdown: String, isBeingWritten: Bool = false) -> [String] {
        blocks(markdown, isBeingWritten: isBeingWritten).map {
            switch $0 {
            case .text(let text): marked(text)
            case .code(let language, let code): "[\(language ?? "")]\n\(code)"
            case .quote(let markdown): "> \(markdown)"
            case .table(let rows, _): rows.map { "| " + $0.map(marked).joined(separator: " | ") + " |" }.joined(separator: "\n")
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

    @Test func whatCannotBeSeenIsSpelledOutHoweverItIsWritten() {
        for mark in ["\u{202E}", "&#8238;", "&#x202E;"] {
            #expect(shown("Do \(mark)x **y\(mark)**") == [#"Do \u{202E}x <b y\u{202E}>"#])
            #expect(shown("| a\(mark) |\n|---|\n| b\(mark) |") == ["| a\\u{202E} |\n| b\\u{202E} |"])
            #expect(shown("# a\(mark)\n- [b\(mark)](https://a.example)") == ["a\\u{202E}\n•\t<→https://a.example b\\u{202E}>"])
        }
        #expect(shown("y&#8294; `z\u{202E}`") == [#"y\u{2066} <c z\u{202E}>"#])
        #expect(shown("👩&zwj;💻 می&zwnj;خواهم 10&nbsp;%") == ["👩\u{200D}💻 می\u{200C}خواهم 10\u{A0}%"])
        #expect(shown("```\nls \u{202E}\n```") == ["[]\nls \u{202E}"], "copied as it came")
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

    @Test(arguments: ["```\n  make\n  ```", "| a |\n  |---|\n  | b |"])
    func textAfterABlockThatBeginsAnItemHasNoMarker(block: String) throws {
        guard case .text(let text) = try #require(blocks("- \(block)\n\n  After it.").last) else {
            Issue.record("no text")
            return
        }
        #expect(String(text.characters) == "After it.")
        #expect(text.runs.first?[LineKey.self]?.hasMarker == false)
        #expect(text.runs.first?[LineKey.self]?.indent == 1)
    }

    @Test func quotes() {
        #expect(shown("I:\n\n> said\n> twice\n\nme") == ["I:", "> said\ntwice", "me"])
        #expect(shown("> one\n>\n>two\nstill two") == ["> one\n\ntwo\nstill two"])
        #expect(shown("> **now** `make`\n>\n> ```\n>   a\n> ```") == ["> **now** `make`\n\n```\n  a\n```"])
        #expect(shown("1. Say:\n   > yes\n   > no\n2. Go") == ["1.\tSay:", "> yes\nno", "2.\tGo"])
        #expect(shown("- > yes\n  > no") == ["•\t", "> yes\nno"])
        #expect(shown("> said\n> > before") == ["> said\n> before"])
        #expect(shown(">") == [])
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

    @Test(arguments: [("", "\n\nend"), ("So:\n", ""), ("- one\n\n", "\n- two")])
    func aTableIsCopiedAsItWasWritten(before: String, after: String) {
        let written = "| Name | Use |\n|:--|---|\n| **a** | `x` |\n| [b](https://b.example) | |"
        let indent = before.hasPrefix("-") ? "  " : ""
        let source = written.split(separator: "\n").map { indent + $0 }.joined(separator: "\n")
        let copied = blocks(before + source + after).compactMap { if case .table(_, let copied) = $0 { copied } else { nil } }
        #expect(copied == [written])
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
        ("| a \\| b | `c` |", "| a | b | <c c> |"),
    ])
    func aTableStillBeingWritten(written: String, table: String) {
        #expect(shown("So:\n\n" + written, isBeingWritten: true) == ["So:", table])
        #expect(shown("So:\n" + written, isBeingWritten: true) == ["So:", table])
    }

    /// As every change to a table lays all of it out again.
    @Test func aRowBeingWrittenShowsWhenItIsWhole() {
        let head = "| A | B |\n|---|---|\n"
        for row in ["| 1", "| 1 | 2", "| 1 | 2 |"] {
            #expect(shown(head + "| 0 | 0 |\n" + row, isBeingWritten: true) == ["| A | B |\n| 0 | 0 |"])
            #expect(shown(head + row, isBeingWritten: true) == ["| A | B |"])
        }
        #expect(shown(head + "| 1 | 2 |\n", isBeingWritten: true) == ["| A | B |\n| 1 | 2 |"])
        #expect(shown(head + "| 1 | 2 |") == ["| A | B |\n| 1 | 2 |"])
        #expect(shown(head + "| 1 | 2 |\n\nend", isBeingWritten: true) == ["| A | B |\n| 1 | 2 |", "end"])
    }

    @Test func aFinishedTextDoesNotTurnIntoATable() {
        #expect(shown("Use this:\n\n| grep -v x |") == ["Use this:\n| grep -v x |"])
        #expect(shown("| a |") == ["| a |"])
    }

    @Test func aLineWithABarElsewhereIsNoTable() {
        #expect(shown("| a |\n\nend", isBeingWritten: true) == ["| a |\nend"])
        #expect(shown("a | b", isBeingWritten: true) == ["a | b"])
        #expect(shown("```\n| a |", isBeingWritten: true) == ["[]\n| a |"])
        #expect(shown("|", isBeingWritten: true) == ["|"])
    }

    /// On a stack like that of an iPhone's main thread, where deep texts crashed the app.
    private func onSmallStack<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async -> Result {
        await withCheckedContinuation { done in
            let thread = Thread { done.resume(returning: work()) }
            thread.stackSize = 1 << 20
            thread.start()
        }
    }

    @Test(arguments: [
        (">", ""), ("> - ", ""), ("> 1. ", ""), ("- ", ""), ("*a ", " a*"), ("**a ", " a**"), ("_a ", " a_"),
        ("~~a ", " a~~"), ("*a **a ", " a** a*"), ("(*a ", " a*)"), ("*a\n", " a*\n"), ("![", "](https://a.example)"),
        ("[", "](https://a.example)"), ("[![", "](https://a.example)](https://a.example)"), ("<b>", "</b>"), ("**", "**"),
        ("*a_a~~a", "a~~a_a*"), ("\u{A0}*a", "a*\u{A0}"), ("，**a", "a**，"),
    ])
    func deepNestingIsHarmless(open: String, close: String) async {
        for count in [40, 400, 3000, 10_000] {
            let text = String(repeating: open, count: count) + "x" + String(repeating: close, count: count)
            #expect(await onSmallStack { !blocks(text).isEmpty })
        }
    }

    /// cmark allows a hundred lists in a line, but more in several.
    private static let nestedLists = (0..<12).map {
        String(repeating: " ", count: 198 * $0) + String(repeating: "- ", count: 99) + "a"
    }.joined(separator: "\n")

    /// Inside the code span nothing nests, but the cells of a table end that.
    private static let nestedInACell =
        "| ` | " + String(repeating: "*a ", count: 3000) + String(repeating: "a* ", count: 3000) + "` |"

    @Test(arguments: [
        String(repeating: "\u{A0}*a", count: 10_000) + String(repeating: "a*\u{A0}", count: 10_000),
        String(repeating: "，**a", count: 3000) + String(repeating: "a**，", count: 3000), nestedLists,
        String(repeating: ">", count: 60) + " a",
    ])
    func whatNestsTooDeeplyIsPlain(text: String) async {
        for isBeingWritten in [false, true] {
            let blocks = await onSmallStack { blocks(text, isBeingWritten: isBeingWritten) }
            guard case .text(let plain)? = blocks.first, blocks.count == 1 else {
                Issue.record("not plain")
                return
            }
            #expect(String(plain.characters) == text)
        }
    }

    @Test func aTableIsFinishedOnlyIfThatDoesNotNestTooDeeply() async {
        #expect(await onSmallStack { !blocks(Self.nestedInACell, isBeingWritten: true).isEmpty })
    }

    @Test func anyMixOfMarksIsHarmless() async {
        let parts = [
            "*", "**", "_", "~~", "`", "```\n", "[", "](https://a.example)", "![", ">", "> ", "- ", "1. ", "# ", "|", "|-|\n",
            "<b>", "a", " a", "a ", "\n", "\n\n", "  ", "    ", "\t", "\u{A0}", "，", "\\", "\r\n",
        ]
        #expect(
            await onSmallStack {
                var random = SplitMix(state: 20_261_223)
                for _ in 0..<400 {
                    var text = ""
                    for _ in 0..<Int.random(in: 1...40, using: &random) {
                        let part = (0...Int.random(in: 0...2, using: &random)).map { _ in parts.randomElement(using: &random)! }
                        let most = [1, 10, 200, 1000].randomElement(using: &random)!
                        text += String(repeating: part.joined(), count: Int.random(in: 1...most, using: &random))
                    }
                    _ = blocks(text)
                    _ = blocks(text, isBeingWritten: true)
                }
                return true
            })
    }

    @Test func manyMarksThatDoNotNestStillWork() {
        let list = (1...200).map { "- **Name \($0)**: what it does" }
        #expect(shown(list.joined(separator: "\n")) == [(1...200).map { "•\t<b Name \($0)>: what it does" }.joined(separator: "\n")])

        let rows = (1...100).map { "| **a\($0)** | `x` |" }
        #expect(
            shown("| A | B |\n|---|---|\n" + rows.joined(separator: "\n"))
                == ["| A | B |\n" + (1...100).map { "| <b a\($0)> | <c x> |" }.joined(separator: "\n")])

        let code = String(repeating: "x[0] = *p + *q;\n", count: 60)
        #expect(shown("**b**\n```c\n\(code)```") == ["<b b>", "[c]\n\(code.dropLast())"])
        #expect(shown(String(repeating: "**b** ", count: 100)) == [String(repeating: "<b b> ", count: 100).dropLast() + ""])
        #expect(shown(">>> a") == ["> >> a"])
        #expect(shown(String(repeating: ">", count: 40) + " a") == ["> " + String(repeating: ">", count: 39) + " a"])
    }

    private func table(_ columns: Int, _ rows: Int) -> String {
        String(repeating: "|a", count: columns) + "|\n" + String(repeating: "|-", count: columns) + "|\n"
            + String(repeating: "|x\n", count: rows - 1)
    }

    /// A row can leave out its cells, so a short text can have very many.
    @Test func aTableOfTooManyCellsIsShownAsItsSource() {
        guard case .table(let rows, _) = blocks(table(50, 100)).first else {
            Issue.record("5,000 are a table")
            return
        }
        #expect(rows.count == 100 && rows[0].count == 50)

        let text = table(50, 101), source = Block.code(language: nil, String(text.dropLast()))
        #expect(blocks(text) == [source])
        #expect(blocks(text + "|x", isBeingWritten: true) == [.code(language: nil, text + "|x")])
        for (before, after) in [("Before\n\n", "\nAfter"), ("Before\nit\n", "\n\nAfter")] {
            let shown = blocks(before + text + after)
            #expect(shown.count == 3 && shown[1] == source)
        }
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
        let took = (0..<5).map { _ in ContinuousClock().measure { _ = blocks(text) } }.min()!
        #expect(took < limit)
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
