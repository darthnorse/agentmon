import XCTest

/// Runs against `apple/scripts/ui-test.sh`, which gives each device a session of
/// its own whose program writes down every byte it receives.
@MainActor enum Hub {
    static let address = environment("AGENTMON_HUB")
    static let password = environment("AGENTMON_PASSWORD")
    static let session = environment("AGENTMON_SESSION")
    /// Shows a reply of Claude's with a code block.
    static let claude = session.replacingOccurrences(of: "device", with: "claude")
    /// With a stand-in for Claude, which plays the recording that a message names.
    static let conversation = session.replacingOccurrences(of: "device", with: "talk")
    static let conversation2 = conversation + "b"
    static let longName = conversation + "-a-long-name-for-the-title-bar"
    /// Five more that only this device opens.
    static let others = ["a", "b", "c", "d", "e"].map {
        session.replacingOccurrences(of: "device", with: "side") + $0
    }

    static var received: [UInt8] { received(by: session) }

    static func received(by session: String) -> [UInt8] {
        Array(FileManager.default.contents(atPath: file(of: session)) ?? Data())
    }

    static func file(of session: String) -> String { environment("AGENTMON_KEYS") + "/" + session }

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
    /// On screen in every layout once signed in.
    var moreButton: XCUIElement { buttons["More"].firstMatch }
    var escapeKey: XCUIElement { buttons["Escape"].firstMatch }
    /// One that has gone can still exist, out of sight.
    var showsKeyboard: Bool { keyboards.firstMatch.exists && keyboards.firstMatch.isHittable }

