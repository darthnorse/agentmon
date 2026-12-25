import Foundation
import Observation

/// One open conversation: its items, and the way in for messages and answers.
@MainActor @Observable public final class ConversationSession {
    public typealias Phase = TerminalSession.Phase

    public let ref: PaneRef
    /// Live once the connection has said what the conversation is now.
    public private(set) var phase = Phase.connecting
    public private(set) var state: ConversationState?
    public private(set) var items: [Item] = []
    public private(set) var hasEarlier = false
    /// What the host refused last, until the next action.
    public private(set) var refusal: Refusal?
    /// The id of the message that the host has not answered yet.
    private var sending: String?
    public var isSending: Bool { sending != nil }
    public var isWorking: Bool { phase == .live && state?.status == .working }
    public var isWaiting: Bool { phase == .live && state?.status == .waiting }
    /// A request that is listed is declined in its card or with a message instead.
    public var canStop: Bool { isWorking || isWaiting && waiting.isEmpty }
    /// Whether `send` would send anything.
    public var takesText: Bool { phase == .live && !isSending && lookedFor.isEmpty }
    /// The requests without an outcome, oldest first.
    public var waiting: [Item] { items.filter(\.isWaiting) }
    /// Requests whose answer the host has neither taken nor refused yet.
    public private(set) var answering: Set<Item.ID> = []
    /// Tasks that the host was asked to stop, until they end or it refuses.
    public private(set) var stopping: Set<ConversationState.Task.ID> = []
    /// The one that a key may allow: the oldest, unless it has to be read or was
    /// answered just now.
    public var allowable: Item? {
        guard let item = waiting.first, let request = item.request, request.isApproval, request.warning == nil,
            request.offered.contains(where: \.isAllow), !answering.contains(item.id)
        else { return nil }
        return item
    }

    public var role = TerminalSession.Role.closed {
        didSet { if role != oldValue { updateConnection() } }
    }

    public struct Refusal: Equatable, Sendable {
        /// Of the request or the message. Empty for anything else.
        public let id: String
        public let reason: String
    }

    /// Steps of the activities that show theirs. A view would forget it when it is
    /// far off screen or in another layout.
    public var opened: Set<Item.ID> = []

    /// What is picked so far in requests with several questions, one list for each.
    public var picked: [Item.ID: [[String]]] = [:]

    /// Items that came with all of their output when it was asked for. The host cuts
    /// them again in each new listing.
    public private(set) var whole: [Item.ID: Item] = [:]

    /// The view of its message box, which lives as long as the session.
    @ObservationIgnored public var composer: AnyObject?

    @ObservationIgnored private let connection: any ConversationConnecting
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let refresh: () -> Void

    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var isOpen = false
    /// Changes the draft that the messages were sent from, which outlives the session.
    @ObservationIgnored var editDraft: ((inout Draft) -> Void) -> Void = { _ in }
    /// The ids of messages that the host was asked for, as they can be among the earlier
    /// items.
    private var lookedFor: Set<String> = []
    /// The first item when earlier ones were asked for.
    @ObservationIgnored private var loadingBefore: String?
    @ObservationIgnored private var asking: [OutgoingMessage: [CheckedContinuation<IncomingMessage?, Never>]] = [:]

    /// - Parameters:
    ///   - patience: How long `loadWhole` and `output` wait for an answer.
    ///   - refresh: Asks for a fresh listing of this pane's server.
    public init(
        ref: PaneRef, connection: any ConversationConnecting, patience: Duration = .seconds(10),
        refresh: @escaping () -> Void
    ) {
        self.ref = ref
        self.connection = connection
        self.patience = patience
        self.refresh = refresh
        connection.onEvent = { [weak self] in self?.handle($0) }
    }

    // MARK: Actions

    func send(_ text: String, id: String) {
        guard takesText else { return }
        let message = OutgoingMessage(.send, id: id, text: text)
        guard message.json.utf8.count <= HubClient.maxMessageBytes else {
            refusal = Refusal(id: id, reason: "This message is too long")
            return
        }
        sending = id
        act(message)
    }

