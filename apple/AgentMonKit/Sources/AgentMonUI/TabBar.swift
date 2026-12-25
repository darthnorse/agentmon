import AgentMonCore
import SwiftUI

/// The open sessions. A swipe goes to the next one, and the bar follows.
struct TabBar: View {
    let app: AppModel
    let workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var width = CGFloat.infinity

    var body: some View {
        ScrollViewReader { bar in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(workspace.open, id: \.self) { ref in
                        AtMost(width: width) { Tab(app: app, workspace: workspace, ref: ref) }.id(ref)
                    }
                }
                .padding(.trailing, 10)
            }
            .scrollIndicators(.hidden)
            .scrollDisabled(true)
            // Or it runs on under the Duo's camera.
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $1 }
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

/// A long name is shortened, as centred in the bar it would lose its status and its end.
private struct AtMost: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews[0].sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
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
