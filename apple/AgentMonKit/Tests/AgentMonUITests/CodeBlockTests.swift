#if os(macOS)
import Foundation
import SwiftTerm
import Testing

@testable import AgentMonCore
@testable import AgentMonUI

/// The fixtures are screens of Claude Code 2.1.357, captured with
/// `tmux capture-pane -p -e -J -S -`. The number in the name is their width.
@MainActor @Suite struct CodeBlockTests {
    private func rows(_ screen: String, columns: Int) -> [CellRow] {
        let terminal = HeadlessTerminal(options: TerminalOptions(cols: columns, rows: 30)) { _ in }
        terminal.terminal.feed(text: screen.replacing("\n", with: "\r\n"))
        return terminal.terminalContentSnapshot(region: .all).rows.map(CellRow.init)
    }

    private func blocks(_ fixture: String, shownIn width: Int? = nil) throws -> [CodeBlock] {
        let file = try #require(Bundle.module.url(forResource: "Fixtures/\(fixture)", withExtension: "ansi"))
        let columns = try width ?? #require(Int(fixture.split(separator: "-").last!))
        return codeBlocks(in: rows(try String(contentsOf: file, encoding: .utf8), columns: columns))
    }

    private func reply(_ code: String, columns: Int = 80) -> [CodeBlock] {
        codeBlocks(in: rows("⏺ Run this:\n\n\(code)\n\n  That is all.\n\n✻ Done\n", columns: columns))
    }

    private func texts(_ code: String) -> [String] { reply(code).map(\.text) }

    private let install = "make build\nmake install PREFIX=/opt/demo"
    private let add = """
        // Add returns the sum.
        func Add(a, b int) int {
                if a == 0 {
                        return b
                }

                return a + b
        }
        """
    private let greet = """
        def greet(name: str) -> str:
            \"""Say hello.\"""
            return f"Hello, {name}!"
        """
    private let json = """
        {
          "name": "demo",
          "ports": [80, 443],
          "debug": false
        }
        """
    private let shell = """
        for f in *.txt; do
          echo "$f" | tr a-z A-Z
        done
        """
    private let curl =
        #"curl --silent --show-error --location --header "Accept: application/json" --output result.json "#
        + "https://example.com/api/v1/items?limit=100"

    @Test(arguments: ["dark-90", "light-90", "dark-45"])
    func exactlyTheBlocksOfAReply(fixture: String) throws {
        let blocks = try blocks(fixture)
        #expect(blocks.prefix(6).map(\.text) == [install, "standalone", add, greet, json, shell])
        #expect(blocks.prefix(6).allSatisfy { $0.unwrapped == nil })
        #expect(blocks[6].unwrapped == curl)
        #expect(blocks[6].text.split(whereSeparator: \.isWhitespace).joined(separator: " ") == curl)
        #expect(blocks[6].text.contains("\n"))
        #expect(blocks.dropFirst(7).map(\.text) == (fixture == "light-90" ? later : []))
    }

    /// Shell commands and `main()` have no colour at all.
    private let later = ["git status\nnpm install demo", "kubectl get pods\n\ngo test ./...", "import os\n\nmain()\n\nprint(os.name)"]

