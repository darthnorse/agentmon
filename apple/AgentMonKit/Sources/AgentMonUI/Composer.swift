import AgentMonCore
import SwiftUI

/// The message box of one conversation.
struct Composer: View {
    let app: AppModel
    let workspace: Workspace
    let session: ConversationSession
    /// The conversation is about to end, and with it what is sent now.
    var isSwitching = false
    /// With one line of text.
    static func minHeight(fontSize: CGFloat) -> CGFloat {
        MessageTextView.height(lines: 1, .systemFont(ofSize: fontSize)) + padding.top + padding.bottom + margins.bottom
    }
    private static let padding = EdgeInsets(top: 3, leading: 2, bottom: 3, trailing: 6)
    private static let margins = EdgeInsets(top: 0, leading: 10, bottom: 10, trailing: 10)
    @Environment(InputRouter.self) private var router
    @ScaledMetric private var scale = 1.0
    @State private var armed: [Bool]?

    private var ref: PaneRef { session.ref }
    private var name: String { app.name(of: ref) }
    private var draft: Draft { workspace.drafts[ref] ?? Draft() }
    private var commands: CommandChoices { CommandChoices(workspace: workspace, ref: ref) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AttachmentList(app: app, workspace: workspace, ref: ref)
            MessageRows {
                AttachButton(onPick: attach)
                field
                ZStack { ModeMenu(session: session, name: name) }
                button
            }
            .limitsTextSize()
            note.map(MessageNote.init)
        }
        .padding(Self.padding)
        .raised(in: .rect(cornerRadius: 24))
        .padding(Self.margins)
        .frame(maxWidth: 744)
    }

    private var field: some View {
        let placeholder = session.isWaiting ? "Or tell \(name) what to do" : "Message \(name)"
        let size = app.settings.conversationFontSize * scale
        // The session keeps the box, so what the box keeps must not hold the session.
        return ComposerField(
            host: ComposerHost.host(for: session),
            draft: Binding { [workspace, ref] in workspace.drafts[ref]?.text ?? "" } set: { [workspace, ref] in
                workspace.drafts[ref, default: Draft()].text = $0
            },
            label: placeholder, identifier: "message-\(name)", fontSize: size,
            actions: ComposerActions(
                onFocus: { [router, ref] in router.entered(ref) },
                onSend: { [workspace, ref, commands, isSwitching] in
                    if let command = commands.completion {
                        commands.choose(command)
                    } else if !isSwitching {
                        workspace.sendDraft(ref)
                    }
                },
                onEscape: { [commands, weak session] in if !commands.close(), session?.canStop == true { session?.stop() } },
                onListKey: commands.take,
                onFiles: { [workspace, ref] in workspace.attach($0, to: ref) })
        )
        .placeholder(draft.text.isEmpty ? placeholder : nil, font: .system(size: size))
    }

    private var button: some View {
        MessageButton(
            symbol: stops ? "stop.fill" : "arrow.up", label: stops ? "Stop \(name)" : "Send to \(name)", isLight: !stops,
            action: press
        )
        .disabled(!canPress || stops && armed != [true])
        // The second click of a double click on Send would stop the agent.
        .arms($armed, with: [stops], after: .seconds(0.5))
    }

    /// What the button does: stop, or send.
    var stops: Bool { session.canStop && draft.isEmpty }

    var canPress: Bool { stops || !isSwitching && workspace.canSend(ref) }

    func press() {
        if stops { return session.stop() }
        ComposerHost.host(for: session).textView.finishComposing()
        if !isSwitching { workspace.sendDraft(ref) }
    }

    var note: String? {
        session.phase == .live ? session.refusal?.reason : draft.isEmpty ? nil : "Not connected"
    }

    private func attach(_ files: [IncomingFile]) { workspace.attach(files, to: ref) }
}

/// The + button, the text, the mode and the send button in one row. Where that leaves
/// the text too little, it gets a row of its own above the others.
private struct MessageRows: Layout {
    private let spacing: CGFloat = 2
    private let minTextWidth: CGFloat = 120
    /// Beside the box's round corners.
    private let inset: CGFloat = 9

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        let plus = subviews[0].sizeThatFits(.unspecified)
        let button = subviews[3].sizeThatFits(.unspecified)
        let room = width - plus.width - button.width - 2 * spacing
        func modeWidth(_ width: CGFloat) -> CGFloat { subviews[2].sizeThatFits(.init(width: width, height: nil)).width }
        let offer = max(0, room - minTextWidth - spacing)
        let isApart = modeWidth(offer) >= offer
        let mode = modeWidth(isApart ? room : offer)
        let textWidth = isApart ? width - 2 * inset : room - mode - spacing
        let text = subviews[1].sizeThatFits(.init(width: textWidth, height: nil)).height
        let height = isApart ? text + plus.height : max(text, plus.height)
        let top = height - plus.height
        return [
            CGRect(x: 0, y: top, width: plus.width, height: plus.height),
            CGRect(x: isApart ? inset : plus.width + spacing, y: isApart ? 0 : height - text, width: textWidth, height: text),
            CGRect(x: width - button.width - spacing - mode, y: top, width: mode, height: plus.height),
            CGRect(x: width - button.width, y: height - button.height, width: button.width, height: button.height),
        ]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        return CGSize(width: width, height: frames(width, subviews)[3].maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .init(frame.size))
        }
    }
}

// MARK: Parts

/// The round button at its end.
struct MessageButton: View {
    static let length: CGFloat = 44

    let symbol: String
    let label: String
    var isLight = true
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .textSize(isLight ? 18 : 15, weight: .semibold)
                .foregroundStyle(isLight ? Palette.background : Palette.text)
                .frame(width: 38, height: 38)
                .background((isLight ? Palette.text : Palette.selected).opacity(isEnabled ? 1 : 0.35), in: .circle)
                .frame(width: Self.length, height: Self.length)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Why a message can't be sent, or was refused.
struct MessageNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Palette.secondaryText)
            .padding(.leading, 16)
            .padding(.bottom, 8)
    }
}

extension View {
    /// - Parameter text: Nil once something is written.
    func placeholder(_ text: String?, font: Font) -> some View {
        overlay {
            if let text {
                Text(text)
                    .font(font)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                    .padding(.horizontal, MessageTextView.sideInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
