import Foundation

public enum HubEvent: Equatable, Sendable {
    case snapshot([StateEventFrame])
    case change(StateEventFrame)
}

/// Server-sent events, one byte at a time. `AsyncBytes.lines` can't be used: it
/// drops the blank lines that end each event.
struct EventParser {
    private var line: [UInt8] = []
    private var name = ""
    private var data = ""

    mutating func push(_ byte: UInt8) -> HubEvent? {
        guard byte == UInt8(ascii: "\n") else {
            line.append(byte)
            return nil
        }
        if line.last == UInt8(ascii: "\r") { line.removeLast() }
        let text = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)

        if text.isEmpty {
            defer { (name, data) = ("", "") }
            return event()
        }
        if text.hasPrefix("event: ") { name = String(text.dropFirst(7)) }
        if text.hasPrefix("data: ") { data = String(text.dropFirst(6)) }
        return nil
    }

    private func event() -> HubEvent? {
        let json = Data(data.utf8)
        return switch name {
        case "snapshot": (try? JSONDecoder().decode([StateEventFrame].self, from: json)).map(HubEvent.snapshot)
        case "state": (try? JSONDecoder().decode(StateEventFrame.self, from: json)).map(HubEvent.change)
        default: nil
        }
    }
}

/// The hub's live status feed, reopened whenever it drops.
@MainActor public final class EventStream {
    private let client: HubClient
    private let silence: TimeInterval
    private let retry: Retry
    private let onEvent: (HubEvent) -> Void
    private let onConnected: (Bool) -> Void
    private let onUnauthorized: () -> Void

    private var isBackground = false
    private var current: Task<Void, Never>?
    private var outgoing: Task<Void, Never>?

    /// - Parameter silence: The hub pings every 25 seconds, so a longer silence
    ///   means the connection is dead.
    public init(
        client: HubClient, silence: TimeInterval = 60, delay: @escaping (Int) -> Duration = backoff,
        onEvent: @escaping (HubEvent) -> Void, onConnected: @escaping (Bool) -> Void,
        onUnauthorized: @escaping () -> Void
    ) {
        self.client = client
        self.silence = silence
        retry = Retry(delay: delay)
        self.onEvent = onEvent
        self.onConnected = onConnected
        self.onUnauthorized = onUnauthorized
    }

    /// The hub sends push notifications only while no foreground stream is open.
    /// Changing `background` keeps the old stream until the new one is open.
    public func start(background: Bool) {
        if current != nil {
            guard background != isBackground else { return }
            outgoing?.cancel()
            outgoing = current
        }
        isBackground = background
        current = Task { await run(background: background) }
    }

    public func stop() {
        current?.cancel()
        outgoing?.cancel()
        current = nil
        outgoing = nil
    }

    public func retryNow() { retry.skip() }

    private func run(background: Bool) async {
        while !Task.isCancelled {
            do {
                try await listen(background: background)
            } catch HubError.unauthorized {
                await client.forgetToken()
                guard !Task.isCancelled else { return }
                stop()
                onUnauthorized()
                return
            } catch {}
            guard !Task.isCancelled else { return }
            onConnected(false)
            await retry.pause()
        }
    }

    private func listen(background: Bool) async throws {
        var request = try await client.request(path: ["events"], query: background ? ["background": "1"] : [:])
        request.timeoutInterval = silence
        let (bytes, response) = try await client.session.bytes(for: request)
        try HubClient.check(response as! HTTPURLResponse, Data())
        guard !Task.isCancelled else { return }

        retry.succeeded()
        onConnected(true)
        outgoing?.cancel()
        outgoing = nil

        var parser = EventParser()
        for try await byte in bytes {
            if let event = parser.push(byte) { onEvent(event) }
        }
    }
}
