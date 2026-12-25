import AgentMonCore
import SwiftUI

#if os(macOS)
    /// Around the windows: the sidebar beside them, and our own bar in the window's title bar.
    struct WideFrame<Windows: View>: View {
        let app: AppModel
        let fleet: Fleet
        let workspace: Workspace
        let size: CGSize
        @ViewBuilder let windows: Windows

        var body: some View {
            HStack(spacing: 0) {
                if isSidebarVisible {
                    SidebarView(app: app, fleet: fleet, workspace: workspace)
                        .frame(width: 236)
                        .transition(.move(edge: .leading))
                }
                VStack(spacing: 0) {
                    bar.zIndex(1)
                    windows
                }
            }
            .ignoresSafeArea(.container, edges: .top)
            .focusedSceneValue(\.sidebar, Binding { isSidebarVisible } set: { app.settings.sidebarVisible = $0 })
            .animates(.snappy(duration: 0.2), value: isSidebarVisible)
        }

        private var isSidebarVisible: Bool { app.settings.sidebarVisible ?? (size.width >= 700) }

        private var bar: some View {
            HStack(spacing: 10) {
                Button { app.settings.sidebarVisible = !isSidebarVisible } label: { Image(systemName: "sidebar.left") }
                    .accessibilityLabel(isSidebarVisible ? "Hide the sidebar" : "Show the sidebar")
                ArrangementSwitch(workspace: workspace)
                if fleet.isOffline {
                    Label("Offline", systemImage: "wifi.slash").font(.callout).foregroundStyle(Palette.secondaryText)
                }
                Spacer(minLength: 0)
                if workspace.showsOneWindow, let active = workspace.active {
                    WindowTitle(app: app, workspace: workspace, ref: active)
                    Spacer(minLength: 0)
                }
                JumpButton(workspace: workspace)
                NewSessionButton()
                AppMenu(app: app)
            }
            .buttonStyle(RoundButtonStyle())
            .padding(.horizontal, 12)
            .padding(.leading, isSidebarVisible ? 0 : trafficLightsWidth)
            .frame(height: max(titleBarHeight, controlLength + 18))
            .background(Palette.background)
        }
    }

    /// The name of the only window in view, which has no header, and what can be done with it.
    private struct WindowTitle: View {
        let app: AppModel
        let workspace: Workspace
        let ref: PaneRef

        var body: some View {
            Menu {
                SessionMenu(app: app, workspace: workspace, ref: ref, closing: "Close")
            } label: {
                HStack(spacing: 6) {
                    Text(app.name(of: ref)).textSize(15, weight: .semibold).lineLimit(1)
                    Image(systemName: "chevron.down").textSize(10, weight: .semibold).foregroundStyle(Palette.secondaryText)
                }
                .frame(height: controlLength)
                .contentShape(.rect)
            }
            .barMenuStyle()
            .menuIndicator(.hidden)
            .accessibilityLabel(sessionLabel(app.name(of: ref), app.state(of: ref), host: app.host(of: ref)))
        }
    }

    private struct ArrangementSwitch: View {
        let workspace: Workspace

        var body: some View {
            HStack(spacing: 0) {
                option("Grid", isOn: workspace.arrangement == .grid) { workspace.showGrid() }
                option("Focus", isOn: workspace.arrangement == .focus) {
                    if let active = workspace.active { workspace.show(active, as: .focus) }
                }
            }
            .padding(4)
            .raised(in: .capsule)
        }

        private func option(_ title: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(title)
                    .textSize(15, weight: .semibold)
                    .foregroundStyle(isOn ? Palette.text : Palette.secondaryText)
                    .padding(.horizontal, 18)
                    .frame(height: controlLength - 8)
                    .background(isOn ? Palette.selected : .clear, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    /// Goes to the session that has waited longest for an answer.
    private struct JumpButton: View {
        let workspace: Workspace

        var body: some View {
            if let row = workspace.longestBlocked {
                Button { workspace.openSession(row.ref) } label: {
                    HStack(spacing: 8) {
                        StatusDot(state: .blocked, size: 8)
                        Text(row.session.name).textSize(15).lineLimit(1)
                    }
                    .padding(.horizontal, 15)
                    .frame(height: controlLength)
                    .raised(in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Go to \(row.session.name), needs you")
            }
        }
    }
#else
    import UIKit

    /// Around the windows: the system's bar, and the sidebar. That lies over the windows, which
    /// keep their size, except on an iPad on its side.
    struct WideFrame<Windows: View>: View {
        let app: AppModel
        let fleet: Fleet
        let workspace: Workspace
        let size: CGSize
        @ViewBuilder let windows: Windows
        @State private var isOverWindows = false

        var body: some View {
            HStack(spacing: 0) {
                // Not a column of the split view: that has another style for one beside the
                // windows, and a change of style builds every window anew.
                if isBeside, sidebar.wrappedValue {
                    SidebarView(app: app, fleet: fleet, workspace: workspace)
                        .frame(width: 280)
                        .transition(.move(edge: .leading))
                }
                NavigationSplitView(columnVisibility: columns) {
                    SidebarView(app: app, fleet: fleet, workspace: workspace) { isOverWindows = false }
                        .navigationSplitViewColumnWidth(280)
                        .toolbar(removing: isBeside ? .sidebarToggle : nil)
                } detail: {
                    detail
                }
                .navigationSplitViewStyle(.prominentDetail)
            }
            .animates(.snappy(duration: 0.2), value: isBeside && sidebar.wrappedValue)
            .focusedSceneValue(\.sidebar, sidebar)
            .onChange(of: isBeside) { isOverWindows = false }
        }

        private var detail: some View {
            windows
                .background(Palette.background)
                .navigationTitle(workspace.active.map(app.name) ?? "")
                .toolbarTitleDisplayMode(.inline)
                .toolbarTitleMenu {
                    if let active = workspace.active {
                        SessionMenu(
                            app: app, workspace: workspace, ref: active,
                            closing: workspace.showsOneWindow ? "Close" : nil)
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        if isBeside {
                            Button(sidebar.wrappedValue ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.leading") {
                                sidebar.wrappedValue.toggle()
                            }
                        }
                        ArrangementMenu(workspace: workspace)
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if fleet.isOffline { Image(systemName: "wifi.slash").accessibilityLabel("Offline") }
                        JumpButton(workspace: workspace)
                        NewSessionButton()
                        AppMenu(app: app)
                    }
                }
        }

        private var isBeside: Bool { UIDevice.current.userInterfaceIdiom == .pad && size.width > size.height }

        private var sidebar: Binding<Bool> {
            Binding {
                isBeside ? app.settings.sidebarVisible ?? true : isOverWindows
            } set: {
                if isBeside { app.settings.sidebarVisible = $0 } else { isOverWindows = $0 }
            }
        }

        private var columns: Binding<NavigationSplitViewVisibility> {
            Binding { isOverWindows ? .all : .detailOnly } set: { isOverWindows = $0 != .detailOnly && !isBeside }
        }
    }

    /// One button, as an upright Duo has no room for two beside the title.
    private struct ArrangementMenu: View {
        let workspace: Workspace

        var body: some View {
            Menu {
                Picker("Layout", selection: arrangement) {
                    Label("Grid", systemImage: "square.grid.2x2").tag(Arrangement.grid)
                    Label("Focus", systemImage: "rectangle.righthalf.inset.filled").tag(Arrangement.focus)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Label("Layout", systemImage: workspace.arrangement == .focus ? "rectangle.righthalf.inset.filled" : "square.grid.2x2")
            }
        }

        private var arrangement: Binding<Arrangement> {
            Binding { workspace.arrangement } set: {
                if $0 == .grid { workspace.showGrid() } else if let active = workspace.active { workspace.show(active, as: $0) }
            }
        }
    }

    /// Goes to the session that has waited longest for an answer.
    private struct JumpButton: View {
        let workspace: Workspace

        var body: some View {
            if let row = workspace.longestBlocked, row.ref != workspace.active {
                Button { workspace.openSession(row.ref) } label: { StatusDot(state: .blocked, size: 12) }
                    .accessibilityLabel("Go to \(row.session.name), needs you")
            }
        }
    }
#endif
