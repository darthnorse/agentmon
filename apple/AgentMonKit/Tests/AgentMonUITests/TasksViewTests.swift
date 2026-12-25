import SwiftUI
import Testing
import TestSupport

@testable import AgentMonCore
@testable import AgentMonUI

@MainActor @Suite final class TasksViewTests {
    private typealias BackgroundTask = ConversationState.Task
    private let connection = RecordingConversation()
    private lazy var session = ConversationSession(ref: testRef, connection: connection, refresh: {})
    private let screen = ListScreen()
    private let look = TextLook(size: 15)

    // MARK: What the host says

    private func say(_ status: ConversationState.Status = .idle, _ tasks: [BackgroundTask], items: [Item]? = nil) {
        session.role = .visible
        connection.onEvent?(
            .message(
                .state(
                    ConversationState(
                        version: 1, agent: "claude", id: "a", folder: "/", model: "m", mode: "plan", status: status, since: 0,
                        turns: 0, changes: 0, endedBecause: "", endedWorking: false, models: [], modes: [], commands: [],
                        tasks: tasks), items: items, earlier: false)))
    }

    private func shell(
        _ id: String, _ state: BackgroundTask.State = .running, title: String? = nil, started: Int = 0
    ) -> BackgroundTask {
        BackgroundTask(
            id: id, kind: .shell, title: title ?? "Serve \(id)", command: "make \(id)", started: started,
            ended: state == .running ? nil : started + 30_000, state: state)
    }

    private func helper(_ state: BackgroundTask.State, _ activity: String) -> BackgroundTask {
        BackgroundTask(id: "h", kind: .helper, title: "Read the docs", activity: activity, started: 0, state: state)
    }

    // MARK: The line

    @Test func theLineSaysHowManyTasksRun() {
        func line(_ status: ConversationState.Status, _ tasks: BackgroundTask...) -> String? {
            say(status, tasks)
            return MessageList(session: session, fontSize: 15).line
        }
        #expect(line(.working, shell("a"), shell("b")) == "Working · 2 running tasks")
        #expect(line(.working, shell("a"), shell("b", .done)) == "Working · 1 running task")
        #expect(line(.working, shell("b", .done)) == "Working")
        #expect(line(.idle, shell("a"), shell("b")) == "2 running tasks")
        #expect(line(.waiting, shell("a")) == "1 running task")
        #expect(line(.idle, shell("b", .done)) == nil)
        #expect(line(.idle) == nil)
    }

    @Test func theListCountsWhatFailed() {
        func title(_ states: BackgroundTask.State...) -> String {
            say(.idle, states.enumerated().map { shell("\($0)", $1) })
            return TaskList(session: session, look: look).finishedTitle
        }
        #expect(title(.done, .running, .stopped) == "Finished 2")
        #expect(title(.failed, .done, .failed) == "Finished 3 · 2 failed")
    }

    // MARK: Details

    private var asked: Int { connection.sent.count { $0 == OutgoingMessage(.output, id: "a") } }

    private func answer(_ output: String) { connection.onEvent?(.message(.output(task: "a", output))) }

    /// While they go on, each answer leads to another one.
    private func questionsStop(answering output: String) async throws {
        var last = 0, quiet = 0
        try await eventually {
            self.answer(output)
            quiet = self.asked == last ? quiet + 1 : 0
            last = self.asked
            return quiet == 40
        }
    }

    private func lines(_ count: Int) -> String { (0..<count).map { "tick \($0)\n" }.joined() }

    /// - Parameter every: So long that only what a change asks for is counted.
    private func open(_ task: BackgroundTask, every: Duration = .seconds(60)) async throws {
        say(.idle, [task])
        screen.show(Details(session: session, id: task.id, look: look, every: every).environment(InputRouter()))
        try await screen.rests()
    }

    @Test func theOutputIsAskedForWhileTheTaskRuns() async throws {
        try await open(shell("a"), every: .milliseconds(10))
        for count in 1...3 {
            try await eventually { self.asked == count }
            answer(lines(count))
        }
        try await eventually { self.asked == 4 && self.screen.place("tick 0\ntick 1\ntick 2") != nil }
        #expect(screen.place("make a") != nil)
        answer(lines(4))
        say(.idle, [shell("a", .done)])
        try await questionsStop(answering: lines(9))
        #expect(screen.allTexts.contains { $0.text.hasSuffix("tick 8") })
    }

