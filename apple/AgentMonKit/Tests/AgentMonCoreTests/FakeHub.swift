import CryptoKit
import Foundation
import Network
import Synchronization

@testable import AgentMonCore
import TestSupport

/// A hub on localhost speaking just enough HTTP for event streams and terminals.
final class FakeHub: Sendable {
    enum Answer: Sendable {
        case refuse(Int)
        case accept
        /// Never answers.
        case ignore
        /// Answers once released: with this status, or by accepting if it is nil.
        case hold(Int?)
    }

    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
    }

    let address: HubAddress
    private let listener: NWListener
    private let connections: AsyncStream<FakeConnection>
    private let journal: Journal
    private let held = Held()

    private final class Journal: Sendable {
        private let state: Mutex<(answers: [Answer], requests: [Request])>

        init(_ answers: [Answer]) { state = Mutex((answers, [])) }

        var requests: [Request] { state.withLock { $0.requests } }

        func answer(_ request: Request) -> Answer {
            state.withLock {
                $0.requests.append(request)
                return $0.answers.isEmpty ? .accept : $0.answers.removeFirst()
            }
        }
    }

    private final class Held: Sendable {
        private let answers = Mutex<[@Sendable () -> Void]>([])
        func add(_ answer: @escaping @Sendable () -> Void) { answers.withLock { $0.append(answer) } }
        func release() { answers.withLock { answers in defer { answers = [] }; return answers }.forEach { $0() } }
    }

    func releaseHeld() { held.release() }

    /// Answers are used in order, then every request is accepted.
    convenience init(_ answers: Answer...) async throws { try await self.init(answers: answers) }

    init(answers: [Answer]) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters)
        let (connections, arrived) = AsyncStream.makeStream(of: FakeConnection.self)
        let queue = DispatchQueue(label: "fake-hub")
        let (ready, isReady) = AsyncStream.makeStream(of: Void.self)
        listener.stateUpdateHandler = { if case .ready = $0 { isReady.finish() } }

        self.listener = listener
        self.connections = connections
        let journal = Journal(answers)
        self.journal = journal
        let hold: @Sendable (@escaping @Sendable () -> Void) -> Void = { [held] answer in held.add(answer) }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            FakeConnection.readHead(connection) { request in
                @Sendable func refuse(_ status: Int) {
                    let head = "HTTP/1.1 \(status) Refused\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
                @Sendable func accept() { arrived.yield(FakeConnection(connection, request)) }
                switch journal.answer(request) {
                case .refuse(let status): refuse(status)
                case .ignore: break
                case .accept: accept()
                case .hold(let status): hold { if let status { refuse(status) } else { accept() } }
                }
            }
        }
        listener.start(queue: queue)
        for await _ in ready {}
        address = try HubAddress(userInput: "http://127.0.0.1:\(listener.port!.rawValue)", allowLocalHTTP: true)
    }

    var requests: [Request] { journal.requests }

    func client(token: String? = "T0") -> HubClient {
        HubClient(address: address, tokens: MemoryTokenStore(token))
    }

    func nextConnection() async throws -> FakeConnection {
        try await within(.seconds(5)) {
            for await connection in self.connections { return connection }
            throw CancellationError()
        }
    }

    func stop() { listener.cancel() }
}

final class FakeConnection: Sendable {
    enum Frame: Equatable, Sendable {
        case text(String)
        case binary([UInt8])
    }

    let request: FakeHub.Request
    private let connection: NWConnection
    private let state = Mutex<(frames: [Frame], closed: Bool, answersPings: Bool)>(([], false, true))

    fileprivate init(_ connection: NWConnection, _ request: FakeHub.Request) {
        self.connection = connection
        self.request = request
        if let key = request.headers["sec-websocket-key"] {
            let digest = Insecure.SHA1.hash(data: Data("\(key)258EAFA5-E914-47DA-95CA-C5AB0DC85B11".utf8))
            send("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Accept: \(Data(digest).base64EncodedString())\r\n\r\n")
            readFrame()
        } else {
            // URLSession reports a response only once its body starts. The real hub
            // always starts with a snapshot.
            send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n: ping\n\n")
            waitForClose()
        }
    }

    var frames: [Frame] { state.withLock { $0.frames } }
    var isClosed: Bool { state.withLock { $0.closed } }

    func ignorePings() { state.withLock { $0.answersPings = false } }

    func send(_ text: String) { send(Data(text.utf8)) }
    func sendText(_ text: String) { sendFrame(0x1, Data(text.utf8)) }
    func sendBinary(_ data: Data) { sendFrame(0x2, data) }
    func drop() { connection.forceCancel() }

    private func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func sendFrame(_ opcode: UInt8, _ payload: Data) {
        var frame = Data([0x80 | opcode])
        switch payload.count {
        case ..<126: frame.append(UInt8(payload.count))
        case ..<65536: frame.append(126); frame.append(bigEndian: UInt16(payload.count))
        default: frame.append(127); frame.append(bigEndian: UInt64(payload.count))
        }
        send(frame + payload)
    }

    private func markClosed() { state.withLock { $0.closed = true } }

    private func waitForClose() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] _, _, done, error in
            if done || error != nil { markClosed() } else { waitForClose() }
        }
    }

    private func read(_ count: Int, then: @escaping @Sendable ([UInt8]) -> Void) {
        guard count > 0 else { return then([]) }
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [self] data, _, _, _ in
            if let data, data.count == count { then([UInt8](data)) } else { markClosed() }
        }
    }

    private func readFrame() {
        read(2) { [self] head in
            let opcode = head[0] & 0x0f
            let length = Int(head[1] & 0x7f)
            let extra = length == 126 ? 2 : length == 127 ? 8 : 0
            read(extra) { [self] bytes in
                let size = extra == 0 ? length : bytes.reduce(0) { $0 << 8 | Int($1) }
                read(4 + size) { [self] masked in
                    let payload = masked.dropFirst(4).enumerated().map { $1 ^ masked[$0 % 4] }
                    handle(opcode, payload)
                    readFrame()
                }
            }
        }
    }

    private func handle(_ opcode: UInt8, _ payload: [UInt8]) {
        switch opcode {
        case 0x1: state.withLock { $0.frames.append(.text(String(decoding: payload, as: UTF8.self))) }
        case 0x2: state.withLock { $0.frames.append(.binary(payload)) }
        case 0x8: markClosed(); connection.cancel()
        case 0x9 where state.withLock({ $0.answersPings }): sendFrame(0xA, Data(payload))
        default: break
        }
    }

    fileprivate static func readHead(
        _ connection: NWConnection, _ received: Data = Data(), then: @escaping @Sendable (FakeHub.Request) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
            guard let data else { return }
            let all = received + data
            guard all.range(of: Data("\r\n\r\n".utf8)) != nil else { return readHead(connection, all, then: then) }
            let lines = String(decoding: all, as: UTF8.self).components(separatedBy: "\r\n")
            let first = lines[0].split(separator: " ")
            let headers = lines.dropFirst().prefix { !$0.isEmpty }.map { $0.split(separator: ":", maxSplits: 1) }
            then(FakeHub.Request(
                method: String(first[0]), path: String(first[1]),
                headers: Dictionary(headers.map {
                    ($0[0].lowercased(), $0[1].trimmingCharacters(in: .whitespaces))
                }) { $1 }))
        }
    }
}

extension Data {
    fileprivate mutating func append(bigEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

func within<Value: Sendable>(
    _ limit: Duration, _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask(operation: work)
        group.addTask {
            try await Task.sleep(for: limit)
            throw TimedOut()
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
