import Foundation
import Observation

/// Where a session's output is drawn.
@MainActor public protocol TerminalSurface: AnyObject {
    func reset()
    func feed(_ data: Data)
    func setGrid(_ size: GridSize)
    var applicationCursor: Bool { get }
    var bracketedPaste: Bool { get }
}

/// One open pane: its connection, its size, and the way in for keys and text.
@MainActor @Observable public final class TerminalSession {
    public enum Phase: Sendable {
        case connecting, live, reconnecting, tooMany, ended
    }

    public enum Role: Sendable {
        /// The one being typed into.
        case active
        /// On screen beside the active one.
        case visible
        /// On screen as a preview, which neither types nor resizes.
        case watching
        /// Off screen, connected so it opens at once.
        case warm
        case closed

        fileprivate var resizes: Bool { self == .active || self == .visible }
        fileprivate var takesInput: Bool { resizes }
    }

    public let ref: PaneRef
    public private(set) var phase = Phase.connecting
    public var ctrlArmed = false
    public private(set) var shownSize: GridSize?
    /// The screen shows what the session shows now, not what it did before the
    /// connection dropped.
    public var isDrawn: Bool { phase == .live && !needsReset }
    /// Goes up with everything drawn, for whoever shows the text another way.
    public private(set) var revision = 0

    public var role = Role.closed {
        didSet { if role != oldValue { roleChanged() } }
    }

    @ObservationIgnored public var surface: (any TerminalSurface)? {
        didSet {
            if let shownSize { surface?.setGrid(shownSize) }
            if missedOutput, isOpen {
                missedOutput = false
                connection.reconnect()
            }
        }
    }

    @ObservationIgnored private let connection: any TerminalConnecting
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private let redraw: Duration
    @ObservationIgnored private let snapshot: () async throws -> Data
    @ObservationIgnored private let refresh: () -> Void
    @ObservationIgnored private let onState: (StateEventFrame) -> Void

    @ObservationIgnored private var sizes = SizeNegotiator(pane: nil)
    @ObservationIgnored private var paneCount = 1
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var isOpen = false
    /// What is typed while a new connection takes the size. Nil at other times.
    @ObservationIgnored private var held: [[UInt8]]?
    /// Set until the first output of a connection, which repeats the whole screen.
    private var needsReset = true
    @ObservationIgnored private var waiting = Data()
    /// Output is not kept while there is nowhere to draw it, or a busy session
    /// that is never looked at would fill the memory.
    @ObservationIgnored private var missedOutput = false
    @ObservationIgnored private var flushing: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var repainting: Task<Void, Never>?
    /// Output since a repaint was asked for, which its picture may lack.
    @ObservationIgnored private var sinceRepaint = Data()

    /// - Parameters:
    ///   - snapshot: The pane's screen as it is now.
    ///   - refresh: Asks for a fresh listing of this pane's server.
    ///   - onState: Status that arrives over the active terminal, ahead of the
    ///     event stream.
    public init(
        ref: PaneRef, connection: any TerminalConnecting,
        settle: Duration = .milliseconds(150), redraw: Duration = .milliseconds(100),
        snapshot: @escaping () async throws -> Data, refresh: @escaping () -> Void,
        onState: @escaping (StateEventFrame) -> Void
    ) {
        self.ref = ref
        self.connection = connection
        self.settle = settle
        self.redraw = redraw
        self.snapshot = snapshot
        self.refresh = refresh
        self.onState = onState
        connection.onEvent = { [weak self] in self?.handle($0) }
    }

    // MARK: Input

    /// The phase stays live while suspended.
    private var isConnected: Bool { phase == .live && isOpen }

    public func press(_ key: TerminalKey) {
        send([bytes(for: key, applicationCursor: surface?.applicationCursor ?? false)])
    }

    public func type(_ text: String) {
        if ctrlArmed {
            ctrlArmed = false
            send([controlBytes(for: text)])
        } else {
            send([Array(text.utf8)])
        }
    }

    /// Bytes the terminal view has already encoded: hardware keys, composed text
    /// and mouse reports.
    public func write(_ bytes: [UInt8]) {
        // It names a place in the picture as it is now, so it can't wait for the new size.
        if isMouseReport(bytes) {
            if role.takesInput, phase != .ended { connection.send([bytes]) }
        } else if ctrlArmed, let first = bytes.first, first >= 0x20, let text = String(validating: bytes, as: UTF8.self) {
            type(text)
        } else {
            send([bytes])
        }
    }

    public func sendText(_ text: String) {
        send(textFrames(text, bracketedPaste: surface?.bracketedPaste ?? false))
    }

    /// Types the path of a file that was sent to this session, which may be off screen
    /// by now. False without a connection, which would lose it.
    func typePath(_ path: String) -> Bool {
        guard isConnected || held != nil else { return false }
        transmit(textFrames(path + " ", bracketedPaste: surface?.bracketedPaste ?? false))
        return true
    }

    /// The one key a watched session takes.
    public func answer(_ key: AnswerKey) {
        guard isDrawn else { return }
        connection.send([key.bytes(applicationCursor: surface?.applicationCursor ?? false)])
    }