    @Test func theNewestOfALongOutputIsThere() async throws {
        let long = String(repeating: "a", count: 6000)
        for (output, end) in [(lines(6000), "\ntick 5999"), (long + "the end", "athe end"), ("start\n10%\r100%\n", "start\n100%")] {
            try await open(shell("a"), every: .milliseconds(10))
            try await eventually {
                self.answer(output)
                return self.screen.allTexts.contains { $0.text.hasSuffix(end) }
            }
        }
    }

    @Test(arguments: ["", "\n", nil]) func aShellWithoutOutputSaysSo(output: String?) async throws {
        try await open(shell("a", .done))
        try await eventually { self.asked == 1 }
        #expect(screen.place("No output") == nil)
        if let output {
            answer(output)
        } else {
            connection.onEvent?(.message(.refused(id: "a", reason: "There is no output to show.")))
        }
        try await eventually { self.screen.place("No output") != nil }
    }

    @Test func aLostConnectionDoesNotSayThatThereIsNoOutput() async throws {
        try await open(shell("a"))
        try await eventually { self.asked == 1 }
        connection.onEvent?(.dropped)
        try await screen.rests()
        #expect(screen.place("No output") == nil)
        say(.idle, [shell("a")])
        try await eventually { self.asked == 2 }
        answer("tick")
        try await eventually { self.screen.place("tick") != nil }
    }

    @Test func aListWithoutTasksSaysSo() async throws {
        say(.idle, [shell("a")])
        screen.show(NavigationStack { TaskList(session: session, look: look) }.environment(InputRouter()))
        try await screen.rests()
        #expect(screen.place("No background tasks") == nil)
        say(.idle, [])
        try await eventually { self.screen.place("No background tasks") != nil }
    }

    @Test func itIsNotAskedForOnceTheDetailsAreClosed() async throws {
        try await open(shell("a"), every: .milliseconds(10))
        try await eventually { self.asked == 1 }
        screen.show(Text("Closed"))
        try await questionsStop(answering: "tick")
    }

    @Test func norWhileTheTaskIsBeingStoppedOrForAHelper() async throws {
        try await open(shell("a"))
        #expect(asked == 1)
        answer("tick")
        session.stopTask("a")
        try await screen.rests()
        #expect(asked == 1)
        connection.onEvent?(.message(.refused(id: "a", reason: "Broken pipe")))
        try await eventually { self.asked == 2 }
        #expect(session.refusal?.reason == "Broken pipe")

        connection.sent = []
        try await open(helper(.running, "Running List the docs"))
        #expect(connection.sent == [])
        #expect(screen.place("Running List the docs") != nil)
        say(.idle, [helper(.done, "# Docs\nThey describe **the grid**.")])
        try await eventually { self.screen.place("Docs\nThey describe the grid.") != nil }
    }

    @Test func theEndOfTheOutputStaysInViewUnlessOneScrollsUp() async throws {
        try await open(shell("a"), every: .milliseconds(10))
        answer(lines(3))
        try await screen.rests()
        #expect(screen.place("make a").map { $0 < 60 } == true)
        for count in [100, 101, 150] {
            try await eventually { self.asked > 0 }
            answer(lines(count))
            try await eventually { self.screen.allTexts.contains { $0.text.hasSuffix("tick \(count - 1)") } }
            try await screen.rests()
            #expect((0..<60).contains(screen.endsAbove), "\(count): \(screen.endsAbove) \(screen.contentHeight) \(screen.height)")
        }
        try await screen.scroll(up: 600)
        let before = try #require(screen.place("tick 0"))
        answer(lines(200))
        try await eventually { self.screen.allTexts.contains { $0.text.hasSuffix("tick 199") } }
        try await screen.rests()
        #expect(screen.place("tick 0") == before)
    }

    // MARK: On screen

    #if os(macOS)
        private func works(_ button: String) -> Bool { screen.button(button)?.isAccessibilityEnabled?() == true }
        private func press(_ button: String) { _ = screen.button(button)?.accessibilityPerformPress?() }
        private let arming = Arming()
        private var stopped: [String?] { connection.sent.filter { $0.t == .stopTask }.map(\.id) }

