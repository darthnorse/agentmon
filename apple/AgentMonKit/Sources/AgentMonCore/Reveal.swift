// Ported from paseo, packages/app/src/agent-stream/text-reveal.ts at
// ed8ff29cfc69fe623c64151b8da12f9865271b25. Copyright (c) 2025-present Mohamed
// Boudra, Apache License 2.0, in THIRD_PARTY_NOTICES.md. Changed: in Swift, as one
// function that counts whole characters, and the start of a line that can still
// become a fence or a list waits also outside a code block.

private let horizon = Duration.milliseconds(150)

/// How many characters of a text that is being written to show, after `count` of
/// them were shown for a while. It arrives in lumps; the more there is to catch up
/// with, the faster this goes.
public func revealed(of text: String, from count: Int, elapsed: Duration) -> Int {
    let total = text.count - unfinishedEnd(text)
    let backlog = total - count
    guard backlog > 0 else { return max(0, min(count, text.count)) }
    guard elapsed > .zero else { return count }
    guard elapsed < horizon else { return total }
    var shown = count + max(1, Int((Double(backlog) * (elapsed / horizon)).rounded(.up)))
    while shown < total, unfinishedEnd(text.prefix(shown)) > 0 { shown += 1 }
    return min(total, shown)
}

/// How many characters at the end would look like something else for a moment.
private func unfinishedEnd(_ text: some StringProtocol) -> Int {
    guard let last = text.last else { return 0 }
    // Two backticks are a line of their own until there are three, and a dash below
    // a text makes that a heading until the item of a list follows.
    let line = text.suffix(while: { !$0.isNewline })
    // This is asked for one more character after another, so not of a long line.
    if line.count <= 100 {
        let mark = line.filter { $0 != " " }
        if 1...2 ~= mark.count, "`~-=".contains(mark.first!), mark.first == mark.last { return line.count }
    }

    let scalars = last.unicodeScalars
    let isHalfFlag = scalars.count == 1 && (0x1F1E6...0x1F1FF).contains(scalars.first!.value)
    return isHalfFlag || scalars.last == "\u{200D}" ? 1 : 0
}

extension StringProtocol {
    fileprivate func suffix(while isIncluded: (Character) -> Bool) -> SubSequence {
        self[(lastIndex { !isIncluded($0) }.map(index(after:)) ?? startIndex)...]
    }
}
