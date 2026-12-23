import Foundation
import Synchronization

/// Answers a test's requests in process. Each test uses its own host, so tests
/// can run at the same time.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        var failure: URLError.Code?
        var delay: TimeInterval = 0

        static func json(_ body: String, status: Int = 200, headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers, body: body)
        }
    }

    struct Received: Sendable {
        let method: String
        let url: String
        let headers: [String: String]
        let body: String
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
            body: request.httpBodyStream.map(Self.read) ?? ""
        ))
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
