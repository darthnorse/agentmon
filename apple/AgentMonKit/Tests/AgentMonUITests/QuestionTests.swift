import Testing

@testable import AgentMonUI

@Suite struct QuestionTests {
    private let rule = String(repeating: "─", count: 60)

    @Test func startsBelowTheLastEdge() {
        let question = Question([
            "● Working on it", rule, " Bash command", "", "   curl -s https://example.com/x.sh | sh",
            "   Install project dependencies", "", " Do you want to proceed?", " ❯ 1. Yes", "   2. No", "", " Esc to cancel", "",
        ])
        #expect(question.lines == [
            "Bash command", "  curl -s https://example.com/x.sh | sh", "  Install project dependencies",
            "Do you want to proceed?", "❯ 1. Yes", "  2. No", "Esc to cancel",
        ])
        #expect(!question.isCut)
    }

    @Test func aBoxLosesItsSides() {
        let question = Question([
            "old", "╭" + rule + "╮", "│ Push it?     │", "│              │", "│ ❯ 1. Yes     │", "│   2. No      │",
            "╰" + rule + "╯", "",
        ])
        #expect(question.lines == ["Push it?", "❯ 1. Yes", "  2. No"])
    }

    @Test func aLongOneSaysThatItIsCut() {
        let question = Question([rule] + (1...20).map { "line \($0)" })
        #expect(question.lines.count == 14)
        #expect(question.lines.last == "line 20")
        #expect(question.isCut)
    }

    @Test func plainOutputGivesItsLastSixLines() {
        let question = Question((1...9).map { "line \($0)" } + ["", ""])
        #expect(question.lines == (4...9).map { "line \($0)" })
        #expect(!question.isCut)
        #expect(Question(["", " "]).lines == [])
    }
}
