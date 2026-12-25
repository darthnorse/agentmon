import Foundation
import Testing

@testable import AgentMonCore

@Suite struct TasksTests {
    private func task(
        _ id: String = "a", _ state: ConversationState.Task.State = .running, started: Int = 0, ended: Int? = nil
    ) -> ConversationState.Task {
        ConversationState.Task(id: id, kind: .shell, title: "Serve", started: started, ended: ended, state: state)
    }

    @Test(arguments: [
        (-5, "0s"), (0, "0s"), (30, "30s"), (59, "59s"), (60, "1m 0s"), (1832, "30m 32s"), (3600, "1h 0m"), (7500, "2h 5m"),
        (93900, "26h 5m"),
    ])
    func howLongATaskRuns(seconds: Int, text: String) {
        let start = 1_798_094_870_845
        let now = Date(timeIntervalSince1970: Double(start) / 1000 + Double(seconds) + 0.01)
        #expect(lasted(task(started: start), now: now) == text)
    }

    @Test func oneThatEndedCountsNoFurther() {
        let ended = task("a", .failed, started: 1000, ended: 31_000)
        for now in [0.0, 31, 1e6] { #expect(lasted(ended, now: Date(timeIntervalSince1970: now)) == "30s") }
    }

    @Test func theOrderOfTheList() {
        let state = ConversationState(
            version: 1, agent: "claude", id: "", folder: "", model: "", mode: "", status: .idle, since: 0, turns: 0, changes: 0,
            endedBecause: "", endedWorking: false, models: [], modes: [], commands: [],
            tasks: [
                task("late", started: 5), task("first out", .done, started: 1, ended: 6), task("early", started: 2),
                task("last out", .stopped, started: 1, ended: 9), task("between", .failed, started: 3, ended: 8),
            ])
        #expect(state.runningTasks.map(\.id) == ["early", "late"])
        #expect(state.finishedTasks.map(\.id) == ["last out", "between", "first out"])
    }

    @Test func howManyRun() {
        #expect([0, 1, 2].map(runningTasks) == [nil, "1 running task", "2 running tasks"])
    }
}
