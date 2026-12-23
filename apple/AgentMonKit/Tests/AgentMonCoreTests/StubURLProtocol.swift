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
        private let state: Mutex<(replies: [Reply], received: [Received])>

        init(_ replies: [Reply]) {
            state = Mutex((replies, []))
        }

        var received: [Received] { state.withLock { $0.received } }

        fileprivate func answer(_ request: Received) -> Reply {
            state.withLock {
                $0.received.append(request)
                return $0.replies.isEmpty ? Reply(status: 500, body: "unscripted") : $0.replies.removeFirst()
            }
        }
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
        let reply = script.answer(Received(
            method: request.httpMethod ?? "",
            url: url.absoluteString,
            headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBodyStream.map(Self.read) ?? ""
        ))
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
