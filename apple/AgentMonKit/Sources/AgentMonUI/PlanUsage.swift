import AgentMonCore
import SwiftUI

extension ConversationState {
    /// This week, and after it the five hours if they are known. Empty if the week is unknown
    /// or over: an idle conversation goes on showing the numbers of its last turn.
    func usage(at now: Date) -> [Limit] {
        let current = (limits ?? []).filter { Double($0.resets) > now.timeIntervalSince1970 }
        guard let week = current.first(where: { $0.window == .week }) else { return [] }
        return [week] + current.filter { $0.window == .fiveHours }
    }
}

/// Such as "71% of this week used · resets Fri 11:00".
func usageText(_ limit: ConversationState.Limit, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
    let used = limit.used.formatted(.percent.locale(locale))
    let resets = Date(timeIntervalSince1970: Double(limit.resets)).formatted(
        Date.FormatStyle(locale: locale, timeZone: timeZone).weekday().hour().minute())
    return "\(used) of \(limit.window == .week ? "this week" : "the five hours") used · resets \(resets)"
}

func usageColor(_ used: Int) -> Color {
    used >= 95 ? Palette.blocked : used >= 80 ? Palette.working : Palette.done
}

/// In the bar: how much of the week's plan the active conversation's agent has used.
struct PlanUsage: View {
    let workspace: Workspace

    var body: some View {
        if let state = workspace.active.flatMap(workspace.openConversation)?.state, !state.usage(at: .now).isEmpty {
            TimelineView(.everyMinute) { time in
                let usage = state.usage(at: max(time.date, .now))
                if !usage.isEmpty { UsageRing(usage: usage) }
            }
        }
    }
}

/// Pressing it says it in words.
private struct UsageRing: View {
    let usage: [ConversationState.Limit]
    @State private var showsText = false
    @Environment(InputRouter.self) private var router

    var body: some View {
        let week = usage[0].used
        Button { showsText = true } label: {
            // The system moves only pictures to the buttons at a folded Duo's side.
            Image(size: CGSize(width: 26, height: 26)) { context in
                let circle = Path(ellipseIn: CGRect(x: 1.25, y: 1.25, width: 23.5, height: 23.5))
                context.stroke(circle, with: .color(Palette.secondaryText.opacity(0.3)), lineWidth: 2.5)
                context.rotate(by: .degrees(-90))
                context.translateBy(x: -26, y: 0)
                context.stroke(
                    circle.trimmedPath(from: 0, to: Double(week) / 100), with: .color(usageColor(week)),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                context.translateBy(x: 26, y: 0)
                context.rotate(by: .degrees(90))
                context.draw(
                    Text(week, format: .number).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.text),
                    at: CGPoint(x: 13, y: 13))
            }
            .renderingMode(.original)
            .contentShape(.circle)
        }
        .plainInOurBar()
        .accessibilityLabel(usage.map { usageText($0) }.joined(separator: ", "))
        .popover(isPresented: $showsText, arrowEdge: popoverBelowEdge) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(usage, id: \.window) { Text(usageText($0)) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSize(14)
            .foregroundStyle(Palette.text)
            .padding(16)
            .presentationCompactAdaptation(.popover)
            .preferredColorScheme(.dark)
            .onDisappear { router.focusActive() }
        }
    }
}
