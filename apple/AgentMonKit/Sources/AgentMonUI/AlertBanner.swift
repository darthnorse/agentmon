import AgentMonCore
import SwiftUI

extension View {
    func alerts(of app: AppModel) -> some View { modifier(Alerts(app: app)) }
}

private struct Alerts: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let alert = app.banner {
                    AlertBanner(alert: alert) { Task { await app.open(alert.key) } } onDismiss: { app.dismissBanner() }
                        .padding(.top, 8)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .id(alert.id)
                        .task {
                            try? await Task.sleep(for: .seconds(5))
                            if !Task.isCancelled { app.dismissBanner() }
                        }
                }
            }
            .animation(.snappy(duration: 0.25), value: app.banner)
            .sensoryFeedback(trigger: app.banner?.id) { $1 == nil ? nil : .warning }
            .onAppear {
                app.onNotification = { Notifications.shared.post($0) }
                Notifications.shared.onOpen = { key in Task { await app.open(key) } }
            }
    }
}

private struct AlertBanner: View {
    let alert: SessionAlert
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 1) {
                Text(alert.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(alert.host).font(.system(size: 14)).foregroundStyle(Palette.secondaryText).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .padding(.horizontal, 18)
            .foregroundStyle(Palette.text)
            .raised(in: .rect(cornerRadius: 20))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 440)
        .simultaneousGesture(
            DragGesture(minimumDistance: 10).onEnded { if $0.translation.height < 0 { onDismiss() } })
        .accessibilityHint("Opens the session")
        .accessibilityIdentifier("alert")
    }
}