    /// XCTest waits for animations to end before every step, and a blinking
    /// cursor never does. Naming the hub keeps the tests off any other one this
    /// simulator is signed in to. No sessions are open from an earlier test.
    /// No hardware keyboard is connected either, which would keep the on-screen one away.
    func start(alertsOnDone: Bool = false, hardwareKeyboard: Bool = false) {
        setHardwareKeyboard(connected: false)
        launchArguments = ["-steadyCursor", "YES", "-hubAddress", Hub.address, "-openPanes", "", "-lastKind", "terminal"]
        if hardwareKeyboard { launchArguments += ["-hardwareKeyboard", "YES"] }
        launchArguments += alertsOnDone ? ["-alertOnDone", "<true/>"] : ["-noBanners", "YES"]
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

    /// In the list of sessions, which in the wide layout is the sidebar.
    func row(_ name: String) -> XCUIElement {
        (isWide ? otherElements["Sessions"].firstMatch : self).buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
    }

    /// Not with the Home button: on the Duo's simulator a press of it does nothing.
    func leave() {
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        XCTAssertTrue(waitUntil(timeout: 10) { state != .runningForeground })
    }

    func goHome() {
        if buttons["All sessions"].exists { buttons["All sessions"].tap() }
    }

    func openSession(_ name: String = Hub.session) {
        tapRow(name)
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
    }

    func openConversation(_ name: String) {
        tapRow(name)
        XCTAssertTrue(messageBox(of: name).waitForExistence(timeout: 10))
    }

    /// The terminal in this session's tile, in the wide layout.
    func terminal(of session: String) -> XCUIElement {
        otherElements[session].descendants(matching: .any)["terminal"].firstMatch
    }

    /// A tile of the wide layout.
    func window(of session: String) -> XCUIElement { otherElements[session].firstMatch }

    /// The header of a session's window: its tab, or the top of its tile. A window that is
    /// alone has none but the bar's title.
    func header(of session: String) -> XCUIElement {
        let header = (isWide ? window(of: session) : self).buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", session + ",")).firstMatch
        return isWide && !header.exists ? title(session) : header
    }

    /// The name of the active session in the bar of a wide layout, with the session's menu.
    func title(_ session: String) -> XCUIElement { navigationBars.buttons[session].firstMatch }

    func openMenu(of session: String) {
        let title = title(session)
        if isWide, !window(of: session).buttons["Close \(session)"].exists { title.tap() } else { header(of: session).press(forDuration: 1) }
    }

    func isActive(_ session: String) -> Bool { isWide ? title(session).exists : header(of: session).isSelected }

    /// Grid or Focus, in a wide layout.
    func arrange(as name: String) {
        buttons["Layout"].tap()
        buttons[name].firstMatch.tap()
    }

    var isSidebarOpen: Bool { buttons["Hide Sidebar"].exists }

    /// Where it lies over the windows it starts closed.
    func showSidebar() {
        guard isWide, !isSidebarOpen else { return }
        buttons["Show Sidebar"].firstMatch.tap()
        XCTAssertTrue(buttons["Hide Sidebar"].waitForExistence(timeout: 5))
    }

    /// Whether there is a window for a session whose name starts so.
    func isOpen(_ start: String) -> Bool {
        func has(_ query: XCUIElementQuery, _ start: String) -> Bool {
            query.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch.exists
        }
        return isWide
            ? has(buttons, "Close " + start) || has(navigationBars.buttons, start)
            : has(descendants(matching: .any)["Open sessions"].buttons, start)
    }

    var isWide: Bool { buttons["Layout"].exists }

    func messageBox(of conversation: String) -> XCUIElement { textViews["message-" + conversation] }

    /// - Returns: The first text in a conversation that starts so.
    func text(_ start: String) -> XCUIElement {
        textViews.matching(NSPredicate(format: "value BEGINSWITH %@", start)).firstMatch
    }

    func tapRow(_ name: String) {
        showSidebar()
        XCTAssertTrue(buttons.matching(NSPredicate(format: "label CONTAINS ', '")).firstMatch.waitForExistence(timeout: 10))
        scrollToRow(name)
        row(name).tap()
    }

    /// A row far off the screen does not exist yet, and the keyboard can cover one. Looks down
    /// the list and then back up.
    func scrollToRow(_ name: String) {
        let row = row(name)
        // While the list changes, `isHittable` fails the test for a row that is out of sight.
        func isShown() -> Bool { waitUntil(timeout: 1) { row.exists && frame.intersects(row.frame) && row.isHittable } }
        guard isWide else {
            for goesDown in [true, true, true, false, false, false] where !isShown() {
                if goesDown { swipeUp() } else { swipeDown() }
            }
            return
        }
        let list = otherElements["Sessions"].firstMatch
        for (start, end) in [(0.45, 0.1), (0.45, 0.1), (0.45, 0.1), (0.2, 0.55), (0.2, 0.55), (0.2, 0.55)] where !isShown() {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: start))
                .press(forDuration: 0, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: end)))
        }
    }

    func hideKeyboard() {
        buttons["Hide keyboard"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !escapeKey.exists || !escapeKey.isHittable })
    }

    private func fill(_ field: XCUIElement, _ text: String) {
        let old = field.value as? String ?? ""
        if old == text { return }
        field.tap()
        // The form moves up when the keyboard grows, and a tap just then lands beside it.
        if !waitUntil(timeout: 2, { field.value(forKey: "hasKeyboardFocus") as? Bool == true }) { field.tap() }
        if !old.isEmpty, old != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
    }
}

@MainActor extension XCTestCase {
    /// Call before a view takes focus, for the system to learn the app's shortcuts then.
    /// XCTest connects a keyboard only while it types a key, sometimes too briefly for that,
    /// and what the system doesn't know as the app's, such as ⌘V, it can keep to itself.
    /// The next `typeKey` disconnects this one, but `typeText` does not. The end of the test
    /// does, for the tests that follow.
    func connectHardwareKeyboard() {
        addTeardownBlock { @MainActor in setHardwareKeyboard(connected: false) }
        setHardwareKeyboard(connected: true)
    }
}

/// For the whole simulator. There is no public API for it.
@MainActor private func setHardwareKeyboard(connected: Bool) {
    typealias SetAttached = @convention(c) (Bool, UInt8) -> Void
    guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "GSEventSetHardwareKeyboardAttached") else {
        return XCTFail("GSEventSetHardwareKeyboardAttached is gone")
    }
    unsafeBitCast(symbol, to: SetAttached.self)(connected, 0)
}

@MainActor func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let end = Date.now + timeout
    while Date.now < end {
        if condition() { return true }
        RunLoop.current.run(until: .now + 0.05)
    }
    return condition()
}
