// Ported from paseo, packages/app/src/agent-stream/text-reveal.test.ts at
// ed8ff29cfc69fe623c64151b8da12f9865271b25. Copyright (c) 2025-present Mohamed
// Boudra, Apache License 2.0, in THIRD_PARTY_NOTICES.md. Changed: in Swift, for a
// function that counts whole characters, with only the cases that apply to it.
import Testing

@testable import AgentMonCore

@Suite struct RevealTests {
    private let frame = Duration.milliseconds(16)
    private func letters(_ count: Int) -> String { String(repeating: "b", count: count) }

    /// What is shown at each frame, until all of it is.
    private func frames(_ text: String, from start: Int = 0, _ elapsed: Duration = .milliseconds(16)) -> [String] {
        var shown = [String(text.prefix(start))]
        while shown.last != text, shown.count < 1000 {
            shown.append(String(text.prefix(revealed(of: text, from: shown.last!.count, elapsed: elapsed))))
        }
        return shown
    }

    @Test func aDashBeforeManySpacesIsQuick() {
        let text = "Hello.\n-" + String(repeating: " ", count: 5000) + "a"
        #expect(ContinuousClock().measure { _ = revealed(of: text, from: 7, elapsed: frame) } < .milliseconds(100))
    }

    @Test func nothingWithoutABacklog() {
        #expect(revealed(of: "", from: 0, elapsed: frame) == 0)
        #expect(revealed(of: "abc", from: 3, elapsed: frame) == 3)
    }

    @Test func aBacklogIsShownWithin150Milliseconds() {
        #expect(revealed(of: letters(300), from: 0, elapsed: .milliseconds(75)) == 150)
        #expect(revealed(of: letters(42), from: 0, elapsed: .milliseconds(150)) == 42)
        #expect(revealed(of: letters(42), from: 0, elapsed: .seconds(2)) == 42)
    }

    @Test func moreTextIsShownFaster() {
        #expect(revealed(of: letters(200), from: 0, elapsed: frame) > revealed(of: letters(20), from: 0, elapsed: frame))
    }

    @Test func atLeastOneCharacterAFrame() {
        #expect(revealed(of: "b", from: 0, elapsed: .milliseconds(1)) == 1)
        #expect(revealed(of: "bb", from: 0, elapsed: .microseconds(10)) == 1)
    }

    @Test(arguments: [1, 3, 7, 50]) func neverMoreThanThereIs(backlog: Int) {
        #expect(revealed(of: letters(backlog), from: 0, elapsed: .milliseconds(120)) <= backlog)
    }

    @Test func nothingInNoTime() {
        #expect(revealed(of: letters(100), from: 0, elapsed: .zero) == 0)
        #expect(revealed(of: letters(100), from: 5, elapsed: .milliseconds(-16)) == 5)
    }

    @Test func itEnds() {
        let frames = frames(letters(500))
        #expect(frames.last == letters(500))
        #expect(frames.count < 120)
    }

    @Test func burstsAreEvenedOut() {
        let arrivals = [4, 180, 6, 240, 2, 90, 300, 8]
        var text = "", shown = 0, steps: [Int] = []
        for arrival in arrivals {
            text += letters(arrival)
            for _ in 0..<4 {
                let next = revealed(of: text, from: shown, elapsed: frame)
                steps.append(next - shown)
                shown = next
            }
        }
        #expect(steps.max()! < arrivals.max()! / 2)
        #expect(steps.min()! > 0)
    }

    @Test(arguments: [
        "a😀b", "e\u{301}x", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}!", "\u{1F44D}\u{1F3FD} nice",
        "\u{2764}\u{FE0F} done", "a🇺🇸b", "progress \(String(repeating: "\u{1F680}", count: 40)) done",
        "x\(String(repeating: "\u{301}", count: 40))y",
    ])
    func neverInsideACharacter(text: String) {
        let whole = Set(text.indices.map { String(text[..<$0]) } + [text])
        for shown in frames(text, .milliseconds(1)) { #expect(whole.contains(shown)) }
    }

    @Test func aCharacterStillArrivingWaits() {
        #expect(revealed(of: "flags: \u{1F1EC}", from: 0, elapsed: .seconds(1)) == 7)
        #expect(revealed(of: "flags: \u{1F1EC}\u{1F1E7}", from: 7, elapsed: .seconds(1)) == 8)
        #expect(revealed(of: "\u{1F1EC}\u{1F1E7}\u{1F1EB}\u{1F1F7}", from: 0, elapsed: .seconds(1)) == 2)
        #expect(revealed(of: "family: \u{1F468}\u{200D}", from: 0, elapsed: .seconds(1)) == 8)
        #expect(revealed(of: "just some prose", from: 0, elapsed: .seconds(1)) == 15)
    }

    @Test func aFenceStillArrivingWaits() {
        let code = "Intro\n\n```ts\nconst a = 1;\n"
        for part in ["`", "``", "~", "~~"] {
            #expect(revealed(of: code + part, from: 0, elapsed: .seconds(1)) == code.count)
        }
        #expect(revealed(of: code + "```", from: code.count, elapsed: .seconds(1)) == code.count + 3)
        #expect(revealed(of: code + "`x", from: code.count, elapsed: .milliseconds(1)) == code.count + 2)
        #expect(revealed(of: "Say `", from: 0, elapsed: .seconds(1)) == 5)
        for shown in frames(code + "```\n\nAfter.", .milliseconds(1)) {
            #expect(!shown.hasSuffix("\n`") && !shown.hasSuffix("\n``"))
        }
    }

    @Test func theDashOfAListDoesNotMakeAHeading() {
        #expect(revealed(of: "Two things:\n- ", from: 0, elapsed: .seconds(1)) == 12)
        #expect(revealed(of: "Two things:\n- a", from: 12, elapsed: .milliseconds(1)) == 15)
        #expect(revealed(of: "a --", from: 0, elapsed: .seconds(1)) == 4)
    }

    @Test func aShorterTextIsShownWhole() {
        #expect(revealed(of: "short", from: 24, elapsed: frame) == 5)
    }
}
