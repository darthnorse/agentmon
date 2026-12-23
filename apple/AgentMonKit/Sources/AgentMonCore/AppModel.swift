import Foundation
import Network
import Observation

/// Signing in, and everything that runs while signed in.
@MainActor @Observable public final class AppModel {
    public enum Phase: Sendable {
        case launching, signedOut, mustChangePassword, ready
    }

    public private(set) var phase = Phase.launching
    public private(set) var hubAddress: String
    public let states = SessionStates()
    /// Nil while signed out.
    public private(set) var fleet: Fleet?
    public private(set) var current: TerminalSession?

    @ObservationIgnored private var client: HubClient?
    @ObservationIgnored private var stream: EventStream?
    @ObservationIgnored private var network: NWPathMonitor?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let allowLocalHTTP: Bool
    @ObservationIgnored private let configuration: URLSessionConfiguration
    @ObservationIgnored private let makeTokens: (HubAddress) -> any TokenStore
    @ObservationIgnored private let makeConnection: @MainActor (PaneRef, HubClient) -> any TerminalConnecting

    private static let addressKey = "hubAddress"

    public init(
        defaults: UserDefaults = .standard, allowLocalHTTP: Bool = AppModel.isDebugBuild,
        configuration: URLSessionConfiguration = .ephemeral,
        makeTokens: @escaping (HubAddress) -> any TokenStore = { KeychainTokenStore(address: $0) },
        makeConnection: @escaping @MainActor (PaneRef, HubClient) -> any TerminalConnecting = {
            TerminalConnection(ref: $0, client: $1)
        }
    ) {
        self.defaults = defaults
        self.allowLocalHTTP = allowLocalHTTP
        self.configuration = configuration
        self.makeTokens = makeTokens
        self.makeConnection = makeConnection
        hubAddress = defaults.string(forKey: Self.addressKey) ?? ""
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
        guard let client = try? makeClient(hubAddress), await client.isSignedIn else {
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
        hubAddress = client.address.url.absoluteString
        defaults.set(hubAddress, forKey: Self.addressKey)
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
        if info.mustChangePassword { phase = .mustChangePassword } else { start() }
    }

    private func start() {
        guard let client else { return }
        let fleet = Fleet(client: client)
        fleet.onUnauthorized = { [weak self] in self?.signedOut() }
        fleet.onListed = { [weak self] in self?.updateFocus() }
        self.fleet = fleet
        stream = EventStream(
            client: client,
            onEvent: { [weak self] in self?.receive($0) },
            onConnected: { [weak self] in self?.states.isConnected = $0 },
            onUnauthorized: { [weak self] in self?.signedOut() })
        phase = .ready
        enteredForeground()

        let network = NWPathMonitor()
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.retryNow() }
        }
        network.start(queue: .main)
        self.network = network
    }

    private func signedOut() {
        closeCurrent()
        stream?.stop()
        fleet?.stop()
        network?.cancel()
        (stream, fleet, network, client) = (nil, nil, nil, nil)
        states.reset()
        phase = .signedOut
    }

    // MARK: Lifecycle

    /// Closing the terminals gives their sizes back to other devices.
    public func enteredBackground() {
        current?.suspend()
        stream?.stop()
        fleet?.stop()
    }

    public func enteredForeground() {
        stream?.start(background: false)
        fleet?.start()
        current?.resume()
    }

    /// For the Mac, which keeps running behind other apps. The hub sends push
    /// notifications to other devices only while nothing here is in front.
    public func isInFront(_ inFront: Bool) {
        stream?.start(background: !inFront)
        if inFront { retryNow() }
    }

    private func retryNow() {
        stream?.retryNow()
        current?.retryNow()
        if let fleet { Task { await fleet.refresh() } }
    }

    // MARK: Sessions

    public func open(_ ref: PaneRef) {
        guard let client, let fleet else { return }
        closeCurrent()
        let session = TerminalSession(
            ref: ref, connection: makeConnection(ref, client),
            snapshot: { try await TerminalConnection.snapshot(of: ref, client: client) },
            refresh: { [weak fleet] in Task { await fleet?.refresh(serverID: ref.serverID) } },
            onState: { [weak self] in self?.receive(.change($0)) })
        fleet.track(session)
        session.role = .active
        current = session
        updateFocus()
    }

    public func closeCurrent() {
        guard let session = current else { return }
        session.role = .closed
        fleet?.untrack(session.ref)
        current = nil
        updateFocus()
    }

    func receive(_ event: HubEvent) {
        states.apply(event)
        // The hub knows only what it was told: a session that finishes while in
        // view still counts as unseen on other devices.
        if case .change(let frame) = event, frame.state == .done, frame.key == focus { postSeen(frame.key) }
    }

    @ObservationIgnored private var focus: SessionKey?

    /// Status is kept by session name, so a rename moves the focus along.
    private func updateFocus() {
        let key = current.flatMap { fleet?.row(for: $0.ref)?.key }
        guard key != focus else { return }
        focus = key
        states.focus(key)
        if let key {
            states.markSeen(key)
            postSeen(key)
        }
    }

    private func postSeen(_ key: SessionKey) {
        guard let client else { return }
        Task { try? await client.markSeen(key) }
    }
}
