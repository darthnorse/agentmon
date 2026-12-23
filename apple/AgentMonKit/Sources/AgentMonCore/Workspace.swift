import Foundation
import Observation

public enum Presentation: Sendable {
    /// Several sessions side by side.
    case wide
    /// One session fills the screen.
    case narrowSession
    /// The list, with no session on screen.
    case narrowHome
}

/// How the open sessions are laid out when there is room for several.
public enum Arrangement: Sendable {
    case grid
    /// The active session fills the grid's place.
    case maximized
    /// The active session is large, with the others in a rail beside it.
    case focus
}

/// This device's open sessions: tiles when wide, tabs when narrow.
@MainActor @Observable public final class Workspace {
    public private(set) var open: [PaneRef]
    public private(set) var active: PaneRef?
    public private(set) var arrangement = Arrangement.grid
    /// The tile the grid is scrolled to.
    public var gridPosition: PaneRef?
    public var drafts: [PaneRef: Draft] = [:]
    /// Files whose path will be typed into the terminal.
    public private(set) var typedFiles: [PaneRef: [Attachment]] = [:]

    public var presentation = Presentation.narrowHome {
        didSet { if presentation != oldValue { update() } }
    }

    /// The session whose question the home list shows. It need not be open.
    public var preview: PaneRef? {
        didSet {
            guard preview != oldValue else { return }
            if let oldValue, !open.contains(oldValue) { discard(oldValue) }
            update()
        }
    }

    /// On the Mac, whether this is the app being used.
    @ObservationIgnored public var isInFront = true {
        didSet { if isInFront != oldValue { updateFocus() } }
    }

    /// Most recent first.
    @ObservationIgnored private var recent: [PaneRef]
    @ObservationIgnored private var activeInGrid: PaneRef?
    @ObservationIgnored private var sessions: [PaneRef: TerminalSession] = [:]
    @ObservationIgnored private let client: HubClient
    @ObservationIgnored private let fleet: Fleet
    @ObservationIgnored private let states: SessionStates
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let makeSession: (PaneRef) -> TerminalSession
    @ObservationIgnored private let onSeen: (SessionKey) -> Void

    private static let connectedWhenNarrow = 4

    /// - Parameter onSeen: A session's result has been seen.
    public init(
        client: HubClient, fleet: Fleet, states: SessionStates, settings: Settings,
        makeSession: @escaping (PaneRef) -> TerminalSession, onSeen: @escaping (SessionKey) -> Void
    ) {
        self.client = client
        self.fleet = fleet
        self.states = states
        self.settings = settings
        self.makeSession = makeSession
        self.onSeen = onSeen
        let restored = settings.openPanes
        open = restored
        active = restored.first
        recent = restored
        fleet.onListed = { [weak self] in self?.listed($0) }
        update()
    }

    public func session(for ref: PaneRef) -> TerminalSession {
        if let session = sessions[ref] { return session }
        let session = makeSession(ref)
        sessions[ref] = session
        fleet.track(session)
        return session
    }

    /// The active session, unless the home list is in front of it.
    public var shown: PaneRef? { presentation == .narrowHome ? nil : active }

    /// The blocked session that has waited longest.
    public var longestBlocked: SessionRow? { blocked.first }

    /// The one after the session shown, from the longest wait to the shortest and
    /// round again.
    public var nextBlocked: SessionRow? {
        let blocked = blocked
        guard let index = blocked.firstIndex(where: { $0.ref == shown }) else { return blocked.first }
        return blocked[(index + 1) % blocked.count]
    }

    private var blocked: [SessionRow] {
        fleet.rows
            .filter { states.state(of: $0.key, listed: $0.session.state) == .blocked }
            .sorted { states.since($0.key) ?? .distantFuture < states.since($1.key) ?? .distantFuture }
    }

    // MARK: Changing what is open

    public func openSession(_ ref: PaneRef) {
        if sessions[ref]?.phase == .ended {
            discard(ref)
            // Opening it again would otherwise change nothing for those watching.
            if active == ref { active = nil }
        }
        if !open.contains(ref) {
            open.append(ref)
            settings.openPanes = open
        }
        activate(ref)
        gridPosition = ref
        if presentation == .narrowHome { presentation = .narrowSession }
    }

    public func activate(_ ref: PaneRef) {
        guard open.contains(ref) else { return }
        active = ref
        recent.removeAll { $0 == ref }
        recent.insert(ref, at: 0)
        update()
    }

    public func close(_ ref: PaneRef) {
        guard let index = open.firstIndex(of: ref) else { return }
        open.remove(at: index)
        recent.removeAll { $0 == ref }
        settings.openPanes = open
        discard(ref)
        if active == ref {
            active = open.indices.contains(index) ? open[index] : open.last
            if let active { return activate(active) }
            arrangement = .grid
            if presentation == .narrowSession { presentation = .narrowHome }
        }
        update()
    }

    func killed(_ ref: PaneRef) {
        close(ref)
        dropDraft(ref)
    }

    public func move(_ ref: PaneRef, to index: Int) {
        guard let from = open.firstIndex(of: ref), open.indices.contains(index) else { return }
        open.remove(at: from)
        open.insert(ref, at: index)
        settings.openPanes = open
    }

