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
            Section { NavigationLink("Licences") { LicencesPage(text: notices) } }
        }
        .formStyle(.grouped)
        .preferredColorScheme(.dark)
    }
}

private let notices: String = {
    guard let file = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
        let text = try? String(contentsOf: file, encoding: .utf8)
    else { return "The licences are missing from this copy of the app." }
    return text
}()

struct LicencesPage: View {
    let text: String
    /// `SelectableText` needs one, and the Mac's settings window has none.
    @State private var links = InputRouter()

    var body: some View {
        ScrollView {
            SelectableText(text: TextLook(size: 13).plain(text), fills: true)
                .padding(16)
        }
        .navigationTitle("Licences")
        .preferredColorScheme(.dark)
        .environment(links)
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