    /// Every theme writes the same reply.
    @Test(arguments: ["awkward-100", "awkward-45", "light-daltonized-100", "dark-ansi-100"])
    func proseToolOutputAndLinksAreNotCode(fixture: String) throws {
        let blocks = try blocks(fixture)
        let long = #"        return fmt.Errorf("the demo service could not be reached after %d attempts, giving up"#
        let token = "averyveryverylongtokenwithoutanyspaces/"
        // Fences right after each other look like one block.
        let adjoining = "{\"beta\": 2}\n\nservice: demo\nreplicas: 2"
        // The 16-colour theme draws an untagged block like a keyword.
        let alpha = "alpha one\nalpha two\n\nalpha three"
        #expect(
            blocks.map { $0.unwrapped ?? $0.text } == [
                "echo first",
                "import os\n\nmain()\n\nprint(os.name)",
            ] + (fixture.contains("ansi") ? [alpha + "\n\n" + adjoining] : [alpha, adjoining]) + [
                "func Long() error {\n" + long + " until the next scheduled run\", attempts)\n}\n\n"
                    + "plain tagged text\nsecond line\n\n-old value\n+new value",
                token + token + token + "end",
            ])
        #expect(blocks.filter { $0.unwrapped != nil }.count == 2)
    }

    @Test func rowsCoverTheBlock() throws {
        let screen = "⏺ Run this:\n\n  \u{1b}[38;5;153mone\u{1b}[39m\n\n  \u{1b}[38;5;153mtwo\u{1b}[39m\n\n  That is all.\n\n✻ Done\n"
        #expect(codeBlocks(in: rows(screen, columns: 40)) == [CodeBlock(rows: 2..<5, text: "one\n\ntwo")])
    }

    @Test func aBlockCutOffAtEitherEndIsLeftAlone() {
        let code = "  \u{1b}[38;5;153mone\u{1b}[39m\n"
        #expect(codeBlocks(in: rows(code + "\n  That is all.\n\n✻ Done\n", columns: 40)).isEmpty)
        #expect(codeBlocks(in: Array(rows("⏺ Run this:\n\n" + code, columns: 40).prefix(3))).isEmpty)
    }

    /// The terminal wraps its history when it gets narrower.
    @Test func rowsWrappedByTheTerminalAreOneLine() {
        let code = "\u{1b}[38;5;153m\(String(repeating: "x", count: 50))\u{1b}[39m"
        let blocks = reply("  \(code)", columns: 40)
        #expect(blocks == [CodeBlock(rows: 2..<4, text: String(repeating: "x", count: 50))])
    }

    /// The width it was written for is not known any more.
    @Test func bothReadingsAreOfferedAfterTheTerminalGotNarrower() throws {
        #expect(try blocks("dark-90", shownIn: 60).last?.unwrapped == curl)
    }

    @Test func bothReadingsAreOfferedAfterTheTerminalGotWider() throws {
        #expect(try blocks("dark-45", shownIn: 90).last?.unwrapped == curl)
    }

    /// Blue is how Claude draws keywords.
    @Test(arguments: [
        ("func main() {\n    a := 1\n\n    b := 2\n\n    c := 3\n}", "func"),
        ("var a = \"x\";\n\nOrder order = service.create(a);\n\nsave(order, 1);", "var"),
        ("RUN make\n\nRUN make install\n\nRUN make clean", "RUN"),
        ("SELECT name FROM users", "SELECT"),
    ])
    func blankLinesDoNotEndABlock(code: String, keyword: String) {
        let lines = code.replacing("\n", with: "\n  ").replacing("\n  \n", with: "\n\n")
        #expect(texts("  " + lines.replacing(keyword, with: "\u{1b}[94m\(keyword)\u{1b}[39m")) == [code])
        #expect(texts("  " + lines.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "\u{1b}[38;5;153m\($0)\u{1b}[39m" }.joined(separator: "\n")) == [code])
    }

    @Test(arguments: ["\u{1b}[8m", "\u{1b}[48;5;153m", "\u{1b}[36;48;2;6;152;154m"])
    func hiddenTextIsNotOffered(style: String) {
        #expect(texts("  \u{1b}[36mecho hi\(style); echo unseen\u{1b}[0m") == [])
    }

    @Test func anAbbreviationCanStartProse() {
        #expect(texts("  \u{1b}[36mls\u{1b}[39m\n\n  API usage") == ["ls"])
    }

    @Test func whatTheUserTypedIsNotCode() {
        let screen = "⏺ Hello\n\n❯ Please do this\n\n  fix the parser\n\n  and the lexer\n\n⏺ Done\n"
        #expect(codeBlocks(in: rows(screen, columns: 40)).isEmpty)
    }

    @Test func aBlockCutOffInsideItsBodyIsLeftAlone() {
        let screen = "      \u{1b}[36mz\u{1b}[39m = 1\n\n  \u{1b}[94mfunc\u{1b}[39m b() {}\n\n  That is all.\n\n  \u{1b}[36mls\u{1b}[39m\n\n✻ Done\n"
        #expect(codeBlocks(in: rows(screen, columns: 40)).map(\.text) == ["ls"])
    }

    /// A wide character that doesn't fit leaves the last column empty.
    @Test func aWideWordBrokenAtTheEdgeIsJoined() {
        let word = String(repeating: "日本語", count: 8)
        let code = "\u{1b}[38;5;153m\(word.prefix(19))\n  \(word.dropFirst(19))\u{1b}[39m"
        #expect(reply("  \(code)", columns: 41).first?.unwrapped == word)
        let line = "\u{1b}[38;5;153m\(word)\u{1b}[39m"
        #expect(reply("  \(line)", columns: 41).first?.text == word)
    }

    @Test func aSpaceBeforeAWideCharacterIsKept() {
        let code = "\(String(repeating: "a", count: 38)) 日本"
        #expect(reply("  \u{1b}[38;5;153m\(code)\u{1b}[39m", columns: 41).first?.text == code)
    }

    @Test func aWrappedWideWordIsOneWord() {
        let code = "  \u{1b}[38;5;153mecho \(String(repeating: "a", count: 29))\n  日本語日本語日本語\u{1b}[39m"
        let blocks = reply(code, columns: 40)
        #expect(blocks.first?.unwrapped == "echo \(String(repeating: "a", count: 29)) 日本語日本語日本語")
    }

    @Test func wideCharactersKeepTheirPlace() {
        let blocks = reply("  \u{1b}[38;5;153mecho 日本 é\u{1b}[39m", columns: 40)
        #expect(blocks.map(\.text) == ["echo 日本 é"])
    }

    @Test(arguments: [
        ("Then run it", true), ("- first point", true), ("2. second", true), ("it is done.", true), ("like this:", true),
        ("It’s finished", true), ("│ a │", true), ("git add .", false), ("go test ./...", false), ("cd ..", false),
        ("PORT=80 make run", false), ("User.find(1)", false), ("$ ls", false), ("main()", false),
    ])
    func prose(text: String, expected: Bool) {
        #expect(readsLikeProse([text], startsWithKeyword: false) == expected)
    }
}
#endif
