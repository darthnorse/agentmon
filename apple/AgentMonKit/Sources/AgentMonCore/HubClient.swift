import Foundation

public enum HubError: Error, Equatable {
    case unauthorized
    case tooManyAttempts
    case rejected(status: Int, message: String)
    case unreachable
}

extension HubError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Your sign-in has expired."
        case .tooManyAttempts: "Too many attempts. Wait a minute and try again."
        case .rejected(_, let message): message
        case .unreachable: "The hub can’t be reached."
        }
    }
}

/// Requests to one hub. Cookies are written by hand rather than left to
/// URLSession, so web sockets carry the sign-in the same way as everything else.
public actor HubClient {
    private static let cookieName = "agentmon_session"
    private static let requestTimeout: TimeInterval = 20
    /// The hub allows 25 seconds for the switch, then 20 for listing the session.
    private static let viewTimeout: TimeInterval = 50
    // Both as in shared/upload.go.
    private static let uploadTimeout: TimeInterval = 300
    private static let maxUploadMB = 50
    /// As shared.MaxAppMessage: every hop closes the connection on a longer one, and the
    /// app would send it again and again.
    static let maxMessageBytes = 1 << 20

    public nonisolated let address: HubAddress
    public nonisolated let session: URLSession
    private let tokens: any TokenStore
    private var token: String?
    private var csrfToken: String?

    public init(address: HubAddress, tokens: any TokenStore, configuration: URLSessionConfiguration = .ephemeral) {
        self.address = address
        self.tokens = tokens
        token = tokens.load()
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    public var isSignedIn: Bool { token != nil }

    // MARK: Sign-in

    public func login(username: String, password: String) async throws -> SessionInfo {
        struct Body: Encodable { let username, password: String }
        var request = try request(path: ["auth", "login"], method: "POST")
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        let (data, response) = try await send(request, body: Body(username: username, password: password), keepsToken: true)
        let info: SessionInfo = try decode(data, response)
        let headers = response.allHeaderFields as? [String: String] ?? [:]
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headers, for: address.url)
        guard let cookie = cookies.first(where: { $0.name == Self.cookieName }) else {
            throw HubError.rejected(status: response.statusCode, message: Self.notUnderstood)
        }
        token = cookie.value
        tokens.save(token)
        csrfToken = info.csrfToken
        return info
    }

    @discardableResult
    public func me() async throws -> SessionInfo {
        let info: SessionInfo = try await get(["me"])
        csrfToken = info.csrfToken
        return info
    }

    public func logout() async throws {
        // Before the request, or quitting while it hangs would leave the sign-in
        // behind. Nor may it touch the store afterwards: by then there may be a
        // newer sign-in.
        tokens.save(nil)
        defer { forgetToken() }
        try await post(["auth", "logout"], keepsToken: true)
    }

    public func changePassword(current: String, new: String) async throws {
        struct Body: Encodable { let currentPassword, newPassword: String }
        try await post(["auth", "password"], body: Body(currentPassword: current, newPassword: new), keepsToken: true)
    }

    // MARK: Servers and sessions

    public func servers() async throws -> [ServerSummary] {
        try await get(["servers"])
    }

    public func sessions(serverID: String) async throws -> [Session] {
        try await get(["servers", serverID, "sessions"])
    }

    /// - Parameters:
    ///   - agent: Makes the session a conversation, which takes no command.
    ///   - skipChecks: Else the conversation starts in the host's own mode.
    public func createSession(
        serverID: String, name: String, cwd: String?, command: String?, agent: Provider? = nil, skipChecks: Bool = false
    ) async throws -> Session {
        struct Body: Encodable { let name: String, cwd, command: String?, agent: Provider?, skipChecks: Bool? }
        let (data, response) = try await post(
            ["servers", serverID, "sessions"],
            body: Body(name: name, cwd: cwd, command: command, agent: agent, skipChecks: skipChecks ? true : nil))
        return try decode(data, response)
    }

    /// Goes on with the session as a conversation or as a terminal. A conversation
    /// that is asked for again starts again.
    /// - Parameter stop: Also while the agent works or waits. Else that is refused.
    public func setView(_ key: SessionKey, conversation: Bool, stop: Bool) async throws {
        struct Body: Encodable { let name, view: String, stop: Bool? }
        try await post(
            ["servers", key.serverID, "sessions", "view"], query: ["target": key.target],
            body: Body(name: key.session, view: conversation ? "conversation" : "terminal", stop: stop ? true : nil),
            timeout: Self.viewTimeout)
    }

    public func renameSession(_ key: SessionKey, to name: String) async throws -> Session {
        struct Body: Encodable { let from, to: String }
        let (data, response) = try await post(
            ["servers", key.serverID, "sessions", "rename"], query: ["target": key.target],
            body: Body(from: key.session, to: name))
        return try decode(data, response)
    }

    public func killSession(_ key: SessionKey) async throws {
        struct Body: Encodable { let name: String }
        do {
            try await post(
                ["servers", key.serverID, "sessions", "kill"], query: ["target": key.target],
                body: Body(name: key.session))
        } catch HubError.rejected(status: 404, _) {}
    }

    public func markSeen(_ key: SessionKey) async throws {
        struct Body: Encodable { let serverId, target, sessionName: String }
        try await post(["seen"], body: Body(serverId: key.serverID, target: key.target, sessionName: key.session))
    }

    /// The file is read from disk as it is sent.
    /// - Parameter progress: Called with the part sent so far, from 0 to 1.
    public func upload(
        file: URL, serverID: String, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> UploadResponse {
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= Self.maxUploadMB << 20 else {
            throw HubError.rejected(status: 413, message: "file is larger than \(Self.maxUploadMB) MB")
        }
        // The hub refuses a request without one before reading it all, which can
        // look like a lost connection.
        if csrfToken == nil { try await me() }
        do {
            let (data, response) = try await refreshingCSRF {
                var request = try request(
                    path: ["servers", serverID, "uploads"], query: ["name": file.lastPathComponent], method: "POST")
                request.timeoutInterval = Self.uploadTimeout
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                return try await answer {
                    try await session.upload(for: request, fromFile: file, delegate: UploadProgress(progress))
                }
            }
            return try decode(data, response)
        } catch HubError.rejected(status: 404, message: "not found") {
            // An older hub has no such route.
            throw HubError.rejected(status: 404, message: "Update AgentMon to send files")
        }
    }

    // MARK: Requests

    /// `path` is a list of segments, escaped here, because pane ids contain `%`.
    public func request(
        path: [String], query: [String: String] = [:], method: String = "GET", webSocket: Bool = false
    ) throws -> URLRequest {
        var parts = URLComponents(url: address.url, resolvingAgainstBaseURL: false)!
        if webSocket {
            parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        }
        parts.percentEncodedPath = "/api/v1/" + path.map(Self.escape).joined(separator: "/")
        if !query.isEmpty {
            // URLQueryItem leaves "+" alone, which the hub reads as a space.
            parts.percentEncodedQueryItems = query.sorted { $0.key < $1.key }
                .map { URLQueryItem(name: Self.escape($0.key), value: Self.escape($0.value)) }
        }
        var request = URLRequest(url: parts.url!, timeoutInterval: Self.requestTimeout)
        request.httpMethod = method
        if let token {
            request.setValue("\(Self.cookieName)=\(token)", forHTTPHeaderField: "Cookie")
        }
        if method != "GET", let csrfToken {
            request.setValue(csrfToken, forHTTPHeaderField: "X-CSRF-Token")
        }
        return request
    }

    private func get<Value: Decodable>(_ path: [String]) async throws -> Value {
        let (data, response) = try await send(try request(path: path), body: nil)
        return try decode(data, response)
    }

    @discardableResult
    private func post(
        _ path: [String], query: [String: String] = [:], body: (any Encodable)? = nil, keepsToken: Bool = false,
        timeout: TimeInterval = requestTimeout
    ) async throws -> (Data, HTTPURLResponse) {
        try await refreshingCSRF {
            var request = try request(path: path, query: query, method: "POST")
            request.timeoutInterval = timeout
            return try await send(request, body: body, keepsToken: keepsToken)
        }
    }

    private func refreshingCSRF<Value>(_ attempt: () async throws -> Value) async throws -> Value {
        do {
            return try await attempt()
        } catch HubError.rejected(status: 403, message: "csrf") {
            try await me()
            return try await attempt()
        }
    }

    private func send(
        _ request: URLRequest, body: (any Encodable)?, keepsToken: Bool = false
    ) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if let body {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            request.httpBody = try encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await answer(keepsToken: keepsToken) { try await session.data(for: request) }
    }

    private func answer(
        keepsToken: Bool = false, _ exchange: () async throws -> (Data, URLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: HTTPURLResponse
        do {
            let answer = try await exchange()
            (data, response) = (answer.0, answer.1 as! HTTPURLResponse)
        } catch let error as URLError {
            throw Self.failure(error)
        }
        try accept(response, data, keepsToken: keepsToken)
        return (data, response)
    }

    private func forgetToken() {
        token = nil
        csrfToken = nil
    }

    private func decode<Value: Decodable>(_ data: Data, _ response: HTTPURLResponse) throws -> Value {
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw HubError.rejected(status: response.statusCode, message: Self.notUnderstood)
        }
    }

    // MARK: Shared with streams and uploads

    private static let notUnderstood = "The hub sent an answer this app does not understand."

    static func failure(_ error: URLError) -> any Error {
        error.code == .cancelled ? CancellationError() : HubError.unreachable
    }

    /// Throws unless the hub agreed. A refused sign-in is forgotten, except with
    /// `keepsToken`, where a 401 is about the password in the request.
    func accept(_ response: HTTPURLResponse, _ data: Data = Data(), keepsToken: Bool = false) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401 where !keepsToken:
            // A late answer must not undo a newer sign-in to the same hub.
            if tokens.load() == token { tokens.save(nil) }
            forgetToken()
            throw HubError.unauthorized
        case 429: throw HubError.tooManyAttempts
        case let status: throw HubError.rejected(status: status, message: Self.message(response, data))
        }
    }

    private static func message(_ response: HTTPURLResponse, _ data: Data) -> String {
        struct Body: Decodable { let error: String }
        return (try? JSONDecoder().decode(Body.self, from: data))?.error
            ?? "The hub answered with error \(response.statusCode)."
    }

    private static func escape(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved)!
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

/// The hub never redirects. Following one would hand the hand-written cookie to
/// whatever address it names.
class RedirectRefuser: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

private final class UploadProgress: RedirectRefuser, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void

    init(_ onProgress: @escaping @Sendable (Double) -> Void) { self.onProgress = onProgress }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        if totalBytesExpectedToSend > 0 { onProgress(Double(totalBytesSent) / Double(totalBytesExpectedToSend)) }
    }
}
