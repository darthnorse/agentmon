import SwiftUI

extension View {
    /// The system's bar. On a Mac our own stands above the content, as the system has none there.
    /// - Parameter title: Large, and on the line of the buttons.
    func topBar<Middle: View>(
        _ title: String = "", @ViewBuilder leading: () -> some View = { EmptyView() },
        @ViewBuilder middle: () -> Middle = { EmptyView() }, @ViewBuilder actions: () -> some View
    ) -> some View {
        let leading = leading(), middle = middle(), actions = actions()
        #if os(macOS)
            return VStack(spacing: 0) {
                HStack(spacing: 6) {
                    leading
                    if !title.isEmpty {
                        Text(title).textSize(32, weight: .bold, design: .rounded).lineLimit(1).minimumScaleFactor(0.5)
                        Spacer()
                    }
                    middle
                    actions
                }
                .padding(.horizontal, title.isEmpty ? 10 : 18)
                .padding(.vertical, 7)
                .background(Palette.background)
                .zIndex(1)
                self
            }
        #else
            return NavigationStack {
                navigationTitle(title)
                    // Without a title the system would still keep a line for a large one.
                    .toolbarTitleDisplayMode(title.isEmpty ? .inline : .inlineLarge)
                    .toolbar {
                        ToolbarItemGroup(placement: .cancellationAction) { leading }
                        // An empty one would take the title's place.
                        if Middle.self != EmptyView.self { ToolbarItem(placement: .principal) { middle } }
                        ToolbarItemGroup(placement: .primaryAction) { actions }
                    }
            }
        #endif
    }

    /// A Mac's title bar is empty and has room for what is at the top of a window.
    func reachesIntoTitleBar() -> some View {
        #if os(macOS)
            ignoresSafeArea(.container, edges: .top)
        #else
            self
        #endif
    }

    /// For a button with a title and an icon, of which a bar shows the icon.
    func barButtonStyle() -> some View {
        #if os(macOS)
            labelStyle(.iconOnly).buttonStyle(RoundButtonStyle())
        #else
            self
        #endif
    }

    /// For one whose label has its own look on a Mac.
    func plainInOurBar() -> some View {
        #if os(macOS)
            buttonStyle(.plain)
        #else
            self
        #endif
    }
}

struct BarMenu<Items: View>: View {
    let title, symbol: String
    @ViewBuilder let items: Items

    var body: some View {
        Menu {
            items
        } label: {
            #if os(macOS)
                Image(systemName: symbol).frame(width: controlLength, height: controlLength).raised(in: .circle)
            #else
                Label(title, systemImage: symbol)
            #endif
        }
        .menuIndicator(.hidden)
        .plainInOurBar()
        .accessibilityLabel(title)
    }
}

/// Leads to a session that needs an answer.
struct JumpLabel: View {
    let name: String

    var body: some View {
        #if os(macOS)
            HStack(spacing: 8) {
                StatusDot(state: .blocked, size: 8)
                Text(name).textSize(15).lineLimit(1)
            }
            .padding(.horizontal, 15)
            .frame(height: controlLength)
            .raised(in: .capsule)
            .contentShape(.capsule)
        #else
            StatusDot(state: .blocked, size: 12)
        #endif
    }
}