        private func showList(_ tasks: [BackgroundTask]) async throws {
            say(.idle, tasks)
            screen.show(Tasks(session: session, look: look, arming: arming).environment(InputRouter()))
            try await screen.rests()
        }

        @Test func theListOpensAboveTheLineAndStaysWhenTheLastTaskEnds() async throws {
            say(.idle, [shell("a")], items: [Item(id: "m", kind: .text, text: "Hello")])
            screen.show(MessageList(session: session, fontSize: 15).environment(InputRouter()))
            screen.orderBack()
            defer { screen.close() }
            try await screen.rests()
            let line = try #require(screen.button("1 running task")?.accessibilityFrame?())
            press("1 running task")
            try await eventually { self.screen.popover != nil }
            #expect(try #require(screen.popover).midY > line.maxY)
            say(.idle, [shell("a", .stopped)])
            try await eventually { self.screen.button("1 running task") == nil }
            try await screen.rests()
            #expect(screen.popover != nil)
        }

        @Test func finishedTasksAreFoldedAtFirst() async throws {
            try await showList([shell("a"), shell("b", .failed)])
            #expect(screen.button("Stop Serve a") != nil)
            #expect(!screen.spoken.contains { $0.contains("Serve b") })
            press("Finished 1 · 1 failed")
            try await eventually { self.screen.spoken.contains { $0.contains("Serve b") } }
            #expect(screen.spoken.contains { $0.contains("Shell · 30s · Failed") })
            #expect(screen.button("Stop Serve b") == nil)
            press("Running 1")
            try await eventually { self.screen.button("Stop Serve a") == nil }
        }

        @Test func aTaskIsStoppedOnceUntilTheHostRefuses() async throws {
            try await showList([shell("a")])
            try await eventually { self.works("Stop Serve a") }
            press("Stop Serve a")
            try await eventually { !self.works("Stop Serve a") }
            press("Stop Serve a")
            #expect(stopped == ["a"])
            connection.onEvent?(.message(.refused(id: "a", reason: "Broken pipe")))
            try await eventually { self.works("Stop Serve a") }
            #expect(screen.place("Broken pipe") != nil)
        }

        @Test func aSecondPressDoesNotStopTheTaskThatMovesUp() async throws {
            try await showList([shell("a"), shell("b", started: 1)])
            try await eventually { self.works("Stop Serve a") && self.works("Stop Serve b") }
            arming.delay = .milliseconds(1500)
            press("Stop Serve a")
            say(.idle, [shell("a", .stopped), shell("b", started: 1)])
            try await eventually { self.screen.button("Stop Serve a") == nil }
            #expect(!works("Stop Serve b"))
            press("Stop Serve b")
            #expect(stopped == ["a"])
            try await eventually { self.works("Stop Serve b") }
        }

        @Test func aTitleHidesNothing() async throws {
            try await showList([shell("a", title: "rm a\u{202E}b")])
            #expect(screen.button(#"Stop rm a\u{202E}b"#) != nil)
            #expect(screen.spoken.filter { $0.contains("\u{202E}") } == [])
        }
    #else
        @Test func aLinkIsAskedAboutOverTheTasks() async throws {
            say(.idle, [shell("a")])
            session.stopTask("a")
            connection.onEvent?(.message(.refused(id: "a", reason: "Broken pipe")))
            screen.show(TasksView(session: session, look: look).environment(InputRouter()))
            try await screen.rests()
            screen.follow("https://example.com")
            try await eventually { self.screen.hasAlert }
        }
    #endif
}

@MainActor @Observable private final class Arming { var delay = Duration.zero }

private struct Tasks: View {
    let session: ConversationSession
    let look: TextLook
    let arming: Arming

    var body: some View {
        NavigationStack { TaskList(session: session, look: look, armedAfter: arming.delay) }
    }
}

private struct Details: View {
    let session: ConversationSession
    let id: String
    let look: TextLook
    let every: Duration

    var body: some View {
        if let task = session.state?.tasks.first(where: { $0.id == id }) {
            TaskDetails(session: session, task: task, look: look, askedEvery: every)
        }
    }
}
