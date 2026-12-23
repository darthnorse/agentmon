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

    // Either can change before there is anything to stop or start.
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var client: HubClient?
    @ObservationIgnored private var stream: EventStream?
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private let allowLocalHTTP: Bool
    @ObservationIgnored private let configuration: URLSessionConfiguration
    @ObservationIgnored private let makeTokens: (HubAddress) -> any TokenStore
    @ObservationIgnored private let makeConnection: @MainActor (PaneRef, HubClient) -> any TerminalConnecting

    public init(
        settings: Settings = Settings(), allowLocalHTTP: Bool = AppModel.isDebugBuild,
        configuration: URLSessionConfiguration = .ephemeral,
        makeTokens: @escaping (HubAddress) -> any TokenStore = { KeychainTokenStore(address: $0) },
        makeConnection: @escaping @MainActor (PaneRef, HubClient) -> any TerminalConnecting = {
            TerminalConnection(ref: $0, client: $1)
        }
    ) {
        self.settings = settings
        self.allowLocalHTTP = allowLocalHTTP
        self.configuration = configuration
        self.makeTokens = makeTokens
        self.makeConnection = makeConnection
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
        settings.hubAddress = client.address.url.absoluteString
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
        fleet.onUnauthorized = { [weak self] in self?.signedOut() }
        self.fleet = fleet
        workspace = Workspace(fleet: fleet, states: states, settings: settings) { [unowned self] in
            makeSession($0, client: client, fleet: fleet)
        } onSeen: { key in
            Task { try? await client.markSeen(key) }
        }
        stream = EventStream(
            client: client,
            onEvent: { [weak self] in self?.receive($0) },
            onConnected: { [weak self] in self?.states.isConnected = $0 },
            onUnauthorized: { [weak self] in self?.signedOut() })
        phase = .ready
        workspace?.isInFront = isInFront
        if isSuspended { workspace?.suspend() } else { connect() }

        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.retryNow() }
        }
        network.start(queue: .main)
        self.network = network
    }

    private func signedOut() {
        workspace?.closeAll()
        stream?.stop()
        fleet?.stop()
        network?.cancel()
        (stream, workspace, fleet, network, client) = (nil, nil, nil, nil, nil)
        states.reset()
        phase = .signedOut
    }

    // MARK: Lifecycle

    /// Closing the terminals gives their sizes back to other devices.
    public func enteredBackground() {
        isSuspended = true
        workspace?.suspend()
        stream?.stop()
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

    // MARK: Sessions

    private func makeSession(_ ref: PaneRef, client: HubClient, fleet: Fleet) -> TerminalSession {
        TerminalSession(
            ref: ref, connection: makeConnection(ref, client),
            snapshot: { try await TerminalConnection.snapshot(of: ref, client: client) },
            refresh: { [weak fleet] in Task { await fleet?.refresh(serverID: ref.serverID) } },
            onState: { [weak self] in self?.receive(.change($0)) })
    }

    func receive(_ event: HubEvent) {
        states.apply(event)
        let frames = switch event {
        case .change(let frame): [frame]
        case .snapshot(let frames): frames
        }
        // The hub knows only what it was told: a session that finishes while in
        // view still counts as unseen on other devices.
        if let client, let focused = states.focused,
            frames.contains(where: { $0.key == focused && $0.state == .done }) {
            states.markSeen(focused)
            Task { try? await client.markSeen(focused) }
        }
    }
}
