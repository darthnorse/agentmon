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
                .disabled(address.isEmpty || username.isEmpty || password.isEmpty)
        }
        .onSubmit(signIn)
        .onAppear { address = app.settings.hubAddress }
    }

    private func signIn() {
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
        }
    }
}

@MainActor @Observable private final class FormState {
    var error: String?
    var isBusy = false

    func run(_ work: @escaping () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        error = nil
        Task {
            do {
                try await work()
            } catch HubAddress.Problem.invalid {
                error = "That is not a hub address."
            } catch HubAddress.Problem.insecure {
                error = "The hub address must start with https."
            } catch {
                self.error = error.localizedDescription
            }
            isBusy = false
        }
    }
}

private struct FormPage<Fields: View, Action: View>: View {
    let title: String
    let form: FormState
    @ViewBuilder let fields: Fields
    @ViewBuilder let action: Action

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .padding(.bottom, 10)
                Group { fields }
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(Palette.raised, in: .rect(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.ring) }
                if let error = form.error {
                    Text(error).font(.callout).accessibilityIdentifier("error")
                }
                action
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(form.isBusy)
                    .padding(.top, 6)
            }
            .frame(maxWidth: 380)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .foregroundStyle(Palette.text)
        .background(Palette.background)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Palette.background)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(
                Palette.text.opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.8 : 1), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
    }
}
