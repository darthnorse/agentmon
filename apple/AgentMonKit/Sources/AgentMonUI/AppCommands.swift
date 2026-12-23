import AgentMonCore
import SwiftUI

/// What the menus can do in one window.
@MainActor struct AppCommands {
    let app: AppModel
    let router: InputRouter
    let manager: SessionManager
    /// Nil where there is no room for one.
    var sidebar: Binding<Bool>?

    private var workspace: Workspace? { app.workspace }

    func isEnabled(_ command: AppCommand) -> Bool {
        let hasActive = workspace?.active != nil
        let isWide = workspace?.presentation == .wide
        return switch command {
        case .esc, .newline, .copy, .paste, .closeTile: hasActive
        case .newSession: workspace != nil
        case .nextWaiting: workspace?.nextBlocked != nil
        case .selectTile(let number): number <= workspace?.open.count ?? 0
        case .toggleSidebar: sidebar != nil
        case .showGrid: isWide
        case .focus, .maximize: isWide && hasActive
        case .biggerText: app.settings.fontSize < Settings.fontSizes.upperBound
        case .smallerText: app.settings.fontSize > Settings.fontSizes.lowerBound
        }
    }

    func perform(_ command: AppCommand) {
        switch command {
        case .esc, .newline, .copy, .paste: router.perform(command)
        case .newSession: manager.editing = .new
        case .closeTile: workspace?.active.map { workspace?.close($0) }
        case .nextWaiting: workspace?.nextBlocked.map { workspace?.openSession($0.ref) }
        case .selectTile(let number): workspace?.selectTile(number)
        case .toggleSidebar: sidebar?.wrappedValue.toggle()
        case .showGrid: workspace?.showGrid()
        case .focus: workspace?.active.map { workspace?.show($0, as: .focus) }
        case .maximize: workspace?.active.map { workspace?.show($0, as: .maximized) }
        case .biggerText: resizeText(by: 1)
        case .smallerText: resizeText(by: -1)
        }
    }

    /// Open sessions go by their names.
    func title(of shortcut: Shortcut) -> String {
        guard case .selectTile(let number) = shortcut.command, let workspace, number <= workspace.open.count
        else { return shortcut.title }
        return app.name(of: workspace.open[number - 1])
    }

    private func resizeText(by points: Double) {
        let sizes = Settings.fontSizes
        app.settings.fontSize = min(max(app.settings.fontSize + points, sizes.lowerBound), sizes.upperBound)
    }
}

extension FocusedValues {
    @Entry var appCommands: AppCommands?
    @Entry var sidebar: Binding<Bool>?
}