    /// Questions get answers and no choice, or the choice "refuse".
    public func answer(_ request: String, choice: String?, answers: [[String]]?) {
        if phase == .live { answering.insert(request) }
        act(OutgoingMessage(.answer, id: request, choice: choice, answers: answers))
    }

    public func stop() { act(OutgoingMessage(.stop)) }

    /// - Parameter stopping: Also while the agent works or waits, or tasks run.
    public func restart(stopping: Bool = false) { act(OutgoingMessage(.restart, stop: stopping)) }

    public func setModel(_ id: String) { act(OutgoingMessage(.model, value: id)) }
    public func setMode(_ id: String) { act(OutgoingMessage(.mode, value: id)) }
    /// One of the current model's `efforts`.
    public func setEffort(_ effort: String) { act(OutgoingMessage(.effort, value: effort)) }
    public func stopTask(_ id: String) {
        if phase == .live { stopping.insert(id) }
        act(OutgoingMessage(.stopTask, id: id))
    }

    private func act(_ message: OutgoingMessage) {
        guard phase == .live else { return }
        refusal = nil
        connection.send(message)
    }

    // MARK: Asking for more

    public func loadEarlier() {
        guard phase == .live, hasEarlier, loadingBefore == nil, let first = items.first else { return }
        loadingBefore = first.id
        connection.send(OutgoingMessage(.older, before: first.id))
    }

    /// The item with all of its output, which the list has from then on too. Nil if the
    /// host does not answer.
    @discardableResult
    public func loadWhole(_ item: String) async -> Item? {
        guard case .full(let item) = await ask(OutgoingMessage(.open, id: item)) else { return nil }
        return item
    }

    /// The end of what a task has written. Nil if the host does not answer.
    public func output(of task: String) async -> String? {
        guard case .output(_, let text) = await ask(OutgoingMessage(.output, id: task)) else { return nil }
        return text
    }

    private func ask(_ question: OutgoingMessage) async -> IncomingMessage? {
        guard phase == .live else { return nil }
        let limit = Task {
            try await Task.sleep(for: patience)
            settle(question, with: nil)
        }
        defer { limit.cancel() }
        return await withCheckedContinuation {
            asking[question, default: []].append($0)
            connection.send(question)
        }
    }

    private func settle(_ question: OutgoingMessage, with answer: IncomingMessage?) {
        asking.removeValue(forKey: question)?.forEach { $0.resume(returning: answer) }
    }

    // MARK: Connection

    public func retryNow() {
        if isOpen { connection.retryNow() }
    }

    public func suspend() {
        isSuspended = true
        updateConnection()
    }

    public func resume() {
        isSuspended = false
        updateConnection()
    }

    /// The session has gone.
    public func end() {
        phase = .ended
        updateConnection()
    }

    private func updateConnection() {
        let shouldBeOpen = role != .closed && !isSuspended && phase != .ended
        guard shouldBeOpen != isOpen else { return }
        isOpen = shouldBeOpen
        if shouldBeOpen {
            connection.open()
        } else {
            connection.close()
            disconnected(phase == .ended ? .ended : unconnected)
        }
    }

    /// A program that was just started takes a moment to listen, which is no
    /// reason to speak of reconnecting.
    private var unconnected: Phase { state == nil ? .connecting : .reconnecting }

    private func disconnected(_ phase: Phase) {
        self.phase = phase
        sending = nil
        answering = []
        stopping = []
        lookedFor = []
        loadingBefore = nil
        for question in asking.keys { settle(question, with: nil) }
    }

    private func handle(_ event: ConversationEvent) {
        switch event {
        case .connecting, .open: break
        case .message(let message): receive(message)
        case .dropped: disconnected(unconnected)
        case .tooMany: disconnected(.tooMany)
        case .unauthorized:
            disconnected(unconnected)
            refresh()
        }
    }

    // MARK: Receiving

