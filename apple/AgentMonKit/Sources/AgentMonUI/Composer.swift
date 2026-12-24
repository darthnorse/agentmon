import AgentMonCore
import SwiftUI

/// The message box of one conversation.
struct Composer: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef
    /// With one line of text.
    static func minHeight(fontSize: CGFloat) -> CGFloat {
        MessageTextView.height(lines: 1, .systemFont(ofSize: fontSize)) + padding.top + padding.bottom + margins.bottom
    }
    private static let padding = EdgeInsets(top: 3, leading: 2, bottom: 3, trailing: 6)
    private static let margins = EdgeInsets(top: 0, leading: 10, bottom: 10, trailing: 10)
    @ScaledMetric private var scale = 1.0

    private var name: String { app.name(of: ref) }
    private var draft: Draft { workspace.drafts[ref] ?? Draft() }

    var body: some View {
        if let session = workspace.conversation(for: ref) {
            VStack(alignment: .leading, spacing: 0) {
                AttachmentList(app: app, workspace: workspace, ref: ref)
                HStack(alignment: .bottom, spacing: 2) {
                    AttachButton(onPick: attach)
                    field(session)
                    mode(session)
                    button(session)
                }
                .limitsTextSize()
                note(session).map(MessageNote.init)
            }
            .padding(Self.padding)
            .raised(in: .rect(cornerRadius: 24))
            .padding(Self.margins)
            .frame(maxWidth: 744)
        }
    }

    private func field(_ session: ConversationSession) -> some View {
        let placeholder = session.state?.status == .waiting ? "Or tell \(name) what to do" : "Message \(name)"
        let size = app.settings.conversationFontSize * scale
        return ComposerField(
            host: ComposerHost.host(for: session),
            draft: Binding { draft.text } set: { workspace.drafts[ref, default: Draft()].text = $0 },
            label: placeholder, identifier: "message-\(name)", fontSize: size,
            onFocus: { if workspace.active != ref { workspace.activate(ref) } },
            onSend: { workspace.sendDraft(ref) },
            onEscape: { [weak session] in if session?.isWorking == true { session?.stop() } },
            onFiles: attach
        )
        .placeholder(draft.text.isEmpty ? placeholder : nil, font: .system(size: size))
    }

    @ViewBuilder private func mode(_ session: ConversationSession) -> some View {
        if let state = session.state, let mode = state.modes.first(where: { $0.id == state.mode }) {
            Text(mode.name)
                .textSize(13)
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: MessageButton.length)
        }
    }

    private func button(_ session: ConversationSession) -> some View {
        let stops = stops(session)
        return MessageButton(
            symbol: stops ? "stop.fill" : "arrow.up", label: stops ? "Stop \(name)" : "Send to \(name)", isLight: !stops,
            action: { press(session) }
        )
        .disabled(!canPress(session))
    }

    /// What the button does: stop, or send.
    func stops(_ session: ConversationSession) -> Bool { session.isWorking && draft.isEmpty }

    func canPress(_ session: ConversationSession) -> Bool {
        stops(session) ? session.phase == .live : workspace.canSend(ref)
    }

    func press(_ session: ConversationSession) {
        if stops(session) { return session.stop() }
        ComposerHost.host(for: session).textView.finishComposing()
        workspace.sendDraft(ref)
    }

    func note(_ session: ConversationSession) -> String? {
        session.phase == .live ? session.refusal : draft.isEmpty ? nil : "Not connected"
    }

    private func attach(_ files: [IncomingFile]) { workspace.attach(files, to: ref, typed: false) }
}

// MARK: Parts of every message box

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
