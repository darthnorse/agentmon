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

    func testMenuShortcuts() throws {
        app.launchSignedIn()
        // An iPhone simulator takes no letters from a hardware keyboard.
        try XCTSkipIf(app.frame.width < 700)
        app.openSession()
        app.terminal.tap()
        XCTAssertTrue(app.escapeKey.waitForExistence(timeout: 5))
        // Not the first hardware key, which may only put the on-screen keyboard away.
        let before = Hub.received.count
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(waitUntil { Hub.received.dropFirst(before) == [0x1b] })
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
        XCTAssertEqual(app.message.label, "Message \(Hub.others[0])")
        app.typeKey("1", modifierFlags: .option)
        XCTAssertTrue(waitUntil { app.message.label == "Message \(Hub.session)" }, app.message.label)
        app.typeKey("2", modifierFlags: .option)
        XCTAssertTrue(waitUntil { app.message.label == "Message \(Hub.others[0])" }, app.message.label)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(waitUntil { app.message.label == "Message \(Hub.session)" }, app.message.label)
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

    /// Sizes are checked by eye: the grid limits them on purpose.
    private func audit() throws {
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .sufficientElementDescription, .trait]) { issue in
            guard let element = issue.element else { return true }
            let isCutOff = self.app.collectionViews.containing(NSPredicate(format: "label == %@", element.label))
                .allElementsBoundByIndex.contains { !$0.frame.contains(element.frame) }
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
