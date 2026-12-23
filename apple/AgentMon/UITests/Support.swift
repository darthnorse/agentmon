import XCTest

/// Runs against `apple/scripts/ui-test.sh`, which gives each device a session of
/// its own whose program writes down every byte it receives.
@MainActor enum Hub {
    static let address = environment("AGENTMON_HUB")
    static let password = environment("AGENTMON_PASSWORD")
    static let session = environment("AGENTMON_SESSION")
    /// Shows a reply of Claude's with a code block.
    static let claude = session.replacingOccurrences(of: "device", with: "claude")
    /// Five more that only this device opens.
    static let others = ["a", "b", "c", "d", "e"].map {
        session.replacingOccurrences(of: "device", with: "side") + $0
    }

    static var received: [UInt8] { received(by: session) }

    static func received(by session: String) -> [UInt8] {
        Array(FileManager.default.contents(atPath: environment("AGENTMON_KEYS") + "/" + session) ?? Data())
    }

    static func report(_ status: String, for session: String) {
        FileManager.default.createFile(
            atPath: environment("AGENTMON_KEYS") + "/status/" + session, contents: Data(status.utf8))
    }

    private static func environment(_ name: String) -> String {
        ProcessInfo.processInfo.environment[name] ?? ""
    }
}

@MainActor extension XCUIApplication {
    var terminal: XCUIElement { descendants(matching: .any)["terminal"].firstMatch }
    var message: XCUIElement { textViews["message"] }
    /// On screen in every layout once signed in.
    var moreButton: XCUIElement { buttons["More"].firstMatch }
    var escapeKey: XCUIElement { buttons["Escape"].firstMatch }

    /// XCTest waits for animations to end before every step, and a blinking
    /// cursor never does. Naming the hub keeps the tests off any other one this
    /// simulator is signed in to. No sessions are open from an earlier test.
    func start(alertsOnDone: Bool = false, hardwareKeyboard: Bool = false) {
        launchArguments = ["-steadyCursor", "YES", "-hubAddress", Hub.address, "-openPanes", ""]
        if hardwareKeyboard { launchArguments += ["-hardwareKeyboard", "YES"] }
        if alertsOnDone { launchArguments += ["-alertOnDone", "<true/>"] }
        launch()
    }

    func launchSignedOut() {
        start()
        if moreButton.waitForExistence(timeout: 5) { signOut() }
        XCTAssertTrue(textFields["address"].waitForExistence(timeout: 10))
    }

    func launchSignedIn() {
        start()
        if !moreButton.waitForExistence(timeout: 5) {
            signIn(password: Hub.password)
            XCTAssertTrue(moreButton.waitForExistence(timeout: 10))
            // Clears the system's offer to save the password.
            terminate()
            start()
        }
        XCTAssertTrue(moreButton.waitForExistence(timeout: 10))
    }

    func signIn(password: String) {
        fill(textFields["address"], Hub.address)
        fill(textFields["username"], "dev")
        fill(secureTextFields["password"], password)
        buttons["Sign in"].tap()
    }

    func signOut() {
        moreButton.tap()
        buttons["Sign out"].tap()
    }

    func row(_ name: String) -> XCUIElement {
        buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
    }

    func goHome() {
        if buttons["All sessions"].exists { buttons["All sessions"].tap() }
    }

    func openSession(_ name: String = Hub.session) {
        let row = row(name)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        for _ in 1...3 where !waitUntil(timeout: 1, { row.isHittable }) { swipeUp() }
        row.tap()
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
    }

    func hideKeyboard() {
        buttons["Hide keyboard"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !escapeKey.exists || !escapeKey.isHittable })
    }

    private func fill(_ field: XCUIElement, _ text: String) {
        let old = field.value as? String ?? ""
        if old == text { return }
        field.tap()
        if !old.isEmpty, old != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
    }
}

@MainActor func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let end = Date.now + timeout
    while Date.now < end {
        if condition() { return true }
        RunLoop.current.run(until: .now + 0.05)
    }
    return condition()
}
