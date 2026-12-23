import AgentMonCore
import SwiftUI

struct LoginView: View {
    let app: AppModel
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var form = FormState()

    var body: some View {
        FormPage(title: "AgentMon", form: form) {
            TextField("Hub address", text: $address, prompt: Text("agentmon.example"))
                .textContentType(.URL)
                .plainText()
                .accessibilityIdentifier("address")
            TextField("Username", text: $username)
                .textContentType(.username)
                .plainText()
                .accessibilityIdentifier("username")
            SecureField("Password", text: $password)
                .textContentType(.password)
                .accessibilityIdentifier("password")
        } action: {
            Button("Sign in", action: signIn)
                .disabled(!isComplete)
        }
        .onSubmit(signIn)
        .onAppear { address = app.settings.hubAddress }
    }

    private var isComplete: Bool { !address.isEmpty && !username.isEmpty && !password.isEmpty }

    private func signIn() {
        guard isComplete else { return }
        form.run { try await app.signIn(address: address, username: username, password: password) }
    }
}

struct ChangePasswordView: View {
    let app: AppModel
    @State private var current = ""
    @State private var new = ""
    @State private var form = FormState()

    var body: some View {
        FormPage(title: "Choose a new password", form: form) {
            SecureField("Current password", text: $current).textContentType(.password)
            SecureField("New password", text: $new).textContentType(.newPassword)
        } action: {
            Button("Change password") {
                form.run { try await app.changePassword(current: current, new: new) }
            }
            .disabled(current.isEmpty || new.isEmpty)
            Button("Sign out") { Task { await app.signOut() } }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
        }
    }
}
