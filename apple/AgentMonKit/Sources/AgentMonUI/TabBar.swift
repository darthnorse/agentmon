import AgentMonCore
import SwiftUI

/// The open sessions. A swipe goes to the next one, and the bar follows.
struct TabBar: View {
    let app: AppModel
    let workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        TabStrip(active: workspace.active.flatMap(workspace.open.firstIndex)) {
            ForEach(workspace.open, id: \.self) { Tab(app: app, workspace: workspace, ref: $0) }
        }
        // Or it runs on under the Duo's camera.
        .clipped()
        .contentShape(.rect)
        .highPriorityGesture(
            DragGesture(minimumDistance: 20).onEnded { drag in
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                workspace.activateNeighbour(drag.translation.width < 0 ? 1 : -1)
            }
        )
        .animation(reducesMotion ? nil : .snappy(duration: 0.2), value: workspace.active)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open sessions")
        .limitsTextSize()
    }
}

/// How much of the tabs is to the left of the bar, with the active one in the middle if there
/// are enough on both sides.
func hiddenTabs(_ widths: [CGFloat], active: Int?, in width: CGFloat) -> CGFloat {
    guard let active else { return 0 }
    let middle = widths[..<active].reduce(0, +) + widths[active] / 2
    return min(max(0, middle - width / 2), max(0, widths.reduce(0, +) - width))
}

/// Puts the active tab as near to the middle as the others allow, and shortens a name that is
/// longer than the bar. Not a `ScrollView`: in the system's bar that can't be told to scroll.
private struct TabStrip: Layout {
    let active: Int?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(
            width: proposal.width ?? sizes.map(\.width).reduce(0, +), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = subviews.map { min($0.sizeThatFits(.unspecified).width, bounds.width) }
        var left = bounds.minX - hiddenTabs(widths, active: active, in: bounds.width)
        for (tab, width) in zip(subviews, widths) {
            tab.place(
                at: CGPoint(x: left, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            left += width
        }
    }
}

private struct Tab: View {
    let app: AppModel
    let workspace: Workspace
    let ref: PaneRef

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
        .contextMenu { SessionMenu(app: app, workspace: workspace, ref: ref, closing: "Close tab") }
        .accessibilityLabel(sessionLabel(name, state, host: app.host(of: ref)))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
