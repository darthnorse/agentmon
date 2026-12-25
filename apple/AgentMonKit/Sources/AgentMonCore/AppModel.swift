import Foundation
import Network
import Observation

/// Signing in, and everything that runs while signed in.
@MainActor @Observable public final class AppModel {
    public enum Phase: Sendable {
        case launching, signedOut, mustChangePassword, ready
    }

    public private(set) var phase = Phase.launching
    public let settings: Settings
    public let states = SessionStates()
    /// Nil while signed out.
    public private(set) var fleet: Fleet?
    /// Nil while signed out.
    public private(set) var workspace: Workspace?
    /// Shown in the app. A new one takes the place of the last.
    public private(set) var banner: SessionAlert?
    /// Called instead while the app is behind other apps.
    @ObservationIgnored public var onNotification: ((SessionAlert) -> Void)?

    // Either can change before there is anything to stop or start.
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var client: HubClient?
    @ObservationIgnored private var stream: EventStream?
    @ObservationIgnored private var network: NWPathMonitor?
    /// Kept from an expired sign-in for the next one. The hub forgets every sign-in
    /// when it restarts.
    @ObservationIgnored private var drafts: [PaneRef: Draft] = [:]
    @ObservationIgnored private let allowLocalHTTP: Bool
    @ObservationIgnored private let configuration: URLSessionConfiguration
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let makeTokens: (HubAddress) -> any TokenStore
    @ObservationIgnored private let makeConnection: @MainActor (PaneRef, HubClient) -> any TerminalConnecting
    @ObservationIgnored private let makeConversation: @MainActor (PaneRef, HubClient) -> any ConversationConnecting

    /// - Parameter patience: How long `connectedConversation` waits.
    public init(
        settings: Settings = Settings(), allowLocalHTTP: Bool = AppModel.isDebugBuild,
        configuration: URLSessionConfiguration = .ephemeral, patience: Duration = .seconds(10),
        makeTokens: @escaping (HubAddress) -> any TokenStore = { KeychainTokenStore(address: $0) },
        makeConnection: @escaping @MainActor (PaneRef, HubClient) -> any TerminalConnecting = {
            TerminalConnection(ref: $0, client: $1)
        },
        makeConversation: @escaping @MainActor (PaneRef, HubClient) -> any ConversationConnecting = {
            ConversationConnection(ref: $0, client: $1)
        }
    ) {
        self.settings = settings
        self.allowLocalHTTP = allowLocalHTTP
        self.configuration = configuration
        self.patience = patience
        self.makeTokens = makeTokens
        self.makeConnection = makeConnection
        self.makeConversation = makeConversation
        states.onAlert = { [weak self] in self?.alert($0, $1) }
    }

    /// The local test hub has no certificate.
    public nonisolated static var isDebugBuild: Bool {
        #if DEBUG
            true
        #else
            false
        #endif
    }

    // MARK: Sign-in

    public func launch() async {
        guard phase == .launching else { return }
        guard let client = try? makeClient(settings.hubAddress), await client.isSignedIn else {
            phase = .signedOut
            return
        }
        self.client = client
        do {
            enter(try await client.me())
        } catch HubError.unauthorized {
            signedOut()
        } catch {
            start()
        }
    }

    public func signIn(address: String, username: String, password: String) async throws {
        let client = try makeClient(address)
        let info = try await client.login(username: username, password: password)
        self.client = client
        let address = client.address.url.absoluteString
        if address != settings.hubAddress {
            settings.openPanes = []
            settings.conversationPanes = []
            drafts = [:]
        }
        settings.hubAddress = address
        enter(info)
    }

    public func changePassword(current: String, new: String) async throws {
        try await client?.changePassword(current: current, new: new)
        if phase == .mustChangePassword { start() }
    }

    public func signOut() async {
        let client = client
        signedOut()
        try? await client?.logout()
    }

    private func makeClient(_ address: String) throws -> HubClient {
        let address = try HubAddress(userInput: address, allowLocalHTTP: allowLocalHTTP)
        return HubClient(address: address, tokens: makeTokens(address), configuration: configuration)
    }

    private func enter(_ info: SessionInfo) {
        if info.mustChangePassword == true { phase = .mustChangePassword } else { start() }
    }

