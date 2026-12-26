import AgentMonCore
import SwiftUI

/// A message, or what the agent did between two of them.
struct EntryView: View {
    let session: ConversationSession
    let entry: Entry
    /// The agent still adds to it.
    let isBeingWritten: Bool
    let look: TextLook

    var body: some View {
        switch entry {
        case .activity(_, let items): ActivityLine(session: session, items: items, look: look)
        case .message(let item):
            switch item.kind {
            case .user where item.hasCleared: ClearedLine(look: look)
            case .user:
                OwnMessage(text: item.text, isUnread: item.unread, isLive: session.phase == .live, look: look)
            case .text: AgentText(text: item.text, isBeingWritten: isBeingWritten, look: look)
            case .request:
                if let request = item.request {
                    if item.isWaiting {
                        RequestCard(session: session, id: item.id, request: request, look: look)
                    } else {
                        AnsweredRequest(request: request, look: look)
                    }
                }
            case .notice: Notice(text: item.text, look: look)
            case .step: EmptyView()
            }
        }
    }
}

// MARK: Messages

private struct OwnMessage: View {
    let text: String
    let isUnread: Bool
    /// Else it may have been read since.
    let isLive: Bool
    let look: TextLook

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Narrowed(part: 0.82) {
                SelectableText(text: look.plain(text))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .opacity(isUnread ? 0.55 : 1)
                    .background {
                        let bubble = RoundedRectangle(cornerRadius: 18)
                        if isUnread {
                            bubble.strokeBorder(Palette.done.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        } else {
                            bubble.fill(Palette.ownMessage)
                        }
                    }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("You: \(text)")
            .accessibilityAddTraits(.isStaticText)
            if isUnread {
                Text("Read after the current step")
                    .font(.system(size: look.size - 2))
                    .foregroundStyle(Palette.secondaryText)
                    .opacity(isLive ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct ClearedLine: View {
    let look: TextLook

    var body: some View {
        HStack(spacing: 12) {
            line
            Text("Cleared. Nothing above is remembered.")
                .font(.system(size: look.size - 2))
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
                .layoutPriority(1)
            line
        }
        .padding(.vertical, 8)
    }

    private var line: some View { Palette.divider.frame(minWidth: 16).frame(height: 1) }
}

/// Offers its content less than the width there is, which can be unlimited.
private struct Narrowed: Layout {
    var part: CGFloat = 1
    var limit = CGFloat.infinity

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min((proposal.width ?? .infinity) * part, limit)
        return subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct Notice: View {
    let text: String
    let look: TextLook

    var body: some View {
        QuietLine(symbol: "info.circle", look: look) {
            QuietText(text: text, look: look)
        }
    }
}

/// The plan or the questions stay readable. An approval's answer says what it was about.
private struct AnsweredRequest: View {
    let request: Item.Request
    let look: TextLook

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if request.ask == .plan, let plan = request.shown.text { BlocksView(text: plan, look: look).equatable() }
            ForEach(Array(request.questions.enumerated()), id: \.offset) {
                SelectableText(text: look.plain($1.text.unhidden(inProse: true)))
            }
            if let answer = request.answer { Answer(text: answer, look: look) }
        }
    }
}

struct Answer: View {
    let text: String
    let look: TextLook

    var body: some View {
        QuietLine(symbol: "person", look: look) {
            QuietText(text: text, look: look)
        }
    }
}

struct QuietText: View {
    let text: String
    let look: TextLook

    var body: some View {
        SelectableText(text: TextLook(size: look.size - 1).plain(text, Palette.secondaryText))
            // A Mac's text view does not tell SwiftUI where its first line stands.
            .alignmentGuide(.firstTextBaseline) { _ in PlatformFont.systemFont(ofSize: look.size - 1).ascender }
    }
}

private struct QuietLine<Content: View>: View {
    let symbol: String
    let look: TextLook
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).frame(width: look.size).accessibilityHidden(true)
            content
        }
        .font(.system(size: look.size - 1))
        .foregroundStyle(Palette.secondaryText)
    }
}

/// The agent's text. What is added while it is on screen appears evenly instead of
/// in the lumps it arrives in.
struct AgentText: View {
    private static let frame = Duration.seconds(1) / 60

    let text: String
    let isBeingWritten: Bool
    let look: TextLook
    /// Nil shows everything, as at first sight.
    @State private var shown: Int?
    @State private var lastFrame: ContinuousClock.Instant?
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private var isPaced: Bool { isBeingWritten && !reducesMotion }

    var body: some View {
        BlocksView(
            text: isPaced ? shown.map { String(text.prefix($0)) } ?? text : text, isBeingWritten: isBeingWritten, look: look
        )
        .equatable()
        .task(id: isPaced ? text : nil) { await catchUp() }
    }

    private func catchUp() async {
        guard isPaced, var count = shown else {
            shown = isPaced ? text.count : nil
            return
        }
        while !Task.isCancelled {
            let now = ContinuousClock.now
            let elapsed = lastFrame.map { now - $0 } ?? Self.frame
            if elapsed < Self.frame {
                try? await Task.sleep(for: Self.frame - elapsed)
                continue
            }
            let next = revealed(of: text, from: count, elapsed: elapsed)
            lastFrame = next == count ? nil : now
            if next == count { return }
            count = next
            shown = count
        }
    }
}

/// Reads its text again only when that has changed.
struct BlocksView: View, Equatable {
    let text: String
    var isBeingWritten = false
    var isQuoted = false
    let look: TextLook

