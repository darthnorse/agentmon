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
        setToken(cookie.value)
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
        defer {
            token = nil
            csrfToken = nil
        }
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

    public func createSession(serverID: String, name: String, cwd: String?, command: String?) async throws -> Session {
        struct Body: Encodable { let name: String, cwd, command: String? }
        let (data, response) = try await post(
            ["servers", serverID, "sessions"], body: Body(name: name, cwd: cwd, command: command))
        return try decode(data, response)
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
        _ path: [String], query: [String: String] = [:], body: (any Encodable)? = nil, keepsToken: Bool = false
    ) async throws -> (Data, HTTPURLResponse) {
        func attempt() async throws -> (Data, HTTPURLResponse) {
            try await send(try request(path: path, query: query, method: "POST"), body: body, keepsToken: keepsToken)
        }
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
        let data: Data, response: HTTPURLResponse
        do {
            let answer = try await session.data(for: request)
            (data, response) = (answer.0, answer.1 as! HTTPURLResponse)
        } catch let error as URLError {
            throw Self.failure(error)
        }
        try accept(response, data, keepsToken: keepsToken)
        return (data, response)
    }

    private func setToken(_ token: String?) {
        self.token = token
        tokens.save(token)
        if token == nil { csrfToken = nil }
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
            token = nil
            csrfToken = nil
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
