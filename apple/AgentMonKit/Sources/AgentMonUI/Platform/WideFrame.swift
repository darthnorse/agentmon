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
                        .frame(width: sidebarWidth)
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
                ArrangementMenu(workspace: workspace)
                if fleet.isOffline {
                    Label("Offline", systemImage: "wifi.slash").font(.callout).foregroundStyle(Palette.secondaryText)
                }
                Spacer(minLength: 0)
                if let active = workspace.active {
                    WindowTitle(app: app, workspace: workspace, ref: active)
                    Spacer(minLength: 0)
                }
                PlanUsage(workspace: workspace)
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

    /// The name of the active session, and what can be done with it.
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
            .plainInOurBar()
            .menuIndicator(.hidden)
            .accessibilityLabel(sessionLabel(app.name(of: ref), app.state(of: ref), host: app.host(of: ref)))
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
                        .frame(width: sidebarWidth)
                        .transition(.move(edge: .leading))
                }
                NavigationSplitView(columnVisibility: columns) {
                    SidebarView(app: app, fleet: fleet, workspace: workspace) { isOverWindows = false }
                        .navigationSplitViewColumnWidth(sidebarWidth)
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
                        SessionMenu(app: app, workspace: workspace, ref: active, closing: "Close")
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
                        PlanUsage(workspace: workspace)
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
#endif
