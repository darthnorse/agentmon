import AgentMonCore
import SwiftUI

/// The commands and helpers that a conversation runs, or ran, in the background.
struct TasksView: View {
    let session: ConversationSession
    let look: TextLook
    /// Only for links. The app's own question about one does not appear over a popover.
    @State private var links = InputRouter()

    var body: some View {
        NavigationStack {
            TaskList(session: session, look: look)
                .navigationTitle("Background tasks")
                .toolbarTitleDisplayMode(.inline)
                .navigationDestination(for: ConversationState.Task.ID.self) { id in
                    if let task = session.state?.tasks.first(where: { $0.id == id }) {
                        TaskDetails(session: session, task: task, look: look)
                    } else {
                        Text("This task is no longer listed.").foregroundStyle(Palette.secondaryText)
                    }
                }
        }
        .frame(idealWidth: 420, idealHeight: 480)
        .sheetSize(isTall: false)
        .preferredColorScheme(.dark)
        .confirmations(links)
        .environment(links)
    }
}

struct TaskList: View {
    let session: ConversationSession
    let look: TextLook
    var armedAfter = Duration.seconds(0.5)
    @State private var showsRunning = true
    @State private var showsFinished = false
    /// The running tasks when the stop buttons began to work. Once one of them ends, the
    /// next one can move under the finger that pressed.
    @State private var armed: [ConversationState.Task.ID]?

    private var running: [ConversationState.Task] { session.state?.runningTasks ?? [] }
    private var finished: [ConversationState.Task] { session.state?.finishedTasks ?? [] }

    var body: some View {
        let ids = running.map(\.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if running.isEmpty, finished.isEmpty { QuietText(text: "No background tasks", look: look) }
                section("Running \(running.count)", running, isOpen: $showsRunning)
                section(finishedTitle, finished, isOpen: $showsFinished)
            }
            .padding(16)
        }
        .task(id: ids) {
            armed = nil
            try? await Task.sleep(for: armedAfter)
            if !Task.isCancelled { armed = ids }
        }
    }

    var finishedTitle: String {
        let failed = finished.count { $0.state == .failed }
        return "Finished \(finished.count)" + (failed == 0 ? "" : " · \(failed) failed")
    }

    @ViewBuilder private func section(
        _ title: String, _ tasks: [ConversationState.Task], isOpen: Binding<Bool>
    ) -> some View {
        if !tasks.isEmpty {
            Button { isOpen.wrappedValue.toggle() } label: {
                HStack(spacing: 8) {
                    Text(title)
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .rotationEffect(.degrees(isOpen.wrappedValue ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .font(.system(size: look.size - 1, weight: .medium))
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen.wrappedValue ? "Expanded" : "Collapsed")
            if isOpen.wrappedValue {
                ForEach(tasks) { task in
                    TaskRow(session: session, task: task, look: look, isArmed: armed == running.map(\.id), opens: true)
                }
            }
        }
    }
}

/// What a task is and how long it has run, with its stop button.
private struct TaskRow: View {
    let session: ConversationSession
    let task: ConversationState.Task
    let look: TextLook
    var isArmed = true
    var opens = false

    private var title: String { task.title.unhidden(inProse: task.kind == .helper) }
    private var canStop: Bool { isArmed && session.phase == .live && !session.stopping.contains(task.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                if opens {
                    NavigationLink(value: task.id) { what }.buttonStyle(.plain)
                } else {
                    what
                }
                if task.state == .running {
                    Button("Stop") { session.stopTask(task.id) }
                        .buttonStyle(PillButtonStyle())
                        .accessibilityLabel("Stop \(title)")
                        .disabled(!canStop)
                        .opacity(canStop ? 1 : 0.5)
                }
            }
            if let refusal = session.refusal, refusal.id == task.id {
                QuietText(text: refusal.reason, look: look).padding(.leading, look.size + 10)
            }
        }
    }

    private var what: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: task.kind == .shell ? "terminal" : "person")
                .frame(width: look.size)
                .foregroundStyle(Palette.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: look.size)).foregroundStyle(Palette.text).lineLimit(4)
                TaskTime(task: task).font(.system(size: look.size - 2)).foregroundStyle(Palette.secondaryText)
            }
            .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Counts by itself while the task runs.
private struct TaskTime: View {
    let task: ConversationState.Task

    var body: some View {
        if task.state == .running {
            TimelineView(.periodic(from: .now, by: 1)) { text(max($0.date, .now)) }
        } else {
            text(.now)
        }
    }

    private func text(_ now: Date) -> some View {
        let kind = task.kind == .shell ? "Shell" : "Helper"
        let end: String? = task.state == .failed ? "Failed" : task.state == .stopped ? "Stopped" : nil
        return Text([kind, lasted(task, now: now), end].compactMap(\.self).joined(separator: " · ")).monospacedDigit()
    }
}

struct TaskDetails: View {
    let session: ConversationSession
    let task: ConversationState.Task
    let look: TextLook
    var askedEvery = Duration.seconds(2)
    /// Nil until the first answer.
    @State private var output: String?

    private var small: TextLook { TextLook(size: look.size - 1) }
    private var isRunning: Bool { task.state == .running }
    /// Not while the task is being stopped: the refusal of that would count as one of the
    /// output.
    private var asksForOutput: Bool {
        task.kind == .shell && session.phase == .live && !session.stopping.contains(task.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                TaskRow(session: session, task: task, look: look)
                Text("\(isRunning ? "Running, started" : "Started") \(started)")
                    .font(.system(size: look.size - 2))
                    .foregroundStyle(Palette.secondaryText)
                    .padding(.leading, look.size + 10)
            }
            .padding(16)
            Divider().overlay(Palette.divider)
            GeometryReader { space in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let command = task.command {
                            CodeBox(text: small.command(command), copied: command, wraps: true)
                        }
                        if let output, output.isEmpty {
                            QuietText(text: "No output", look: look)
                        } else if let output {
                            CodeBox(text: small.code(output, Palette.secondaryText), copied: nil, wraps: true)
                        }
                        if let activity = task.activity {
                            if isRunning {
                                QuietText(text: activity.unhidden(inProse: true), look: look)
                            } else {
                                BlocksView(text: activity, look: look).equatable()
                            }
                        }
                    }
                    .padding(16)
                    // The anchor would else hold a short output at the bottom.
                    .frame(maxWidth: .infinity, minHeight: space.size.height, alignment: .topLeading)
                }
                .defaultScrollAnchor(task.kind == .shell ? .bottom : .top)
            }
        }
        .navigationTitle(task.kind == .shell ? "Shell" : "Helper")
        .toolbarTitleDisplayMode(.inline)
        .task(id: [asksForOutput, isRunning]) {
            guard asksForOutput else { return }
            repeat {
                if let text = await session.output(of: task.id) {
                    output = outputEnd(text).withoutLastNewline
                } else if asksForOutput {
                    output = output ?? ""
                }
                try? await Task.sleep(for: askedEvery)
            } while isRunning && !Task.isCancelled
        }
    }

    private var started: String {
        Date(timeIntervalSince1970: Double(task.started) / 1000).formatted(date: .abbreviated, time: .shortened)
    }
}
