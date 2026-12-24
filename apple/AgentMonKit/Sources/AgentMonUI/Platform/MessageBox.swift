import AgentMonCore
import SwiftUI

#if os(macOS)
    /// The Mac types straight into the terminal.
    struct MessageBox: View {
        let app: AppModel
        let workspace: Workspace
        let ref: PaneRef

        var body: some View { EmptyView() }
    }
#else
    import UIKit

    struct MessageBox: View {
        let app: AppModel
        let workspace: Workspace
        let ref: PaneRef
        @Environment(InputRouter.self) private var router
        /// Read only to measure the line again for a new text size, which UIFont
        /// doesn't announce.
        @Environment(\.dynamicTypeSize) private var textSize

        private var session: TerminalSession? { workspace.terminal(for: ref) }
        private var draft: Draft { workspace.drafts[ref] ?? Draft() }
        private var text: Binding<String> {
            Binding { draft.text } set: { workspace.drafts[ref, default: Draft()].text = $0 }
        }
        private var isConnected: Bool { session?.takesText == true }
        private var placeholder: String { "Message \(app.name(of: ref))" }

        /// Takes the room of one line whatever is in it, and grows over the terminal.
        /// Nothing but that room while a conversation is active.
        /// Taking room from the terminals would resize their sessions.
        var body: some View {
            let _ = textSize
            Color.clear
                .frame(height: MessageField.minHeight + 2 * Self.padding + 2 * Self.margin)
                .overlay(alignment: .bottom) {
                    if let session { box(session).fixedSize(horizontal: false, vertical: true) }
                }
        }

        private static let padding: CGFloat = 4
        private static let margin: CGFloat = 8

        private func box(_ session: TerminalSession) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                AttachmentList(app: app, workspace: workspace, ref: ref)
                HStack(alignment: .bottom, spacing: 2) {
                    AttachButton(onPick: attach)
                    MessageField(
                        text: text, placeholder: placeholder, router: router,
                        onSend: { workspace.sendDraft(ref) }, onFiles: attach
                    )
                    .placeholder(draft.text.isEmpty ? placeholder : nil, font: .body)
                    button("keyboard", "Type straight into the terminal") {
                        TerminalHost.host(for: session).focus()
                    }
                    MessageButton(symbol: "arrow.up", label: "Send") { workspace.sendDraft(ref) }
                        .disabled(!workspace.canSend(ref))
                }
                .limitsTextSize()
                if !draft.isEmpty, !isConnected { MessageNote(text: "Not connected") }
            }
            .padding(Self.padding)
            .raised(in: .rect(cornerRadius: 26))
            .onFileDrop(attach)
            .frame(maxWidth: 860)
            .padding(.horizontal, 10)
            .padding(.vertical, Self.margin)
        }

        private func attach(_ files: [IncomingFile]) { workspace.attach(files, to: ref, typed: false) }

        private func button(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .textSize(18)
                    .foregroundStyle(Palette.text)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
        }
    }

    /// A text view rather than a SwiftUI field, which can't carry the key row.
    private struct MessageField: UIViewRepresentable {
        @Binding var text: String
        let placeholder: String
        let router: InputRouter
        let onSend: () -> Void
        let onFiles: ([IncomingFile]) -> Void

        private static var font: UIFont { .preferredFont(forTextStyle: .body) }
        static var minHeight: CGFloat { MessageTextView.height(lines: 1, font) }

        func makeUIView(context: Context) -> MessageTextView {
            let view = MessageTextView()
            view.keyRow = KeyboardBar(router: router, field: view)
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return view
        }

        func updateUIView(_ view: MessageTextView, context: Context) {
            view.onChange = { [weak view] in text = view?.text ?? "" }
            view.onSend = onSend
            view.onFiles = onFiles
            view.onEscape = { [weak router] in router?.perform(.esc) }
            view.onSelectTile = { [weak router] in router?.perform(.selectTile($0)) }
            view.onTab = { [weak router] in router?.terminal?.press($0 ? .shiftTab : .tab) }
            view.use(Self.font)
            view.name(placeholder, identifier: "message")
            if view.text != text { view.text = text }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: MessageTextView, context: Context) -> CGSize? {
            uiView.size(proposal)
        }
    }
#endif
