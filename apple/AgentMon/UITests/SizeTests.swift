import XCTest

@MainActor final class SizeTests: XCTestCase {
    private let app = XCUIApplication()

    func testTheDeviceInUseTakesTheSize() throws {
        continueAfterFailure = false
        let other = try OtherDevice(session: Hub.session)
        app.launchSignedIn()
        try other.take("200x50")
        app.openSession()
        XCTAssertTrue(waitUntil(timeout: 10) { other.size != "200x50" }, "opening it")
        let own = other.size
        try other.take("200x50")
        XCTAssertFalse(waitUntil(timeout: 12) { other.size != "200x50" }, "without being touched")

        app.terminal.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { other.size == own }, "a tap")
        XCTAssertTrue(waitUntil { app.escapeKey.isHittable })

        // A key counts only once the app has heard of the other device.
        let fitting = app.terminal.frame.size
        try other.take("200x50")
        XCTAssertTrue(waitUntil(timeout: 12) { app.terminal.frame.size != fitting })
        let before = Hub.received
        app.typeText("abc")
        XCTAssertTrue(waitUntil(timeout: 10) { other.size == own }, "typing")
        XCTAssertTrue(waitUntil { Hub.received == before + Array("abc".utf8) }, "\(Hub.received.dropFirst(before.count))")

        // Not with the Home button: on the Duo's simulator a press of it does nothing.
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 10) { other.size == "200x50" }, "leaving gives it back")
        app.activate()
        XCTAssertTrue(waitUntil(timeout: 10) { other.size == own }, "coming back")
    }

    func testAWindowTakesTheSizeHoweverItBecomesActive() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        app.launchSignedIn()
        let sessions = [Hub.others[0], Hub.others[1]]
        for session in sessions { app.openSession(session) }
        let ways: [(String, (XCUIElement) -> Void)] = [
            ("beside the terminal", { [app] terminal in
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: terminal.frame.minX - 4, dy: terminal.frame.midY)).tap()
            }),
            ("a double tap", { $0.doubleTap() }),
        ]
        for (session, (name, tap)) in zip(sessions, ways) {
            let other = try OtherDevice(session: session)
            let terminal = app.terminal(of: session)
            let own = other.size, fitting = terminal.frame.size
            XCTAssertNotNil(own, name)
            try other.take("200x50")
            XCTAssertTrue(waitUntil(timeout: 12) { terminal.frame.size != fitting }, name)
            tap(terminal)
            XCTAssertTrue(waitUntil(timeout: 10) { other.size == own }, name)
        }
    }
}

/// Shows a session too, at a size of its own.
@MainActor private final class OtherDevice {
    private struct Failure: Error { let message: String }

    private struct Session: Decodable {
        struct Window: Decodable { let panes: [Pane] }
        struct Pane: Decodable { let id: String, width: Int?, height: Int? }
        let name: String, windows: [Window]
    }

    private let session: String
    private var cookie = ""
    private var server = ""
    private var pane = ""
    private var connection: URLSessionWebSocketTask?

    init(session: String) throws {
        self.session = session
        var login = try request("auth/login")
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.httpBody = try JSONEncoder().encode(["username": "dev", "password": Hub.password])
        let (_, response) = try answer(login)
        cookie = String((response.value(forHTTPHeaderField: "Set-Cookie") ?? "").prefix { $0 != ";" })
        struct Server: Decodable { let id: String }
        server = try JSONDecoder().decode([Server].self, from: answer(request("servers")).0)[0].id
        pane = try listed().id
    }

    var size: String? {
        guard let pane = try? listed(), let width = pane.width, let height = pane.height else { return nil }
        return "\(width)x\(height)"
    }

    /// As tmux gives the size only to a new connection.
    func take(_ size: String) throws {
        let old = connection
        let path = "servers/\(server)/panes/\(pane.replacingOccurrences(of: "%", with: "%25"))/io?target=default"
        let new = URLSession.shared.webSocketTask(with: try request(path))
        new.resume()
        let cells = size.split(separator: "x")
        new.send(.string(#"{"type":"resize","cols":\#(cells[0]),"rows":\#(cells[1])}"#)) { _ in }
        connection = new
        XCTAssertTrue(waitUntil { self.size == size })
        old?.cancel()
    }

    private func listed() throws -> Session.Pane {
        let sessions = try JSONDecoder().decode([Session].self, from: answer(request("servers/\(server)/sessions")).0)
        guard let pane = sessions.first(where: { $0.name == session })?.windows.first?.panes.first else {
            throw Failure(message: "\(session) is not listed")
        }
        return pane
    }

    private func request(_ path: String) throws -> URLRequest {
        guard let url = URL(string: Hub.address + "/api/v1/" + path) else { throw Failure(message: path) }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        return request
    }

    private func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        nonisolated(unsafe) var result: (Data?, URLResponse?, (any Error)?)
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) {
            result = ($0, $1, $2)
            done.signal()
        }.resume()
        done.wait()
        guard let data = result.0, let response = result.1 as? HTTPURLResponse, response.statusCode == 200 else {
            throw Failure(message: "\(request.url!.path): \(result)")
        }
        return (data, response)
    }
}
