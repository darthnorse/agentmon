#if os(iOS)
    import SwiftUI
    import Testing
    import TestSupport
    import UIKit

    @testable import AgentMonCore
    @testable import AgentMonUI

    /// On an iPad, whose sidebar is beside the windows only while it lies on its side.
    @MainActor
    @Suite(.serialized, .enabled(if: UIDevice.current.userInterfaceIdiom == .pad)) final class WideFrameTests {
        private let app = AppModel(settings: newSettings())
        private let panes: OpenPanes
        private var workspace: Workspace { panes.workspace }
        private let window = UIWindow(frame: .zero)
        private let talk = PaneRef(serverID: "s1", target: "default", paneID: "%1")
        private let shell = PaneRef(serverID: "s1", target: "default", paneID: "%2")
        private let onItsSide = CGSize(width: 1133, height: 744)
        private let upright = CGSize(width: 744, height: 1133)

        init() throws {
            app.settings.sidebarVisible = true
            panes = try OpenPanes(conversations: [talk], terminals: [shell], settings: app.settings)
            let app = app, panes = panes
            window.rootViewController = UIHostingController(
                rootView: GeometryReader { space in
                    WideLayout(app: app, fleet: panes.fleet, workspace: panes.workspace, size: space.size)
                }
                .environment(InputRouter()).environment(SessionManager()))
        }

        deinit { MainActor.assumeIsolated { window.isHidden = true } }

        private func show(_ size: CGSize) {
            window.frame.size = size
            window.isHidden = false
            window.layoutIfNeeded()
        }

        private var split: UISplitViewController? {
            func find(_ controller: UIViewController) -> UISplitViewController? {
                controller as? UISplitViewController ?? controller.children.lazy.compactMap(find).first
            }
            return window.rootViewController.flatMap(find)
        }

        private func all<Kind: UIView>(_ kind: Kind.Type, in view: UIView) -> [Kind] {
            [view as? Kind].compactMap(\.self) + view.subviews.flatMap { all(kind, in: $0) }
        }

        private var terminal: UIView? {
            workspace.terminal(for: shell).flatMap { TerminalHost.host(for: $0).view.container }
        }

        @Test func turningItKeepsTheWindowsAndTheSetting() async throws {
            func isWide(_ width: CGFloat) -> Bool { split.map { abs($0.view.frame.width - width) < 1 } ?? false }
            show(onItsSide)
            try await eventually { isWide(self.onItsSide.width - sidebarWidth) }
            panes.conversations[talk]?.say(
                conversationState(), items: (0..<60).map { Item(id: "m\($0)", kind: .text, text: "Message \($0).") })
            try await eventually { !self.all(SelectableTextView.self, in: self.window).isEmpty }
            let text = try #require(all(SelectableTextView.self, in: window).last)
            let terminal = try #require(terminal)
            for _ in 0..<2 {
                show(upright)
                try await eventually { isWide(self.upright.width) }
                #expect(split?.displayMode == .secondaryOnly, "it starts closed")
                #expect(app.settings.sidebarVisible == true)
                #expect(text.window != nil && self.terminal === terminal, "the windows were not built anew")
                show(onItsSide)
                try await eventually { isWide(self.onItsSide.width - sidebarWidth) }
                #expect(text.window != nil && self.terminal === terminal)
            }
            app.settings.sidebarVisible = false
            try await eventually { isWide(self.onItsSide.width) }
            #expect(text.window != nil)
            #expect(panes.terminals[shell]?.log.filter { ["close", "reconnect"].contains($0) } == [])
        }

        @Test func overTheWindowsItLeavesTheirSize() async throws {
            show(upright)
            try await eventually { self.split?.displayMode == .secondaryOnly && (self.terminal?.frame.width ?? 0) > 200 }
            let size = try #require(terminal).frame.size
            split?.show(.primary)
            try await eventually { self.split?.displayMode == .oneOverSecondary }
            window.layoutIfNeeded()
            #expect(terminal?.frame.size == size)
            #expect(app.settings.sidebarVisible == true, "that is about the one beside them")
        }

        /// The items at the end of the bar.
        private var items: [UIBarButtonItem] {
            func bars(_ controller: UIViewController) -> [UINavigationController] {
                [controller as? UINavigationController].compactMap(\.self) + controller.children.flatMap(bars)
            }
            return window.rootViewController.map(bars)?.compactMap(\.topViewController)
                .flatMap(\.navigationItem.trailingItemGroups).flatMap(\.barButtonItems) ?? []
        }

        @Test func theBarSaysThatItIsOffline() async throws {
            show(upright)
            try await eventually { !self.items.isEmpty }
            let online = items.count
            await panes.fleet.refresh()
            #expect(panes.fleet.isOffline)
            try await eventually { self.items.count == online + 1 }
        }
    }
#endif
