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
        private var canSend: Bool { draft.message != nil && isConnected }

        /// Takes the room of one line whatever is in it, and grows over the terminal.
        /// Nothing but that room while a conversation is active.
        /// Taking room from the terminals would resize their sessions.
        var body: some View {
            let _ = textSize
            Color.clear
                .frame(height: MessageField.height(lines: 1) + 2 * Self.padding + 2 * Self.margin)
                .overlay(alignment: .bottom) {
                    if let session { box(session).fixedSize(horizontal: false, vertical: true) }
                }
        }

        private static let padding: CGFloat = 4
        private static let margin: CGFloat = 8

        private func box(_ session: TerminalSession) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                attachments
                HStack(alignment: .bottom, spacing: 2) {
                    AttachButton(onPick: attach)
                    MessageField(
                        text: text, placeholder: "Message \(app.name(of: ref))", router: router,
                        onSend: { workspace.sendDraft(ref) }, onPasteFiles: { Clipboard.read(onFiles: attach, onText: { _ in }) })
                    button("keyboard", "Type straight into the terminal") {
                        TerminalHost.host(for: session).focus()
                    }
                    sendButton
                }
                .limitsTextSize()
                if !draft.isEmpty, !isConnected {
                    Text("Not connected")
                        .font(.footnote)
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.leading, 16)
                        .padding(.bottom, 8)
                }
            }
            .padding(Self.padding)
            .raised(in: .rect(cornerRadius: 26))
            .onFileDrop(attach)
            .frame(maxWidth: 860)
            .padding(.horizontal, 10)
            .padding(.vertical, Self.margin)
        }

        private func attach(_ files: [IncomingFile]) { workspace.attach(files, to: ref, typed: false) }

        @ViewBuilder private var attachments: some View {
            let files = draft.attachments
            if !files.isEmpty {
                let rows = VStack(spacing: 6) {
                    ForEach(files) { file in
                        AttachmentRow(file: file, host: app.host(of: ref)) { workspace.remove(file, from: ref) }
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
                    .textSize(18, weight: .semibold)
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
        let onPasteFiles: () -> Void

        private static let inset: CGFloat = 11
        private static var font: UIFont { .preferredFont(forTextStyle: .body) }
        static func height(lines: CGFloat) -> CGFloat { max(44, (font.lineHeight * lines + 2 * inset).rounded(.up)) }

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeUIView(context: Context) -> MessageTextView {
            let view = MessageTextView()
            view.delegate = context.coordinator
            view.font = Self.font
            view.adjustsFontForContentSizeCategory = true
            view.textColor = UIColor(Palette.text)
            view.backgroundColor = .clear
            view.keyboardAppearance = .dark
            view.textContainerInset = UIEdgeInsets(top: Self.inset, left: 0, bottom: Self.inset, right: 0)
            view.accessibilityIdentifier = "message"
            view.keyRow = KeyboardBar(router: router, field: view)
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
            let limit = Self.height(lines: 6)
            let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            uiView.isScrollEnabled = height > limit
            return CGSize(width: width, height: min(max(height, Self.height(lines: 1)), limit))
        }

        final class Coordinator: NSObject, UITextViewDelegate {
            var onChange: ((String) -> Void)?

            func textViewDidChange(_ view: UITextView) { onChange?(view.text) }
        }
    }

    private final class MessageTextView: UITextView, KeyRowField {
        var keyRow: KeyboardBar?
        weak var router: InputRouter?
        var onSend: (() -> Void)?
        var onPasteFiles: (() -> Void)?
        let placeholder = UILabel()

        init() {
            super.init(frame: .zero, textContainer: nil)
            // The system's own shortcuts, which a hardware keyboard would bring up here.
            inputAssistantItem.leadingBarButtonGroups = []
            inputAssistantItem.trailingBarButtonGroups = []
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
            let isPlain = key.modifierFlags.isDisjoint(with: [.control, .alternate, .command])
            switch key.appCommand {
            case .esc: router?.perform(.esc)
            case .selectTile(let number): router?.perform(.selectTile(number))
            case nil where key.keyCode == .keyboardEscape: router?.perform(.esc)
            case nil where key.keyCode == .keyboardTab && isPlain:
                router?.terminal?.press(key.modifierFlags.contains(.shift) ? .shiftTab : .tab)
            case nil where key.charactersIgnoringModifiers == "\r" && isPlain:
                onSend?()
            default: super.pressesBegan(presses, with: event)
            }
        }
    }
#endif
