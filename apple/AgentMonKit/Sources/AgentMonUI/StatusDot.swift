import AgentMonCore
import SwiftUI

extension SessionState {
    var name: String {
        switch self {
        case .blocked: "Needs you"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        case .unknown: "Unknown"
        }
    }

    var color: Color {
        switch self {
        case .blocked: Palette.blocked
        case .working: Palette.working
        case .done: Palette.done
        case .idle, .unknown: Palette.idle
        }
    }
}

/// What VoiceOver calls a session, wherever it is shown.
func sessionLabel(_ name: String, _ state: SessionState, host: String) -> String { "\(name), \(state.name), \(host)" }

func statusText(_ state: SessionState, since: Date?, now: Date) -> String {
    guard let since else { return state.name }
    switch state {
    case .blocked, .working:
        let minutes = Int(now.timeIntervalSince(since) / 60)
        return switch minutes {
        case ..<1: state.name
        case ..<60: "\(state.name) \(minutes) min"
        default: "\(state.name) \(minutes / 60) h"
        }
    case .done: return "\(state.name) \(since.formatted(date: .omitted, time: .shortened))"
    case .idle, .unknown: return state.name
    }
}

/// The status in words, which counts the minutes by itself.
struct StatusText: View {
    let state: SessionState
    let since: Date?
    let size: CGFloat

    var body: some View {
        TimelineView(.everyMinute) { time in
            Text(statusText(state, since: since, now: max(time.date, .now)))
                .textSize(size)
                .foregroundStyle(state == .blocked ? Palette.blocked : Palette.secondaryText)
                .lineLimit(1)
        }
    }
}

/// Decoration only: whatever shows it also says the status in words or in its label.
struct StatusDot: View {
    let state: SessionState
    var size: CGFloat = 9

    var body: some View {
        Group {
            if state == .unknown {
                Circle().strokeBorder(state.color, lineWidth: 1.5)
            } else {
                Circle().fill(state.color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension Provider {
    var name: String { self == .claude ? "Claude" : "Codex" }
}

struct ProviderTag: View {
    let provider: Provider

    var body: some View {
        Text(provider.name)
            .font(.caption2.weight(.medium))
            .foregroundStyle(Palette.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.raised, in: .capsule)
    }
}
