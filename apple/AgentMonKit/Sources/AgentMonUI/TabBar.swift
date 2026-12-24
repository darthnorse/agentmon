import AgentMonCore
import SwiftUI

/// The open sessions. A swipe goes to the next one, and the bar follows.
struct TabBar: View {
    let app: AppModel
    let workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        ScrollViewReader { bar in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(workspace.open, id: \.self) { Tab(app: app, workspace: workspace, ref: $0) }
                }
                .padding(.trailing, 10)
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(true)
            // Or it runs on under the Duo's camera.
            .clipped()
            .contentShape(.rect)
            .highPriorityGesture(
                DragGesture(minimumDistance: 20).onEnded { drag in
                    guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                    workspace.activateNeighbour(drag.translation.width < 0 ? 1 : -1)
                }
            )
            .onChange(of: workspace.active, initial: true) { _, active in
                withAnimation(reducesMotion ? nil : .snappy(duration: 0.2)) { bar.scrollTo(active, anchor: .center) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open sessions")
        .limitsTextSize()
    }
}

private struct Tab: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef
    @State private var source: FileSource?

    var body: some View {
        let state = app.state(of: ref)
        let name = app.name(of: ref)
        let isActive = workspace.active == ref
        Button { workspace.activate(ref) } label: {
            HStack(spacing: 7) {
                StatusDot(state: state, size: 8)
                Text(name).textSize(16, weight: isActive ? .semibold : .regular).lineLimit(1)
            }
            .foregroundStyle(isActive ? Palette.text : Palette.secondaryText)
            .padding(.horizontal, 13)
            .frame(height: 44)
            .background(isActive ? Palette.selected : .clear, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if workspace.terminal(for: ref) != nil {
                FileMenu { workspace.activate(ref); source = $0 } label: { Label("Send a file", systemImage: "paperclip") }
            }
            Button("Close tab", systemImage: "xmark") { workspace.close(ref) }
            if let row = app.fleet?.row(for: ref) { SessionActions(row: row) }
        }
        .accessibilityLabel(sessionLabel(name, state, host: app.host(of: ref)))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .picksFiles(from: $source) { workspace.attach($0, to: ref) }
        .id(ref)
    }
}
