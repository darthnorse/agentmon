@testable import AgentMonCore
import Foundation
import Observation
import Synchronization
import Testing

@MainActor @Suite struct SessionStatesTests {
    private func frame(_ session: String, _ state: SessionState) -> StateEventFrame {
        StateEventFrame(server: "s", target: "t", session: session, state: state)
    }

    private func key(_ session: String) -> SessionKey {
        SessionKey(serverID: "s", target: "t", session: session)
    }

    @Test func aSnapshotReplacesEverythingAndClearsSeen() {
        let states = SessionStates()
        states.isConnected = true
        states.apply(.snapshot([frame("a", .done), frame("old", .working)]))
        states.markSeen(key("a"))
        #expect(states.state(of: key("a"), listed: nil) == .idle)
        states.apply(.snapshot([frame("a", .done), frame("b", .blocked)]))
        #expect(states.state(of: key("a"), listed: nil) == .done)
        #expect(states.state(of: key("b"), listed: .idle) == .blocked)
        #expect(states.state(of: key("old"), listed: nil) == .unknown)
    }

    @Test func keepingEverythingRedrawsNothing() {
        let states = SessionStates()
        states.isConnected = true
        states.apply(.snapshot([frame("a", .done), frame("b", .blocked)]))
        states.markSeen(key("a"))
        let changes = Mutex(0)
        withObservationTracking { _ = states.state(of: key("a"), listed: nil) } onChange: { changes.withLock { $0 += 1 } }
        states.keep(only: [key("a"), key("b")], on: "s")
        states.keep(only: [], on: "another")
        #expect(changes.withLock { $0 } == 0)
        states.keep(only: [key("b")], on: "s")
        #expect(states.state(of: key("a"), listed: nil) == .unknown)
        #expect(states.state(of: key("b"), listed: nil) == .blocked)
    }

    @Test func fallsBackToTheListedState() {
        #expect(SessionStates().state(of: key("a"), listed: .working) == .working)
        #expect(SessionStates().state(of: key("a"), listed: nil) == .unknown)
    }

    @Test func theListCountsWhileTheStreamIsDown() {
        let states = SessionStates()
        states.isConnected = true
        states.apply(.snapshot([frame("a", .working)]))
        #expect(states.state(of: key("a"), listed: .blocked) == .working)
        states.isConnected = false
        #expect(states.state(of: key("a"), listed: .blocked) == .blocked)
        #expect(states.state(of: key("a"), listed: .unknown) == .working, "an older agent's list says nothing")
        #expect(states.since(key("a")) == nil)
    }

    @Test func aChangeMakesASeenSessionShowAgain() {
        let states = SessionStates()
        states.apply(.change(frame("a", .done)))
        states.markSeen(key("a"))
        #expect(states.state(of: key("a"), listed: nil) == .idle)
        states.apply(.change(frame("a", .done)))
        #expect(states.state(of: key("a"), listed: nil) == .done)
    }

    @Test func theFocusedSessionNeverShowsDone() {
        let states = SessionStates()
        states.focus(key("a"))
        states.apply(.change(frame("a", .done)))
        #expect(states.state(of: key("a"), listed: nil) == .idle)
        states.focus(nil)
        #expect(states.state(of: key("a"), listed: nil) == .done)
    }

    @Test func resetForgetsEverything() {
        let states = SessionStates()
        states.apply(.snapshot([frame("a", .blocked)]))
        states.isConnected = true
        states.reset()
        #expect(states.state(of: key("a"), listed: nil) == .unknown)
        #expect(!states.isConnected)
    }

    private func alerts(from states: SessionStates, _ events: HubEvent...) -> [String] {
        var alerts: [String] = []
        states.onAlert = { alerts.append("\($0.session) \($1)") }
        events.forEach(states.apply)
        return alerts
    }

    @Test func alertsOnceWhenASessionNeedsInput() {
        #expect(alerts(from: SessionStates(),
            .change(frame("a", .working)), .change(frame("a", .blocked)), .change(frame("a", .blocked))) == ["a blocked"])
    }

    @Test func alertsForDoneOnlyWhenAsked() {
        #expect(alerts(from: SessionStates(), .change(frame("a", .done))) == [])
        let states = SessionStates()
        states.alertOnDone = true
        #expect(alerts(from: states, .change(frame("a", .done)), .change(frame("a", .done))) == ["a done"])
    }

    @Test func neverAlertsForTheFocusedSession() {
        let states = SessionStates()
        states.alertOnDone = true
        states.focus(key("a"))
        #expect(alerts(from: states, .change(frame("a", .blocked)), .change(frame("a", .done))) == [])
    }

    @Test func aLaterSnapshotAlertsForWhatChangedWhileDisconnected() {
        #expect(alerts(from: SessionStates(),
            .snapshot([frame("a", .blocked), frame("b", .working), frame("c", .blocked)]),
            .snapshot([frame("a", .blocked), frame("b", .blocked), frame("new", .blocked)])) == ["b blocked"])
    }

    @Test func sinceMarksTheLastRealChange() {
        var now = Date(timeIntervalSince1970: 100)
        let states = SessionStates(now: { now })
        states.isConnected = true
        states.apply(.snapshot([frame("a", .working)]))
        now += 10
        states.apply(.change(frame("a", .working)))
        states.apply(.snapshot([frame("a", .working)]))
        #expect(states.since(key("a")) == Date(timeIntervalSince1970: 100))
        states.apply(.change(frame("a", .blocked)))
        #expect(states.since(key("a")) == now)
        #expect(states.since(key("b")) == nil)
    }

    @Test func aListedResultShowsThoughAnEarlierOneWasSeen() {
        let states = SessionStates()
        states.isConnected = true
        states.apply(.change(frame("a", .done)))
        states.markSeen(key("a"))
        states.isConnected = false
        #expect(states.state(of: key("a"), listed: .done) == .done)
    }
}