    private func receive(_ message: IncomingMessage) {
        switch message {
        case .state(let state, let items, let earlier):
            self.state = state
            stopping.formIntersection(state.runningTasks.map(\.id))
            let isFirst = phase != .live
            phase = .live
            if let items {
                settleSent(isFirst: isFirst, known: replaceItems(items, earlier: earlier))
            }
        case .item(let item):
            whole[item.id] = nil
            answering.remove(item.id)
            if let index = index(of: item.id) { items[index] = item } else { items.append(item) }
            found(item)
        case .text(let id, let text):
            if let index = index(of: id) { items[index].text += text }
        case .older(let older, let earlier):
            if loadingBefore == items.first?.id {
                items.insert(contentsOf: older, at: 0)
                hasEarlier = earlier
            }
            loadingBefore = nil
        case .full(let item):
            if let index = index(of: item.id) {
                items[index] = item
                whole[item.id] = item
            }
            found(item)
            settle(OutgoingMessage(.open, id: item.id), with: message)
        case .output(let task, _):
            settle(OutgoingMessage(.output, id: task), with: message)
        case .refused(let id, let reason):
            refused(id, reason)
        }
    }

    private func index(of id: String) -> Int? { items.lastIndex { $0.id == id } }

    /// Returns the ids of what was there that the new list would still have.
    private func replaceItems(_ latest: [Item], earlier: Bool) -> Set<Item.ID> {
        let latest = latest.map { item in
            guard item.isFinished, let known = whole[item.id], known.step?.state == item.step?.state else { return item }
            return known
        }
        // The host no longer tells of changes to the items before its latest.
        let older = items.prefix { $0.id != latest.first?.id }
        let known = Set(items.dropFirst(older.count).map(\.id))
        if !older.isEmpty, older.count < items.count, older.allSatisfy(\.isFinished) {
            items = older + latest
        } else {
            items = latest
            hasEarlier = earlier
        }
        return known
    }

    /// - Parameter isFirst: Later, a message is not looked for: if the host refuses it just
    ///   then, that has the same id as a look-up in vain, and its reason would be lost.
    private func settleSent(isFirst: Bool, known: Set<Item.ID>) {
        editDraft { draft in
            // What comes back goes before what is there.
            for id in draft.sent.map(\.id).reversed() {
                if let index = index(of: id) {
                    if id == sending { sending = nil }
                    draft.listed(items[index])
                } else if !hasEarlier || known.contains(id) {
                    draft.missing(id)
                } else if isFirst {
                    lookedFor.insert(id)
                    connection.send(OutgoingMessage(.open, id: id))
                }
            }
        }
    }

    private func found(_ item: Item) {
        lookedFor.remove(item.id)
        if item.id == sending { sending = nil }
        editDraft { $0.listed(item) }
    }

    private func refused(_ id: String, _ reason: String) {
        answering.remove(id)
        if lookedFor.remove(id) != nil { return editDraft { $0.missing(id) } }
        if id == loadingBefore {
            loadingBefore = nil
            return
        }
        // The host answers in turn, and nobody asks for the output of a task after stopping it.
        let output = OutgoingMessage(.output, id: id)
        if asking[output] != nil { return settle(output, with: nil) }
        let wasOpened = asking[OutgoingMessage(.open, id: id)] != nil
        settle(OutgoingMessage(.open, id: id), with: nil)
        // Of a task that ended before it could be stopped, or an answer nobody waits for any
        // more. With Codex a step that was opened can have the id of a task.
        if stopping.remove(id) == nil, !wasOpened, state?.tasks.contains(where: { $0.id == id }) == true { return }
        let outcome = index(of: id).flatMap { items[$0].request?.outcome }
        refusal = Refusal(id: id, reason: outcome == nil || outcome == "cancelled" ? reason : "Already answered")
        guard id == sending else { return editDraft { $0.missing(id) } }
        sending = nil
        editDraft { $0.refused(id) }
    }
}

extension Item {
    fileprivate var isFinished: Bool { !isWaiting && !unread && step?.state != .running }
}
