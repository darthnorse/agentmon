import AgentMonCore
import SwiftUI

/// The largest grid that fits, or nil when there is no room for a usable one,
/// as before the first layout.
func fittingGrid(in space: CGSize, cell: CGSize) -> GridSize? {
    guard cell.width > 0, cell.height > 0 else { return nil }
    let grid = GridSize(cols: Int(space.width / cell.width), rows: Int(space.height / cell.height))
    return grid.cols >= 20 && grid.rows >= 5 ? grid : nil
}

func terminalScale(content: CGSize, viewWidth: CGFloat) -> CGFloat {
    guard content.width > 0, viewWidth > 0 else { return 1 }
    return min(1, viewWidth / content.width)
}

/// One session's terminal with its condition and the button that borrows its size.
struct TerminalPane: View {
    static let margin = CGSize(width: 8, height: 6)
    private static let fitPadding: CGFloat = 8

    let workspace: Workspace
    let session: TerminalSession
    let settings: AgentMonCore.Settings
    var isPreview = false
    var progress: String?
    var onClose: (() -> Void)?
    @Environment(InputRouter.self) private var router

    private var ref: PaneRef { session.ref }
    private var theme: TerminalTheme { settings.usesLightTerminal ? .light : .dark }

    var body: some View {
        TerminalContainerView(
            session: session, shownSize: session.shownSize, fontSize: settings.fontSize,
            theme: theme, router: router,
            copiesCode: !isPreview && workspace.copiesCode(in: ref))
            .overlay { CodeBlockButtons(host: TerminalHost.host(for: session), topMargin: session.offersFit ? PillButtonStyle.minHeight + 2 * Self.fitPadding : 0) }
            .padding(.horizontal, Self.margin.width)
            .padding(.vertical, Self.margin.height)
            .background(theme.background.color)
            .overlay { PaneCondition(phase: session.phase, progress: progress, onClose: onClose) }
            .overlay(alignment: .bottom) {
                VStack(spacing: 6) {
                    ForEach(workspace.typedFiles[ref] ?? []) { file in
                        TypedFile(file: file) { workspace.remove(file, from: ref) }
                    }
                }
                .padding(8)
            }
            .onFileDrop { workspace.attach($0, to: ref) }
            .overlay(alignment: .topTrailing) {
                if session.offersFit {
                    Button("Fit to this \(deviceName)") { session.fit() }
                        .buttonStyle(PillButtonStyle())
                        .padding(Self.fitPadding)
                }
            }
    }
}

/// What stands over a session that is not connected, or is being switched.
struct PaneCondition: View {
    let phase: TerminalSession.Phase
    var progress: String?
    let onClose: (() -> Void)?

    var body: some View {
        if let progress { Condition(progress, delay: .milliseconds(400)) } else { condition }
    }

    @ViewBuilder private var condition: some View {
        switch phase {
        case .live: EmptyView()
        case .connecting: Condition("Connecting…", delay: .milliseconds(400))
        case .reconnecting: Condition("Reconnecting…", delay: .milliseconds(400))
        case .tooMany: Condition("Too many open terminals")
        case .ended:
            VStack(spacing: 12) {
                Condition("Session ended")
                if let onClose {
                    Button("Close", action: onClose).buttonStyle(PillButtonStyle())
                }
            }
        }
    }
}

/// Waits before appearing, so the quick reconnect that hands a size over doesn't flash.
private struct Condition: View {
    let text: String
    let delay: Duration
    @State private var isShown = false

    init(_ text: String, delay: Duration = .zero) {
        self.text = text
        self.delay = delay
    }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Palette.raised, in: .capsule)
            .opacity(isShown ? 1 : 0)
            .task {
                try? await Task.sleep(for: delay)
                isShown = !Task.isCancelled
            }
    }
}

struct PillButtonStyle: ButtonStyle {
    static let minHeight: CGFloat = 32

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .frame(minHeight: Self.minHeight)
            .raised(in: .capsule, fill: configuration.isPressed ? Palette.selected : Palette.raised)
            .contentShape(.capsule)
    }
}
