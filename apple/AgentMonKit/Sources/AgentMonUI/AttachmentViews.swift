import AgentMonCore
import SwiftUI

extension Attachment.State {
    func text(host: String) -> String {
        switch self {
        case .preparing: "Preparing…"
        case .uploading(let part): "Sending \(Int(part * 100))%"
        case .uploaded: "On \(host), ready to send"
        case .failed(let reason): reason
        }
    }

    var isFailed: Bool { if case .failed = self { true } else { false } }
}

/// The files that go with the message being written.
struct AttachmentList: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

    var body: some View {
        let files = workspace.drafts[ref]?.attachments ?? []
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
}

/// A file that goes with the message being written.
private struct AttachmentRow: View {
    let file: Attachment
    let host: String
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            thumbnail
                .frame(width: 54, height: 54)
                .background(Palette.selected)
                .clipShape(.rect(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).textSize(15, weight: .medium).lineLimit(1).truncationMode(.middle)
                Text(file.state.text(host: host))
                    .textSize(13)
                    .foregroundStyle(Palette.secondaryText)
                    .monospacedDigit()
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            FileButtons(file: file, onRemove: onRemove)
        }
    }

    @ViewBuilder private var thumbnail: some View {
        if let image = file.thumbnail {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            Image(systemName: "doc").textSize(20).foregroundStyle(Palette.secondaryText)
        }
    }
}

/// A file whose path will be typed into the terminal it is shown over.
struct TypedFile: View {
    let file: Attachment
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(file.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Text(file.state.text(host: "")).foregroundStyle(Palette.secondaryText).monospacedDigit().lineLimit(2)
            FileButtons(file: file, onRemove: onRemove)
        }
        .font(.subheadline)
        .foregroundStyle(Palette.text)
        .padding(.leading, 14)
        .raised(in: .rect(cornerRadius: 20))
    }
}

private struct FileButtons: View {
    let file: Attachment
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            if file.state.isFailed { button("arrow.clockwise", "Retry \(file.name)") { file.retry() } }
            button("xmark", "Remove \(file.name)", onRemove)
        }
    }

    private func button(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .textSize(14, weight: .medium)
                .foregroundStyle(Palette.secondaryText)
                .frame(width: controlLength, height: controlLength)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}
