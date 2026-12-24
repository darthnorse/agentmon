import Foundation
import Observation

/// What this device remembers between launches.
@MainActor @Observable public final class Settings {
    @ObservationIgnored private let defaults: UserDefaults
    /// The values live in `defaults`, which observation can't see into.
    private var changes = 0

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public nonisolated static let fontSizes = 9.0...24.0
    public nonisolated static let conversationFontSizes = 11.0...24.0
    public nonisolated static let columnLimits = 1...6

    public var fontSize: Double {
        get { value("fontSize") ?? 13 }
        set { set(newValue, "fontSize") }
    }
    public var conversationFontSize: Double {
        get { value("conversationFontSize") ?? 15 }
        set { set(newValue, "conversationFontSize") }
    }
    public var usesLightTerminal: Bool {
        get { value("usesLightTerminal") ?? false }
        set { set(newValue, "usesLightTerminal") }
    }
    public var maxColumns: Int {
        get { value("maxColumns") ?? 3 }
        set { set(newValue, "maxColumns") }
    }
    public var alertOnDone: Bool {
        get { value("alertOnDone") ?? false }
        set { set(newValue, "alertOnDone") }
    }
    public var blockedFirst: Bool {
        get { value("blockedFirst") ?? false }
        set { set(newValue, "blockedFirst") }
    }
    public var codeBlockButtons: Bool {
        get { value("codeBlockButtons") ?? true }
        set { set(newValue, "codeBlockButtons") }
    }
    /// Nil until the user has chosen.
    public var sidebarVisible: Bool? {
        get { value("sidebarVisible") }
        set { set(newValue, "sidebarVisible") }
    }
    public var hubAddress: String {
        get { value("hubAddress") ?? "" }
        set { set(newValue, "hubAddress") }
    }
    /// Claude, Codex or a terminal, as last created.
    public var lastKind: String? {
        get { value("lastKind") }
        set { set(newValue, "lastKind") }
    }
    /// The programs whose sessions start with the permissions set on the host.
    public var usesHostPermissions: [String] {
        get { value("usesHostPermissions") ?? [] }
        set { set(newValue, "usesHostPermissions") }
    }
    public var openPanes: [PaneRef] {
        get { panes("openPanes") }
        set { setPanes(newValue, "openPanes") }
    }
    /// Those of the open panes that were conversations when last listed.
    public var conversationPanes: [PaneRef] {
        get { panes("conversationPanes") }
        set { setPanes(newValue, "conversationPanes") }
    }

    private func panes(_ key: String) -> [PaneRef] {
        value(key).flatMap { try? JSONDecoder().decode([PaneRef].self, from: $0) } ?? []
    }

    private func setPanes(_ panes: [PaneRef], _ key: String) {
        set(try? JSONEncoder().encode(panes), key)
    }

    private func value<Value>(_ key: String) -> Value? {
        _ = changes
        return defaults.object(forKey: key) as? Value
    }

    private func set(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: key)
        changes += 1
    }
}