    private func send(_ frames: [[UInt8]]) {
        guard role.takesInput, phase != .ended else { return }
        use()
        transmit(frames)
    }

    private func transmit(_ frames: [[UInt8]]) {
        if held == nil { connection.send(frames) } else { held? += frames }
    }

    // MARK: Connection

    public func retryNow() {
        if isOpen { connection.retryNow() }
    }

    /// Closes the connection and with it any claim on the size.
    public func suspend() {
        isSuspended = true
        updateConnection()
    }

    public func resume() {
        isSuspended = false
        updateConnection()
    }

    public func end() {
        phase = .ended
        updateConnection()
        flush()
    }

    private func updateConnection() {
        let shouldBeOpen = role != .closed && !isSuspended && phase != .ended
        guard shouldBeOpen != isOpen else { return }
        isOpen = shouldBeOpen
        held = nil
        if shouldBeOpen {
            connection.open()
        } else {
            connection.close()
            sizes.connected(now: Date())
        }
    }

    private func roleChanged() {
        updateConnection()
        if role != .active { sizes.unclaim() }
        if isOpen, !role.resizes, sizes.sent != nil {
            // tmux takes a size back only when the connection that sent it ends.
            connection.reconnect()
            // The connection says so itself only a moment later.
            handle(.connecting)
        }
        if role == .active { flush() }
        if !role.resizes {
            settling?.cancel()
            sizes.wanted = nil
        }
        updateSize(reported: false)
    }

    private func handle(_ event: ConnectionEvent) {
        guard phase != .ended else { return }
        switch event {
        case .connecting:
            if phase == .live { phase = .reconnecting }
        case .open:
            phase = .live
            needsReset = true
            waiting = Data()
            missedOutput = false
            repainting?.cancel()
            repainting = nil
            sizes.connected(now: Date())
            // A listing asked for now could be answered before tmux has applied a
            // size sent in the same moment.
            let hasResized = updateSize(reported: false)
            if let held { connection.send(held) }
            held = nil
            if !hasResized { refresh() }
        case .message(.output) where surface == nil:
            missedOutput = true
        case .message(.output(let data)):
            waiting += data
            if repainting != nil { sinceRepaint += data }
            if role == .active { flush() } else { flushSoon() }
        case .message(.state(let frame)):
            if role == .active { onState(frame) }
        case .dropped:
            held = nil
            phase = .reconnecting
        case .tooMany:
            held = nil
            phase = .tooMany
        case .unauthorized:
            held = nil
            phase = .reconnecting
            refresh()
        }
    }

    // MARK: Drawing

    private func flushSoon() {
        guard flushing == nil else { return }
        flushing = Task { [redraw] in
            try? await Task.sleep(for: redraw)
            if !Task.isCancelled { flush() }
        }
    }

    private func flush() {
        flushing?.cancel()
        flushing = nil
        guard let surface, !waiting.isEmpty else { return }
        if needsReset {
            needsReset = false
            surface.reset()
            updateSize(reported: false)
        }
        surface.feed(waiting)
        revision += 1
        waiting = Data()
    }

    // MARK: Size

    /// The size that fits the view now. A preview's is not wanted, not even once
    /// the session moves to a larger view.
    public func setWanted(_ size: GridSize) {
        settling?.cancel()
        guard role.resizes else { return }
        settling = Task { [settle] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else { return }
            sizes.wanted = size
            updateSize(reported: false)
        }
    }

    /// The owner has opened this session, clicked it, typed into it or come back to it, so
    /// it takes the size from the device that has it. Nothing else may, or two devices side
    /// by side would fight over it.
    public func use() {
        guard role == .active, isOpen else { return }
        sizes.claim()
        updateSize(reported: false)
    }

    public func reported(_ row: SessionRow, requestedAt: Date) {
        paneCount = row.paneCount
        sizes.reported(pane: row.pane.size, sizedBy: row.session.sizedBy ?? 0, requestedAt: requestedAt)
        updateSize(reported: true)
    }

    /// Returns whether a size was sent.
    @discardableResult
    private func updateSize(reported: Bool) -> Bool {
        sizes.mayResize = role.resizes && paneCount == 1
        if isOpen, sizes.borrows() {
            held = []
            connection.reconnect()
            // The connection says so itself only a moment later.
            handle(.connecting)
        }
        let resize = isConnected ? sizes.takeResize(now: Date()) : nil
        if let resize { connection.resize(resize) }

        // The old picture keeps its size until there is a new one.
        if let shown = sizes.shown, shown != shownSize, !needsReset || revision == 0 {
            shownSize = shown
            surface?.setGrid(shown)
            // Output for the new size arrived while still drawing at the old one.
            if reported, resize == nil, !needsReset { repaint() }
        }
        return resize != nil
    }

    /// Reads the screen over a second connection. Reopening this one would give
    /// up its place in line for the size.
    public func repaint() {
        guard phase == .live else { return }
        repainting?.cancel()
        sinceRepaint = Data()
        repainting = Task {
            let screen = try? await snapshot()
            guard !Task.isCancelled else { return }
            repainting = nil
            guard let screen else { return }
            // Some of it may be drawn twice. Lost output would never be drawn.
            waiting = screen + sinceRepaint
            needsReset = true
            flush()
        }
    }
}
