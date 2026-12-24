import AgentMonCore
import SwiftUI

struct SettingsForm: View {
    let app: AppModel

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section("Terminal") {
                Stepper(
                    "Text size: \(Int(settings.fontSize)) points", value: $settings.fontSize, in: AgentMonCore.Settings.fontSizes)
                Toggle("Light background", isOn: $settings.usesLightTerminal)
                Toggle("Copy buttons on Claude’s code blocks", isOn: $settings.codeBlockButtons)
            }
            Section("Conversations") {
                Stepper(
                    "Text size: \(Int(settings.conversationFontSize)) points", value: $settings.conversationFontSize,
                    in: AgentMonCore.Settings.conversationFontSizes)
            }
            Section("Sessions") {
                Stepper(
                    "Grid columns: up to \(settings.maxColumns)", value: $settings.maxColumns,
                    in: AgentMonCore.Settings.columnLimits)
                Toggle("Sort the sidebar by who needs you", isOn: $settings.blockedFirst)
                Toggle("Alert when a session is done", isOn: $settings.alertOnDone)
            }
            Section("Hub") {
                LabeledContent("Address", value: settings.hubAddress)
                if app.phase == .ready {
                    Button("Sign out", role: .destructive) { Task { await app.signOut() } }
                }
            }
        }
        .formStyle(.grouped)
        .preferredColorScheme(.dark)
    }
}

/// The settings with a title and a way out, for where they are a sheet.
struct SettingsSheet: View {
    let app: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SettingsForm(app: app)
                .navigationTitle("Settings")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}
