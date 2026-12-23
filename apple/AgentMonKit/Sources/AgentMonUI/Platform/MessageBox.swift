import AgentMonCore
import SwiftUI

#if os(macOS)
    /// The Mac types straight into the terminal.
    struct MessageBox: View {
        let workspace: Workspace
        let ref: PaneRef
        let name: String
        let host: String

        var body: some View { EmptyView() }
    }
#else
    import UIKit

    struct MessageBox: View {
        let workspace: Workspace
        let ref: PaneRef
        let name: String
        let host: String
        @Environment(InputRouter.self) private var router

        private var session: TerminalSession { workspace.session(for: ref) }
        private var draft: Draft { workspace.drafts[ref] ?? Draft() }
        private var text: Binding<String> {
            Binding { draft.text } set: { workspace.drafts[ref, default: Draft()].text = $0 }
        }
        private var isConnected: Bool { session.phase == .live }
        private var canSend: Bool { draft.message != nil && isConnected }

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                attachments
                HStack(alignment: .bottom, spacing: 2) {
                    AttachButton(onPick: attach)
                    MessageField(
                        text: text, placeholder: "Message \(name)", router: router,
                        onSend: { workspace.sendDraft(ref) }, onPasteFiles: { Clipboard.read(onFiles: attach, onText: { _ in }) })
                    button("keyboard", "Type straight into the terminal") {
                        TerminalHost.host(for: session).focus()
                    }
                    sendButton
                }
                if !draft.isEmpty, !isConnected {
                    Text("Not connected")
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.leading, 16)
                        .padding(.bottom, 8)
                }
            }
            .padding(4)
            .raised(in: .rect(cornerRadius: 26))
            .onDrop(of: [.item], isTargeted: nil) { items in
                let files = items.compactMap(IncomingFile.init(provider:))
                attach(files)
                return !files.isEmpty
            }
            .frame(maxWidth: 860)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }

        private func attach(_ files: [IncomingFile]) { workspace.attach(files, to: ref, typed: false) }

        @ViewBuilder private var attachments: some View {
            let files = draft.attachments
            if !files.isEmpty {
                let rows = VStack(spacing: 6) {
                    ForEach(files) { file in
                        AttachmentRow(file: file, host: host) { workspace.remove(file, from: ref) }
                    }
                }
                Group {
                    if files.count > 2 { ScrollView { rows }.frame(height: 150) } else { rows }
                }
                .padding(.leading, 8)
                .padding(.top, 6)
                .padding(.bottom, 2)
            }
        }

        private var sendButton: some View {
            Button { workspace.sendDraft(ref) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Palette.background)
                    .frame(width: 38, height: 38)
                    .background(Palette.text.opacity(canSend ? 1 : 0.35), in: .circle)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }

        private func button(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 18))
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
        let onPasteFiles: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeUIView(context: Context) -> MessageTextView {
            let view = MessageTextView()
            view.delegate = context.coordinator
            view.font = .preferredFont(forTextStyle: .body)
            view.adjustsFontForContentSizeCategory = true
            view.textColor = UIColor(Palette.text)
            view.backgroundColor = .clear
            view.keyboardAppearance = .dark
            view.textContainerInset = UIEdgeInsets(top: 11, left: 0, bottom: 11, right: 0)
            view.accessibilityIdentifier = "message"
            view.inputAccessoryView = KeyboardBar(router: router, field: view)
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return view
        }

        func updateUIView(_ view: MessageTextView, context: Context) {
            context.coordinator.onChange = { text = $0 }
            view.router = router
            view.onSend = onSend
            view.onPasteFiles = onPasteFiles
            view.placeholder.text = placeholder
            view.accessibilityLabel = placeholder
            if view.text != text { view.text = text }
            view.placeholder.isHidden = !text.isEmpty
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: MessageTextView, context: Context) -> CGSize? {
            guard let width = proposal.width, width.isFinite else { return nil }
            let line = uiView.font?.lineHeight ?? 20
            let limit = (line * 6 + 22).rounded(.up)
            let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            uiView.isScrollEnabled = height > limit
            return CGSize(width: width, height: min(max(height, 44), limit))
        }

        final class Coordinator: NSObject, UITextViewDelegate {
            var onChange: ((String) -> Void)?

            func textViewDidChange(_ view: UITextView) { onChange?(view.text) }
        }
    }

    private final class MessageTextView: UITextView {
        weak var router: InputRouter?
        var onSend: (() -> Void)?
        var onPasteFiles: (() -> Void)?
        let placeholder = UILabel()

        init() {
            super.init(frame: .zero, textContainer: nil)
            placeholder.font = .preferredFont(forTextStyle: .body)
            placeholder.adjustsFontForContentSizeCategory = true
            placeholder.textColor = UIColor(Palette.secondaryText)
            placeholder.isAccessibilityElement = false
            addSubview(placeholder)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            let x = textContainer.lineFragmentPadding
            let height = placeholder.intrinsicContentSize.height
            placeholder.frame = CGRect(x: x, y: textContainerInset.top, width: bounds.width - 2 * x, height: height)
        }

        /// Asking what is there, unlike reading it, needs no permission.
        private var hasFiles: Bool { !UIPasteboard.general.hasStrings && UIPasteboard.general.numberOfItems > 0 }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            action == #selector(paste(_:)) && hasFiles || super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if hasFiles { onPasteFiles?() } else { super.paste(sender) }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard let key = presses.first?.key, markedTextRange == nil else {
                return super.pressesBegan(presses, with: event)
            }
            switch key.appCommand {
            case .esc: router?.perform(.esc)
            case .selectTile(let number): router?.perform(.selectTile(number))
            case nil where key.charactersIgnoringModifiers == "\r" && key.modifierFlags.isDisjoint(with: [.control, .alternate, .command]):
                onSend?()
            default: super.pressesBegan(presses, with: event)
            }
        }
    }
#endif
