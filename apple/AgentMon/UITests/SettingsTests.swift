import XCTest

@MainActor final class SettingsTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func openSettings() {
        app.moreButton.tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
    }

    func testSettingsAreKept() {
        app.launchSignedIn()
        openSettings()
        let size = app.steppers.matching(NSPredicate(format: "label BEGINSWITH 'Text size'")).firstMatch
        let before = size.label
        size.buttons["Increment"].tap()
        XCTAssertTrue(waitUntil { size.label != before })
        let after = size.label
        app.buttons["Done"].tap()
        app.terminate()
        app.start()
        XCTAssertTrue(app.moreButton.waitForExistence(timeout: 10))
        openSettings()
        XCTAssertEqual(size.label, after)
        size.buttons["Decrement"].tap()
        XCTAssertTrue(waitUntil { size.label == before })
    }

    func testLicences() {
        app.launchSignedIn()
        openSettings()
        let row = app.buttons["Licences"]
        for _ in 1...3 where !row.exists || !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.text("# Third-party notices").waitForExistence(timeout: 5))
    }

    func testMenuShortcuts() throws {
        app.launchSignedIn()
        // An iPhone simulator takes no letters from a hardware keyboard.
        try XCTSkipIf(app.frame.width < 700)
        app.openSession()
        connectHardwareKeyboard()
        app.terminal.tap()
        XCTAssertTrue(app.escapeKey.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Hide the sidebar"].exists)
        app.typeKey("s", modifierFlags: [.command, .control])
        XCTAssertTrue(app.buttons["Show the sidebar"].waitForExistence(timeout: 5))
        app.typeKey("s", modifierFlags: [.command, .control])
        XCTAssertTrue(app.buttons["Hide the sidebar"].waitForExistence(timeout: 5))
        app.typeKey("m", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["Back to the grid"].waitForExistence(timeout: 5))
        app.typeKey("g", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Back to the grid"].waitForNonExistence(timeout: 5))
        app.openSession(Hub.others[0])
        expectTyping("a", in: Hub.others[0])
        app.typeKey("1", modifierFlags: .option)
        expectTyping("b", in: Hub.session)
        app.typeKey("2", modifierFlags: .option)
        expectTyping("c", in: Hub.others[0])
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Close \(Hub.others[0])"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Close \(Hub.session)"].exists)
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.textFields["name"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.textFields["name"].waitForNonExistence(timeout: 5))
        // Last, because XCTest waits a minute before each step while its cursor blinks.
        let search = app.textFields["Search"]
        search.tap()
        app.typeKey("1", modifierFlags: .option)
        XCTAssertTrue(waitUntil { search.value as? String == "¡" }, "\(search.value ?? "")")
    }

    private func expectTyping(_ key: String, in session: String) {
        app.typeKey(key, modifierFlags: [])
        XCTAssertTrue(waitUntil { Hub.received(by: session).last == key.utf8.first }, "\(key) in \(session)")
    }

    /// Sizes are checked by eye: the grid limits them on purpose.
    private func audit() throws {
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .sufficientElementDescription, .trait]) { issue in
            guard let element = issue.element else { return true }
            let isCutOff = [self.app.collectionViews, self.app.scrollViews].contains { lists in
                lists.containing(NSPredicate(format: "label == %@", element.label)).allElementsBoundByIndex
                    .contains { $0.frame.intersects(element.frame) && !$0.frame.contains(element.frame) }
            }
            // Drawn by the system.
            return isCutOff || !element.isEnabled || ["Done", "Sign out"].contains(element.label)
        }
    }

    func testAccessibility() throws {
        app.launchSignedOut()
        try audit()
        app.launchSignedIn()
        try audit()
        openSettings()
        try audit()
        app.buttons["Done"].tap()
        app.buttons["New session"].firstMatch.tap()
        XCTAssertTrue(app.textFields["name"].waitForExistence(timeout: 5))
        try audit()
        app.buttons["Cancel"].tap()
        app.openSession()
        try audit()
    }
}
