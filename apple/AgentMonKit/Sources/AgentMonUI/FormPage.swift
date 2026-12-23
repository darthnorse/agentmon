import SwiftUI

@MainActor @Observable final class FormState {
    var error: String?
    var isBusy = false

    func run(_ work: @escaping () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true
        error = nil
        Task {
            do {
                try await work()
            } catch {
                self.error = error.localizedDescription
            }
            isBusy = false
        }
    }
}

struct FormPage<Fields: View, Action: View>: View {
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
                    .raised(in: .rect(cornerRadius: 14))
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