    var body: some View {
        let blocks = blocks(text, isBeingWritten: isBeingWritten, isQuoted: isQuoted)
        VStack(alignment: .leading, spacing: (look.size * 0.7).rounded()) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let text): SelectableText(text: look.text(text), fills: true)
                case .code(let language, let code):
                    CodeBox(text: look.code(code.unhidden(inProse: true)), copied: code)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(["Code", language].compactMap(\.self).joined(separator: ", "))
                case .table(let rows, let markdown):
                    CopyBox(copied: markdown) {
                        TableView(rows: rows, look: look).equatable().padding(.vertical, 11)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Table")
                case .quote(let markdown):
                    CopyBox(copied: markdown) {
                        AnyView(BlocksView(text: markdown, isQuoted: true, look: look).equatable())
                            .padding(.vertical, 10)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Quote")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct CodeBox: View {
    let text: NSAttributedString
    /// All of it. Nil if that is not known yet.
    let copied: String?
    /// Else it scrolls sideways, as wrapped code is hard to read.
    var wraps = false

    var body: some View {
        CopyBox(copied: copied) {
            if wraps {
                SelectableText(text: text, fills: true).padding(.vertical, 11)
            } else {
                ScrollView(.horizontal) {
                    SelectableText(text: text).padding(.vertical, 11)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
    }
}

private struct CopyBox<Content: View>: View {
    let copied: String?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            content
            if let copied { CopyButton(text: copied) }
        }
        .padding(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: copied == nil ? 14 : 2))
        .background(Palette.background, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.ring) }
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        Button {
            Clipboard.copy(text)
            isCopied = true
            copies += 1
        } label: {
            Image(systemName: isCopied ? "checkmark" : "square.on.square")
                .textSize(14, weight: .medium)
                .limitsTextSize()
                .foregroundStyle(Palette.secondaryText)
                .frame(width: 40, height: 40)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCopied ? "Copied" : "Copy")
        .sensoryFeedback(.success, trigger: copies)
        .task(id: copies) {
            if (try? await Task.sleep(for: .seconds(1.5))) != nil { isCopied = false }
        }
    }
}

/// Laying out a grid takes longer the more cells it has, and happens for each row
/// that arrives. One text view for each cell takes longer still.
private struct TableView: View, Equatable {
    /// With these, one more row takes 30 ms on an M-series Mac if every cell wraps.
    static let mostCells = 300

    let rows: [[AttributedString]]
    let look: TextLook

    var body: some View {
        ScrollView(.horizontal) {
            if rows.count * rows[0].count > Self.mostCells {
                SelectableText(text: look.table(rows))
            } else {
                // Else the scroll view proposes the grid's own size to it, and a grid shares a
                // width it is given equally: cells wrap that were measured on one line.
                TableGrid(rows: rows, look: look).fixedSize()
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

/// Its cells wrap. On an iPhone a cell is copied as a whole.
private struct TableGrid: View {
    let rows: [[AttributedString]]
    let look: TextLook
    @Environment(InputRouter.self) private var router

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: TextLook.columnGap, verticalSpacing: 7) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { column in
                        Narrowed(limit: look.size * 22) {
                            Text(underlined(rows[row][column])).fontWeight(row == 0 ? .semibold : nil)
                        }
                    }
                }
                if row == 0 { Divider().overlay(Palette.divider).gridCellUnsizedAxes(.horizontal) }
            }
        }
        .font(.system(size: look.size))
        .foregroundStyle(Palette.text)
        .tint(Palette.text)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            router.follow(url.absoluteString)
            return .handled
        })
    }

    private func underlined(_ cell: AttributedString) -> AttributedString {
        var cell = cell
        for (link, range) in cell.runs[\.link] where link != nil { cell[range].underlineStyle = .single }
        return cell
    }
}

// MARK: Activity

/// One line for several steps, which the drawer shows.
private struct ActivityLine: View {
    let session: ConversationSession
    let items: [Item]
    let look: TextLook
    @Environment(InputRouter.self) private var router

    private var isShown: Bool {
        guard case .activity(session.ref, let id) = router.drawer else { return false }
        return items.contains { $0.id == id }
    }

    private var symbol: String {
        if items.contains(where: { $0.step?.state == .running }) { return "ellipsis" }
        return hasFailed(items) ? "xmark" : "checkmark"
    }

    var body: some View {
        Button { router.toggle(.activity(session.ref, items[0].id), isShown: isShown) } label: {
            QuietLine(symbol: symbol, look: look) {
                Text(summary(items)).lineLimit(1)
                Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the steps")
        .modifier(DrawerLine(isShown: isShown))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StepView: View {
    let session: ConversationSession
    let id: String
    /// Its output and changes may be cut.
    let step: Item.Step
    let look: TextLook
    let onShowAll: () -> Void
    @State private var isAsking = false

    private var small: TextLook { TextLook(size: look.size - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch step.verb {
            case .run:
                SelectableText(text: small.code(step.title.unhidden()))
                if step.state == .failed { line("Failed") }
            case .search, .web:
                line(summary([step]))
                SelectableText(text: small.code(step.title.unhidden()))
            case .read, .edit, .helper, .other:
                line(summary([step]))
            }
            ForEach(step.changes, id: \.self) { change in
                SelectableText(text: small.plain(change.path.unhidden(), Palette.secondaryText))
                CodeBox(text: small.diff(change.diff.withoutLastNewline), copied: step.cut ? nil : change.diff)
            }
            if let output = step.output, !output.isEmpty {
                CodeBox(text: small.code(output.withoutLastNewline, Palette.secondaryText), copied: step.cut ? nil : output)
            }
            if step.cut {
                Button("Show all") { showAll() }
                    .buttonStyle(PillButtonStyle())
                    .disabled(isAsking || session.phase != .live)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: small.size)).foregroundStyle(Palette.secondaryText)
    }

    private func showAll() {
        isAsking = true
        onShowAll()
        Task {
            await session.loadWhole(id)
            isAsking = false
        }
    }
}
