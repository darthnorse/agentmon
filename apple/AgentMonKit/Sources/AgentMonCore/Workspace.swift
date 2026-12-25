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

/// What is behind an open pane.
@MainActor public enum OpenSession {
    case terminal(TerminalSession), conversation(ConversationSession)

    public var id: ObjectIdentifier { ObjectIdentifier(base) }

    public var terminal: TerminalSession? {
        if case .terminal(let session) = self { session } else { nil }
    }

    public var conversation: ConversationSession? {
        if case .conversation(let session) = self { session } else { nil }
    }

    var base: any PaneSession {
        switch self {
        case .terminal(let session): session
        case .conversation(let session): session
        }
    }
}

/// What terminals and conversations have in common.
@MainActor protocol PaneSession: AnyObject {
    var ref: PaneRef { get }
    var role: TerminalSession.Role { get set }
    var isEnded: Bool { get }
    func suspend()
    func resume()
    func retryNow()
    func end()
}

extension TerminalSession: PaneSession {
    var isEnded: Bool { phase == .ended }
}

extension ConversationSession: PaneSession {
    var isEnded: Bool { phase == .ended }
}

/// This device's open sessions: tiles when wide, tabs when narrow.
@MainActor @Observable public final class Workspace {
    public private(set) var open: [PaneRef]
    public private(set) var active: PaneRef?
    /// Another object once the active session is opened again or changes its kind.
    public private(set) var activeSession: OpenSession?
    public private(set) var arrangement = Arrangement.grid
    /// Goes up each time the grid has to bring the active tile into sight. A click selects one
    /// that is in sight already, and moves nothing.
    public private(set) var activeTileCalls = 0
    public var drafts: [PaneRef: Draft] = [:]
    /// Files whose path will be typed into the terminal.
    public private(set) var typedFiles: [PaneRef: [Attachment]] = [:]

    public var presentation = Presentation.narrowHome {
        didSet {
            guard presentation != oldValue else { return }
            update()
            useActive()
        }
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
        didSet {
            guard isInFront != oldValue else { return }
            updateFocus()
            useActive()
        }
    }

    /// Most recent first.
    @ObservationIgnored private var recent: [PaneRef]
    @ObservationIgnored private var activeInGrid: PaneRef?
    /// Observed, as one of the other kind can take a session's place while nothing
    /// else changes.
    private var sessions: [PaneRef: OpenSession] = [:]
    @ObservationIgnored private let client: HubClient
    @ObservationIgnored private let fleet: Fleet
    @ObservationIgnored private let states: SessionStates
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let makeTerminal: (PaneRef) -> TerminalSession
    @ObservationIgnored private let makeConversation: (PaneRef) -> ConversationSession
    @ObservationIgnored private let onSeen: (SessionKey) -> Void
    /// The user picked a window, which may be the active one already, or the session in it
    /// was replaced.
    @ObservationIgnored public var onSelect: ((_ old: OpenSession?, _ takesKeyboard: Bool) -> Void)?

    private static let connectedWhenNarrow = 4

    /// - Parameter onSeen: A session's result has been seen.
    public init(
        client: HubClient, fleet: Fleet, states: SessionStates, settings: Settings,
        makeTerminal: @escaping (PaneRef) -> TerminalSession,
        makeConversation: @escaping (PaneRef) -> ConversationSession, onSeen: @escaping (SessionKey) -> Void
    ) {
        self.client = client
        self.fleet = fleet
        self.states = states
        self.settings = settings
        self.makeTerminal = makeTerminal
        self.makeConversation = makeConversation
        self.onSeen = onSeen
        let restored = settings.openPanes
        open = restored
        active = restored.first
        recent = restored
        fleet.onListed = { [weak self] in self?.listed($0) }
        update()
    }

    public func session(for ref: PaneRef) -> OpenSession {
        if let session = sessions[ref] { return session }
        let session = isConversation(ref) ? OpenSession.conversation(makeConversation(ref)) : .terminal(makeTerminal(ref))
        session.conversation?.editDraft = { [weak self] in self?.editDraft(ref, $0) }
        sessions[ref] = session
        fleet.track(session)
        return session
    }

    public func terminal(for ref: PaneRef) -> TerminalSession? { session(for: ref).terminal }
    public func conversation(for ref: PaneRef) -> ConversationSession? { session(for: ref).conversation }

    /// Nil too if it is not open.
    public func openConversation(_ ref: PaneRef) -> ConversationSession? {
        open.contains(ref) ? conversation(for: ref) : nil
    }

    /// Until the pane has been listed, what it was last time.
    private func isConversation(_ ref: PaneRef) -> Bool {
        fleet.row(for: ref).map { $0.pane.conversation != nil } ?? settings.conversationPanes.contains(ref)
    }

    /// The active session, unless the home list is in front of it.
    public var shown: PaneRef? { presentation == .narrowHome ? nil : active }

    /// Whether the active session is all there is to see of the open ones.
    public var showsOneWindow: Bool { presentation != .wide || open.count == 1 || arrangement == .maximized }

