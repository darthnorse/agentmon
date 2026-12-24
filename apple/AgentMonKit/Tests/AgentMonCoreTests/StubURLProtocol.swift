import Foundation
import Synchronization

@testable import AgentMonCore

/// Answers a test's requests in process. Each test uses its own host, so tests
/// can run at the same time.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        var failure: URLError.Code?
        var delay: TimeInterval = 0
        /// Held back until this opens.
        var gate: Gate?

        static func json(_ body: String, status: Int = 200, headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers, body: body)
        }
    }

    final class Gate: Sendable {
        /// Nil once open.
        private let waiting = Mutex<[@Sendable () -> Void]?>([])

        func open() {
            let work = waiting.withLock { waiting in
                defer { waiting = nil }
                return waiting ?? []
            }
            work.forEach { $0() }
        }

        fileprivate func pass(_ work: @escaping @Sendable () -> Void) {
            let isOpen = waiting.withLock { waiting in
                waiting?.append(work)
                return waiting == nil
            }
            if isOpen { work() }
        }
    }

    struct Received: Sendable {
        let method: String
        let url: String
        let headers: [String: String]
        let body: String
        var timeout: TimeInterval = 0
    }

    final class Script: Sendable {
        private let answer: @Sendable (Received) -> Reply
        private let log = Mutex<[Received]>([])

        init(_ answer: @escaping @Sendable (Received) -> Reply) {
            self.answer = answer
        }

        /// Answers in order, whatever is asked.
        convenience init(_ replies: [Reply]) {
            let left = Queue(replies)
            self.init { _ in left.next() ?? Reply(status: 500, body: "unscripted") }
        }

        var received: [Received] { log.withLock { $0 } }

        fileprivate func reply(to request: Received) -> Reply {
            log.withLock { $0.append(request) }
            return answer(request)
        }
    }

    private final class Queue: Sendable {
        private let replies: Mutex<[Reply]>
        init(_ replies: [Reply]) { self.replies = Mutex(replies) }
        func next() -> Reply? { replies.withLock { $0.isEmpty ? nil : $0.removeFirst() } }
    }

    private static let scripts = Mutex<[String: Script]>([:])

    static func configuration(host: String, script: Script) -> URLSessionConfiguration {
        scripts.withLock { $0[host] = script }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let script = Self.scripts.withLock { $0[url.host()!]! }
        let reply = script.reply(to: Received(
            method: request.httpMethod ?? "",
            url: url.absoluteString,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBodyStream.map(Self.read) ?? "",
            timeout: request.timeoutInterval
        ))
        if let gate = reply.gate { return gate.pass { [self] in deliver(reply, from: url) } }
        guard reply.delay == 0 else {
            DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay) { [self] in deliver(reply, from: url) }
            return
        }
        deliver(reply, from: url)
    }

    private func deliver(_ reply: Reply, from url: URL) {
        if let failure = reply.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        if let location = reply.headers["Location"] {
            var next = request
            next.url = URL(string: location)
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func read(_ stream: InputStream) -> String {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// What a server's list of sessions looks like.
func listing(
    _ sessions: [(name: String, pane: String)], server: String = "s1", command: String = "bash",
    conversation: String? = nil, delay: TimeInterval = 0
) -> StubURLProtocol.Reply {
    let kind = conversation.map { #","conversation":"\#($0)""# } ?? ""
    let sessions = sessions.map {
        #"{"name":"\#($0.name)","server":"\#(server)","target":"default","cwd":"/","command":"bash","#
            + #""windows":[{"id":"@1","index":"0","name":"w","panes":[{"id":"\#($0.pane)","command":"\#(command)","cwd":"/","width":200,"height":50\#(kind)}]}]}"#
    }
    return StubURLProtocol.Reply(body: "[\(sessions.joined(separator: ","))]", delay: delay)
}

/// A hub whose answers, by path under /api/v1/, can change as a test goes. A path
/// can name a method first, as in "POST me".
final class StubHub: Sendable {
    let host = "\(UUID().uuidString.lowercased()).example"
    let configuration: URLSessionConfiguration
    private let script: StubURLProtocol.Script
    private let answers: Answers

    private final class Answers: Sendable {
        private let byPath = Mutex<[String: StubURLProtocol.Reply]>([:])
        subscript(path: String) -> StubURLProtocol.Reply? {
            get { byPath.withLock { $0[path] } }
            set { byPath.withLock { $0[path] = newValue } }
        }
    }

    init() {
        let answers = Answers()
        self.answers = answers
        script = StubURLProtocol.Script { request in
            let path = request.url.components(separatedBy: "/api/v1/")[1]
            return answers["\(request.method) \(path)"] ?? answers[path] ?? .init(status: 404)
        }
        configuration = StubURLProtocol.configuration(host: host, script: script)
    }

    var received: [StubURLProtocol.Received] { script.received }

    func set(_ path: String, _ reply: StubURLProtocol.Reply) { answers[path] = reply }

    func client() throws -> HubClient {
        HubClient(
            address: try HubAddress(userInput: host, allowLocalHTTP: false), tokens: MemoryTokenStore("T"),
            configuration: configuration)
    }
}

let me = #"{"principalId":"p","username":"dev","displayName":"Dev","csrfToken":"csrf-1"}"#

struct ScriptedHub {
    let client: HubClient
    let script: StubURLProtocol.Script
    let tokens: MemoryTokenStore
}

/// A client whose requests get these answers, in order.
func hub(token: String? = "T0", _ replies: StubURLProtocol.Reply...) throws -> ScriptedHub {
    let host = "\(UUID().uuidString.lowercased()).example"
    let script = StubURLProtocol.Script(replies)
    let tokens = MemoryTokenStore(token)
    let client = HubClient(
        address: try HubAddress(userInput: host, allowLocalHTTP: false),
        tokens: tokens,
        configuration: StubURLProtocol.configuration(host: host, script: script))
    return ScriptedHub(client: client, script: script, tokens: tokens)
}
