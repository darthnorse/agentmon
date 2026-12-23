import Foundation
import Observation

/// What each session is doing now, as the hub reports it, less what has been seen.
@MainActor @Observable public final class SessionStates {
    private struct Entry {
        var state: SessionState
        var since: Date
    }

    public var isConnected = false
    @ObservationIgnored public var alertOnDone = false
    @ObservationIgnored public var onAlert: ((SessionKey, SessionState) -> Void)?

    private var live: [SessionKey: Entry] = [:]
    private var seen: Set<SessionKey> = []
    /// The session being looked at, which never shows as done.
    public private(set) var focused: SessionKey?
    @ObservationIgnored private let now: () -> Date

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    public func apply(_ event: HubEvent) {
        switch event {
        case .snapshot(let frames):
            let previous = live
            live = Dictionary(frames.map { ($0.key, entry($0)) }) { $1 }
            seen = []
            for frame in frames {
                // A session first met in a snapshot is old news, not a change.
                if let before = previous[frame.key] { alertIfNeeded(frame, from: before.state) }
            }
        case .change(let frame):
            let before = live[frame.key]?.state
            live[frame.key] = entry(frame)
            seen.remove(frame.key)
            alertIfNeeded(frame, from: before)
        }
    }

    /// - Parameter listed: The state in the last listing. It counts while the
    ///   event stream, which is quicker, is down.
    public func state(of key: SessionKey, listed: SessionState?) -> SessionState {
        let listed = listed == .unknown ? nil : listed
        if let streamed = live[key]?.state, isConnected || listed == nil {
            return presented(streamed, seen: seen.contains(key), focused: focused == key)
        }
        // The hub has already taken what was seen into account here.
        return presented(listed ?? .unknown, seen: false, focused: focused == key)
    }

    /// When the session was first seen here in its current state.
    public func since(_ key: SessionKey) -> Date? { isConnected ? live[key]?.since : nil }

    public func focus(_ key: SessionKey?) { focused = key }
    public func markSeen(_ key: SessionKey) { seen.insert(key) }

    /// Forgets the server's other sessions. The hub doesn't say when one ends, and a
    /// new one can have its name.
    public func keep(only listed: Set<SessionKey>, on serverID: String) {
        // One at a time, because assigning redraws every list even without a change.
        for key in live.keys where key.serverID == serverID && !listed.contains(key) {
            live[key] = nil
            seen.remove(key)
        }
    }

    public func reset() {
        live = [:]
        seen = []
        focused = nil
        isConnected = false
    }

    private func entry(_ frame: StateEventFrame) -> Entry {
        if let current = live[frame.key], current.state == frame.state { return current }
        return Entry(state: frame.state, since: now())
    }

    private func alertIfNeeded(_ frame: StateEventFrame, from previous: SessionState?) {
        if isAlertTransition(
            from: previous, to: frame.state, isFocused: focused == frame.key, alertOnDone: alertOnDone) {
            onAlert?(frame.key, frame.state)
        }
    }
}