    private func start() {
        guard let client else { return }
        let fleet = Fleet(client: client)
        fleet.onUnauthorized = { [weak self] in self?.expired(client) }
        self.fleet = fleet
        workspace = Workspace(client: client, fleet: fleet, states: states, settings: settings) { [unowned self] in
            makeTerminal($0, client: client, fleet: fleet)
        } makeConversation: { [unowned self] in
            makeConversation($0, client: client, fleet: fleet)
        } onSeen: { [weak self] in
            self?.markSeen($0)
        }
        stream = EventStream(
            client: client,
            onEvent: { [weak self] in self?.receive($0) },
            onConnected: { [weak self] in self?.states.isConnected = $0 },
            onUnauthorized: { [weak self] in self?.expired(client) })
        phase = .ready
        workspace?.drafts = drafts
        drafts = [:]
        workspace?.isInFront = isInFront
        if !isSuspended { connect() }

        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.retryNow() }
        }
        network.start(queue: .main)
        self.network = network
    }

    /// A refusal can arrive after a newer sign-in.
    private func expired(_ client: HubClient) {
        guard client === self.client else { return }
        if let workspace { swap(&drafts, &workspace.drafts) }
        signedOut()
    }

    private func signedOut() {
        workspace?.closeAll()
        stream?.stop()
        fleet?.stop()
        network?.cancel()
        (stream, workspace, fleet, network, client) = (nil, nil, nil, nil, nil)
        states.reset()
        banner = nil
        phase = .signedOut
    }

    // MARK: Lifecycle

    /// Closing the terminals gives their sizes back to other devices.
    public func enteredBackground() {
        isSuspended = true
        workspace?.suspend()
        stream?.stop()
        states.isConnected = false
        fleet?.stop()
    }

    public func enteredForeground() {
        isSuspended = false
        connect()
    }

    /// For the Mac, which keeps running behind other apps. The hub sends push
    /// notifications to other devices only while nothing here is in front.
    public func isInFront(_ isInFront: Bool) {
        self.isInFront = isInFront
        workspace?.isInFront = isInFront
        stream?.start(background: !isInFront)
        if isInFront { retryNow() }
    }

    private func connect() {
        stream?.start(background: !isInFront)
        fleet?.start()
        workspace?.resume()
    }

    private func retryNow() {
        guard !isSuspended else { return }
        stream?.retryNow()
        workspace?.retryNow()
        if let fleet { Task { await fleet.refresh() } }
    }

    // MARK: Alerts

    private func alert(_ key: SessionKey, _ state: SessionState) {
        let host = fleet?.servers.first { $0.id == key.serverID }?.name ?? ""
        let alert = SessionAlert(key: key, state: state, host: host)
        if isInFront { banner = alert } else { onNotification?(alert) }
    }

    public func dismissBanner() { banner = nil }

    // MARK: Sessions

    public func open(_ key: SessionKey) async {
        if banner?.key == key { banner = nil }
        // Too new to have been listed yet, or the app has only just started.
        if let fleet, row(for: key) == nil {
            if fleet.servers.isEmpty { await fleet.refreshServers() }
            await fleet.refresh(serverID: key.serverID)
        }
        if let row = row(for: key) { workspace?.openSession(row.ref) }
    }

    /// - Returns: What to open.
    public func createSession(name: String, as new: NewSession) async throws -> SessionKey {
        func given(_ text: String) -> String? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        let serverID = new.server?.id ?? ""
        let session = try await manage {
            try await $0.createSession(
                serverID: serverID, name: name, cwd: given(new.folder),
                command: new.agent == nil ? given(new.command) : nil, agent: new.agent, skipChecks: new.skipsChecks)
        }
        new.remember(in: settings)
        // The list may still hold an ended session of the same name.
        await fleet?.refresh(serverID: serverID)
        return SessionKey(serverID: serverID, target: session.target, session: session.name)
    }

    public func rename(_ key: SessionKey, to name: String) async throws {
        _ = try await manage { try await $0.renameSession(key, to: name) }
        await fleet?.refresh(serverID: key.serverID)
    }

    /// Opens the tab of a conversation that is not connected, and waits for it: only then
    /// is it known what the agent does. Nil if it is closed or switched meanwhile.
    public func connectedConversation(_ ref: PaneRef) async throws -> ConversationSession? {
        if workspace?.conversation(for: ref)?.phase != .live {
            workspace?.openSession(ref)
            workspace?.openConversation(ref)?.retryNow()
        }
        let deadline = ContinuousClock.now + patience
        while let session = workspace?.openConversation(ref) {
            if session.phase == .live { return session }
            guard ContinuousClock.now < deadline else { throw NotConnected() }
            try await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    /// Goes on with the session in another view, or starts its conversation again.
    /// - Parameter stop: Also while the agent works or waits, tasks run or messages are
    ///   unread. Else the host refuses.
    public func show(_ row: SessionRow, as choice: ViewChoice, stop: Bool) async throws {
        let conversation = workspace?.openConversation(row.ref)
        if choice == .restart, let conversation, conversation.items.contains(where: \.unread) {
            // Only this way does the host send them after the restart.
            guard conversation.phase == .live else { throw NotConnected() }
            return conversation.restart(stopping: stop)
        }

        var failure: (any Error)?
        do {
            try await manage { try await $0.setView(row.key, conversation: choice != .terminal, stop: stop) }
        } catch { failure = error }
        let isListed = (try? await fleet?.list(serverID: row.server.id)) != nil
        // Until now the agent could read them, and others could be sent.
        let unread = conversation?.items.filter(\.unread) ?? []
        guard let now = fleet?.row(for: row.ref) else {
            if let failure { throw failure }
            return
        }

        let isTerminal = now.pane.conversation == nil
        let isRefused = if case .rejected(status: 409, _) = failure as? HubError { true } else { false }
        // After anything but a refusal the host can still be switching.
        if choice == .terminal, stop, !unread.isEmpty, isTerminal || !isListed || !isRefused {
            workspace?.drafts[row.ref, default: Draft()].takeBack(unread)
        }
        if let failure, choice == .restart || isTerminal != (choice == .terminal) { throw failure }
        if workspace?.active == row.ref { workspace?.useActive() }
    }

    /// Ends the session for every device.
    public func kill(_ row: SessionRow) async throws {
        // Its panes can leave the list before the hub has answered.
        let refs = workspace.map { Set($0.open).union($0.drafts.keys) }?.filter { $0 == row.ref || fleet?.row(for: $0)?.key == row.key }
        try await manage { try await $0.killSession(row.key) }
        for ref in refs ?? [] { workspace?.killed(ref) }
        await fleet?.refresh(serverID: row.server.id)
    }

    private func manage<Value: Sendable>(_ work: (HubClient) async throws -> Value) async throws -> Value {
        guard let client else { throw HubError.unauthorized }
        do {
            return try await work(client)
        } catch HubError.unauthorized {
            expired(client)
            throw HubError.unauthorized
        }
    }

    private func row(for key: SessionKey) -> SessionRow? { fleet?.rows.first { $0.key == key } }

    private func makeTerminal(_ ref: PaneRef, client: HubClient, fleet: Fleet) -> TerminalSession {
        let session = TerminalSession(
            ref: ref, connection: makeConnection(ref, client),
            snapshot: { try await TerminalConnection.snapshot(of: ref, client: client) },
            refresh: { [weak fleet] in Task { await fleet?.refresh(serverID: ref.serverID) } },
            onState: { [weak self] in self?.receive(.change($0)) })
        if isSuspended { session.suspend() }
        return session
    }

    private func makeConversation(_ ref: PaneRef, client: HubClient, fleet: Fleet) -> ConversationSession {
        let session = ConversationSession(
            ref: ref, connection: makeConversation(ref, client),
            refresh: { [weak fleet] in Task { await fleet?.refresh(serverID: ref.serverID) } })
        if isSuspended { session.suspend() }
        return session
    }

    func receive(_ event: HubEvent) {
        states.alertOnDone = settings.alertOnDone
        states.apply(event)
        let frames = switch event {
        case .change(let frame): [frame]
        case .snapshot(let frames): frames
        }
        // The hub knows only what it was told: a session that finishes while in
        // view still counts as unseen on other devices.
        if let focused = states.focused, frames.contains(where: { $0.key == focused && $0.state == .done }) {
            markSeen(focused)
        }
    }

    private func markSeen(_ key: SessionKey) {
        states.markSeen(key)
        if let client { Task { try? await client.markSeen(key) } }
    }
}

private struct NotConnected: LocalizedError {
    let errorDescription: String? = "This conversation is not connected right now."
}
