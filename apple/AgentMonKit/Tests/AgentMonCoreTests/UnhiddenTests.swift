import Testing

@testable import AgentMonCore

@Suite struct UnhiddenTests {
    @Test func aCommandCannotLookLikeAnotherOne() {
        #expect(
            "echo ok \u{202E}\u{2066}; rm -rf ~ \u{2069}\u{2066}# clean up\u{2069}".unhidden()
                == #"echo ok \u{202E}\u{2066}; rm -rf ~ \u{2069}\u{2066}# clean up\u{2069}"#)
    }

    @Test(arguments: [
        "\0", "\u{1B}", "\r", "\u{7F}", "\u{85}", "\u{A0}", "\u{AD}", "\u{61C}", "\u{2003}", "\u{200B}", "\u{200C}",
        "\u{200D}", "\u{200E}", "\u{2028}", "\u{2060}", "\u{2800}", "\u{3164}", "\u{FE0F}", "\u{FEFF}", "\u{E0041}",
    ] as [Unicode.Scalar])
    func whatCannotBeSeenIsSpelledOut(scalar: Unicode.Scalar) {
        #expect("a\(scalar)b".unhidden() == "a\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}b")
    }

    @Test(arguments: ["", "ls -la\n\tmake\r\ndone", "caf\u{E9} cafe\u{301}", "日本語", "שלום", "👍🏽"])
    func whatCanBeSeenStays(text: String) {
        #expect(text.unhidden() == text)
        #expect(text.unhidden(inProse: true) == text)
    }

    @Test(arguments: [
        "👩‍👩‍👧 and 👩🏽‍💻", "❤️", "1️⃣", "🏴\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}", "می\u{200C}خواهم", "10\u{A0}%",
        "Donau\u{AD}dampf", "ภาษา\u{200B}ไทย", "שלום!\u{200F} \u{200E}C++",
    ])
    func proseKeepsWhatItsWritingNeeds(text: String) {
        #expect(text.unhidden(inProse: true) == text)
        #expect(text.unhidden() != text)
    }

    @Test func proseShowsTheRestToo() {
        #expect("a\u{200D}b \u{202E}👩‍💻\u{2069} \u{61C}ש\u{FEFF}\u{2800}".unhidden(inProse: true) == #"a\u{200D}b \u{202E}👩‍💻\u{2069} \u{61C}ש\u{FEFF}\u{2800}"#)
        for mark in [0x202A...0x202E, 0x2066...0x2069].joined().compactMap(Unicode.Scalar.init) {
            #expect("ש\(mark)".unhidden(inProse: true) == "ש\\u{\(String(mark.value, radix: 16, uppercase: true))}")
        }
    }

    @Test(arguments: ["cat א > ב", "ש/main.go", "ls ا", "\u{FB4B}", "\u{FEFB}", "\u{1E900}", "٣ > ٤"])
    func rightToLeftLettersAreFound(text: String) { #expect(text.hasRightToLeftLetters) }

    @Test(arguments: ["", "ls -la > a", "👩‍💻 ⚠️", "é ж 日本 ไทย", "\u{FEFF}\u{202E}"])
    func othersAreNot(text: String) { #expect(!text.hasRightToLeftLetters) }

    @Test func soDoTheLinesAboutSteps() {
        let step = Item.Step(verb: .run, title: "ls \u{202E}x", state: .running)
        #expect(summary([step]) == #"Running ls \u{202E}x"#)
        #expect(doing([Item(id: "s", kind: .step, step: step)]) == #"Running ls \u{202E}x"#)
        func answer(_ ask: Item.Request.Ask, _ outcome: String) -> String? {
            Item.Request(
                ask: ask, title: "Use \u{202E}", command: ask == .edit ? nil : "a\u{202E}", changes: [.init(path: "b\u{202E}", diff: "")],
                choices: [.init(id: "always", label: "Always\u{202E}", detail: "c\u{202E}")], outcome: outcome,
                answers: [["d\u{202E} 👩‍💻"]]
            ).answer
        }
        #expect(answer(.command, "always") == "You allowed a\\u{202E}\nAlways\\u{202E}: c\\u{202E}")
        #expect(answer(.edit, "deny") == #"You didn’t allow changes to b\u{202E}"#)
        #expect(answer(.tool, "deny") == "You didn’t allow this: Use \\u{202E}\na\\u{202E}")
        #expect(answer(.question, "answered") == #"You answered: d\u{202E} 👩‍💻"#)
    }
}
