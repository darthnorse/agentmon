import SwiftUI

/// On a Mac our own buttons stand in the content, as the system has no bar there.
#if os(macOS)
    let hasSystemBar = false
#else
    let hasSystemBar = true
#endif

extension View {
    /// With these in the system's bar, or as it is on a Mac.
    /// - Parameter title: Large, and on the line of the buttons.
    func systemBar(_ title: String = "", @ToolbarContentBuilder _ items: () -> some ToolbarContent) -> some View {
        #if os(macOS)
            self
        #else
            NavigationStack {
                navigationTitle(title)
                    // Without a title the system would still keep a line for a large one.
                    .toolbarTitleDisplayMode(title.isEmpty ? .inline : .inlineLarge)
                    .toolbar(content: items)
            }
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

    func barMenuStyle() -> some View {
        #if os(macOS)
            buttonStyle(.plain)
        #else
            self
        #endif
    }
}

struct BarMenuIcon: View {
    let symbol: String

    var body: some View {
        #if os(macOS)
            Image(systemName: symbol).frame(width: controlLength, height: controlLength).raised(in: .circle)
        #else
            Image(systemName: symbol)
        #endif
    }
}