    /// The tile or tab at this place, counted from one.
    public func selectTile(_ number: Int) {
        guard open.indices.contains(number - 1) else { return }
        openSession(open[number - 1])
    }

    public func activateNeighbour(_ offset: Int) {
        guard let active, let index = open.firstIndex(of: active) else { return }
        selectTile(index + 1 + offset)
    }

    /// Only Claude's way of drawing code blocks is known.
    public func copiesCode(in ref: PaneRef) -> Bool {
        settings.codeBlockButtons && fleet.row(for: ref)?.provider == .claude
    }

    // MARK: Writing to a session

    /// - Parameter typed: Whether the paths go straight into the terminal instead of
    ///   into the message being written.
    public func attach(_ files: [IncomingFile], to ref: PaneRef, typed: Bool) {
        for file in files {
            let upload: Attachment.Upload = { [client] file, progress in
                try await client.upload(file: file, serverID: ref.serverID, progress: progress).path
            }
            if typed {
                // One after the other, so their paths are typed in this order.
                let previous = typedFiles[ref]?.last
                typedFiles[ref, default: []].append(Attachment(file, after: previous, upload: upload) { [weak self] attachment, path in
                    guard let self else { return }
                    let session = session(for: ref)
                    guard session.takesText else { throw AttachmentError.notConnected }
                    session.sendText(path + " ", submit: false)
                    remove(attachment, from: ref)
                })
            } else {
                drafts[ref, default: Draft()].attachments.append(Attachment(file, upload: upload))
            }
        }
    }

    public func remove(_ attachment: Attachment, from ref: PaneRef) {
        attachment.cancel()
        drafts[ref]?.attachments.removeAll { $0 === attachment }
        typedFiles[ref]?.removeAll { $0 === attachment }
        if typedFiles[ref]?.isEmpty == true { typedFiles[ref] = nil }
    }

    /// Sends the message being written, which stays if it can't be sent now.
    public func sendDraft(_ ref: PaneRef) {
        let session = session(for: ref)
        guard let message = drafts[ref]?.message, session.takesText else { return }
        session.sendText(message, submit: true)
        drafts[ref] = nil
    }

    // MARK: Layout

    /// Switches layout in place when the space changes, as when a Duo folds. A
    /// session being used stays on screen.
    public func fit(isWide: Bool) {
        if isWide {
            presentation = .wide
        } else if presentation == .wide {
            presentation = active == nil ? .narrowHome : .narrowSession
        }
    }

    public func show(_ ref: PaneRef, as arrangement: Arrangement) {
        if self.arrangement == .grid { activeInGrid = active }
        self.arrangement = arrangement
        activate(ref)
    }

    /// Back to the grid exactly as it was.
    public func showGrid() {
        guard arrangement != .grid else { return }
        arrangement = .grid
        if let activeInGrid, open.contains(activeInGrid) { activate(activeInGrid) } else { update() }
    }

    private func update() {
        for ref in open { session(for: ref).role = role(of: ref) }
        if let preview, !open.contains(preview) {
            if presentation == .narrowHome { session(for: preview).role = .watching } else { discard(preview) }
        }
        updateFocus()
    }

    private func role(of ref: PaneRef) -> TerminalSession.Role {
        switch presentation {
        case .wide:
            ref == active ? .active : arrangement == .focus ? .watching : .visible
        case .narrowSession:
            ref == active ? .active : recent.prefix(Self.connectedWhenNarrow).contains(ref) ? .warm : .closed
        case .narrowHome:
            // One fewer, which leaves room for the preview.
            ref == preview ? .watching : recent.prefix(Self.connectedWhenNarrow - 1).contains(ref) ? .warm : .closed
        }
    }

    private func listed(_ serverID: String) {
        states.keep(only: Set(fleet.rows.map(\.key)), on: serverID)
        // Status goes by session name, so a rename moves the focus along.
        updateFocus()
    }

    private func updateFocus() {
        let key = isInFront ? shown.flatMap { fleet.row(for: $0)?.key } : nil
        guard key != states.focused else { return }
        states.focus(key)
        if let key {
            onSeen(key)
        }
    }

    // MARK: Lifecycle

    /// Closing the terminals gives their sizes back to other devices.
    public func suspend() { sessions.values.forEach { $0.suspend() } }
    public func resume() { sessions.values.forEach { $0.resume() } }
    public func retryNow() { sessions.values.forEach { $0.retryNow() } }

    /// For signing out. The list stays, for signing in again.
    public func closeAll() {
        for ref in sessions.keys { discard(ref) }
        for ref in drafts.keys { dropDraft(ref) }
    }

    private func discard(_ ref: PaneRef) {
        let session = sessions.removeValue(forKey: ref)
        session?.role = .closed
        // tmux starts its numbering over, so a new session can have an old id.
        if session?.phase == .ended { dropDraft(ref) }
        fleet.untrack(ref)
        typedFiles.removeValue(forKey: ref)?.forEach { $0.cancel() }
    }

    private func dropDraft(_ ref: PaneRef) {
        drafts.removeValue(forKey: ref)?.attachments.forEach { $0.cancel() }
    }
}