    /// Messages can run on behind the bar. A terminal's rows can't, as each of them counts.
    public var showsOneConversation: Bool { showsOneWindow && activeSession?.conversation != nil }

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
        if sessions[ref]?.base.isEnded == true {
            discard(ref)
            // Opening it again would otherwise change nothing for those watching.
            if active == ref { active = nil }
        }
        if !open.contains(ref) {
            open.append(ref)
            settings.openPanes = open
        }
        activate(ref)
        activeTileCalls += 1
        if presentation == .narrowHome { presentation = .narrowSession }
    }

    /// - Parameters:
    ///   - takesKeyboard: Not if text was selected there, which is to be copied.
    ///   - takesSize: Not while a click or tap goes on, as the program there still gets it.
    public func activate(_ ref: PaneRef, takesKeyboard: Bool = true, takesSize: Bool = true) {
        guard open.contains(ref) else { return }
        let old = activeSession
        active = ref
        recent.removeAll { $0 == ref }
        recent.insert(ref, at: 0)
        update()
        if takesSize { useActive() }
        onSelect?(old, takesKeyboard)
    }

    func useActive() {
        if isInFront { activeSession?.terminal?.use() }
    }

    public func close(_ ref: PaneRef) {
        guard let index = open.firstIndex(of: ref) else { return }
        open.remove(at: index)
        recent.removeAll { $0 == ref }
        settings.openPanes = open
        discard(ref)
        if active == ref {
            active = open.indices.contains(index) ? open[index] : open.last
            if let active {
                activeTileCalls += 1
                return activate(active)
            }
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

    /// Of the programs in terminals, only Claude's way of drawing code blocks is known.
    public func copiesCode(in ref: PaneRef) -> Bool {
        guard settings.codeBlockButtons, let row = fleet.row(for: ref) else { return false }
        return row.pane.conversation == nil && row.provider == .claude
    }

    // MARK: Writing to a session

    /// Files go with the message being written to a conversation. A terminal has their
    /// paths typed into it.
    public func attach(_ files: [IncomingFile], to ref: PaneRef) {
        let isTerminal = terminal(for: ref) != nil
        for file in files {
            let upload: Attachment.Upload = { [client] file, progress in
                try await client.upload(file: file, serverID: ref.serverID, progress: progress).path
            }
            if isTerminal {
                // One after the other, so their paths are typed in this order.
                let previous = typedFiles[ref]?.last
                typedFiles[ref, default: []].append(Attachment(file, after: previous, upload: upload) { [weak self] attachment, path in
                    guard let self else { return }
                    guard terminal(for: ref)?.typePath(path) == true else { throw AttachmentError.notConnected }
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

    /// Whether `sendDraft` would send anything.
    public func canSend(_ ref: PaneRef) -> Bool {
        drafts[ref]?.message != nil && conversation(for: ref)?.takesText == true
    }

    /// Sends the message being written, which stays until the host has it.
    public func sendDraft(_ ref: PaneRef) {
        guard canSend(ref), let message = drafts[ref]?.message, let id = drafts[ref]?.sending(message) else { return }
        conversation(for: ref)?.send(message, id: id)
    }

    /// For what the host says about the messages sent. All that shows a draft is drawn
    /// again when `drafts` is written, so that is only done if one of them changed.
    private func editDraft(_ ref: PaneRef, _ change: (inout Draft) -> Void) {
        guard var draft = drafts[ref] else { return }
        let before = (draft.sent.map(\.isListed), draft.text)
        change(&draft)
        if (draft.sent.map(\.isListed), draft.text) != before { drafts[ref] = draft.isEmpty && draft.sent.isEmpty ? nil : draft }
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

    /// For the active session, if there is one to be shown.
    public func arrange(as arrangement: Arrangement) {
        if arrangement == .grid { showGrid() } else if let shown { show(shown, as: arrangement) }
    }

    /// Back to the grid as it was, with the active tile in sight.
    func showGrid() {
        guard arrangement != .grid else { return }
        arrangement = .grid
        if let activeInGrid, open.contains(activeInGrid) { activate(activeInGrid) } else { update() }
        activeTileCalls += 1
    }

    private func update() {
        for ref in open { session(for: ref).base.role = role(of: ref) }
        let current = active.map(session)
        if current?.id != activeSession?.id { activeSession = current }
        if let preview, !open.contains(preview) {
            if presentation == .narrowHome { session(for: preview).base.role = .watching } else { discard(preview) }
        }
        // Assigning redraws everything that reads a setting.
        let conversations = open.filter(isConversation)
        if settings.conversationPanes != conversations { settings.conversationPanes = conversations }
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
        // An ended one stays as it is: its id may belong to another session by now.
        let switched = sessions.filter { ref, session in
            ref.serverID == serverID && !session.base.isEnded && (session.conversation != nil) != isConversation(ref)
        }
        for ref in switched.keys { discard(ref) }
        // With its window closed, no session is left to drop the draft.
        for ref in drafts.keys where ref.serverID == serverID && !open.contains(ref) && fleet.row(for: ref) == nil {
            dropDraft(ref)
        }
        // Status goes by session name, so a rename moves the focus along.
        guard !switched.isEmpty else { return updateFocus() }
        let old = activeSession
        update()
        if activeSession?.id != old?.id { onSelect?(old, false) }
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

    /// Closing the connections gives their sizes back to other devices.
    public func suspend() { sessions.values.forEach { $0.base.suspend() } }
    public func resume() {
        sessions.values.forEach { $0.base.resume() }
        useActive()
    }
    public func retryNow() { sessions.values.forEach { $0.base.retryNow() } }

    /// For signing out. The list stays, for signing in again.
    public func closeAll() {
        for ref in sessions.keys { discard(ref) }
        for ref in drafts.keys { dropDraft(ref) }
        activeSession = nil
    }

    private func discard(_ ref: PaneRef) {
        let session = sessions.removeValue(forKey: ref)?.base
        session?.role = .closed
        // tmux starts its numbering over, so a new session can have an old id.
        if session?.isEnded == true { dropDraft(ref) }
        fleet.untrack(ref)
        typedFiles.removeValue(forKey: ref)?.forEach { $0.cancel() }
    }

    private func dropDraft(_ ref: PaneRef) {
        drafts.removeValue(forKey: ref)?.attachments.forEach { $0.cancel() }
    }
}
