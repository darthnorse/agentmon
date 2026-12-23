import XCTest

@MainActor final class ManageTests: XCTestCase {
    private let app = XCUIApplication()

    func testCreateRenameAndKill() throws {
        continueAfterFailure = false
        app.launchSignedIn()
        if app.buttons["All sessions"].exists { app.buttons["All sessions"].tap() }
        let name = Hub.session.replacingOccurrences(of: "device", with: "0new")

        app.buttons["New session"].tap()
        app.textFields["name"].tap()
        app.textFields["name"].typeText("no good")
        XCTAssertFalse(app.buttons["Create"].isEnabled)
        app.textFields["name"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + name)
        app.textFields["folder"].tap()
        app.textFields["folder"].typeText("/no/such/folder")
        app.buttons["Create"].tap()
        XCTAssertTrue(app.staticTexts["error"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["name"].value as? String, name)
        app.textFields["folder"].tap()
        app.textFields["folder"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 15))
        app.buttons["Create"].tap()
        XCTAssertTrue(app.terminal.waitForExistence(timeout: 10))
        XCTAssertTrue(app.textViews["Message \(name)"].exists)

        if app.buttons["All sessions"].exists { app.buttons["All sessions"].tap() }
        choose("Rename", for: name, expecting: app.textFields["name"])
        app.textFields["name"].tap()
        app.textFields["name"].typeText("x")
        app.buttons["Rename"].firstMatch.tap()
        XCTAssertTrue(row(name + "x").waitForExistence(timeout: 5))

        choose("Kill", for: name + "x", expecting: app.alerts.buttons["Kill"])
        app.alerts.buttons["Kill"].tap()
        XCTAssertTrue(waitUntil { !row(name + "x").exists })
    }

    /// Finished rather than blocked, which would show on the other devices too.
    func testABannerOpensItsSession() {
        continueAfterFailure = false
        app.launchSignedIn()
        app.terminate()
        app.start(alertsOnDone: true)
        XCTAssertTrue(row(Hub.session).waitForExistence(timeout: 10))
        Hub.report("working", for: Hub.session)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS 'Working'", Hub.session)).firstMatch.waitForExistence(timeout: 10))
        Hub.report("done", for: Hub.session)
        XCTAssertTrue(app.buttons["alert"].waitForExistence(timeout: 10))
        // It may tell of a session that another device's test finished just now.
        app.buttons["alert"].tap()
        // The tap is lost if that banner is just making way for another.
        if !app.message.waitForExistence(timeout: 2) { app.buttons["alert"].tap() }
        XCTAssertTrue(app.message.waitForExistence(timeout: 5))
        XCTAssertTrue(app.message.label.hasPrefix("Message device"), app.message.label)
    }

    private func row(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
    }

    private func choose(_ action: String, for name: String, expecting result: XCUIElement) {
        XCTAssertTrue(row(name).waitForExistence(timeout: 5))
        row(name).press(forDuration: 1)
        let item = app.buttons[action].firstMatch
        item.tap()
        // Another device's test changing the list just then rebuilds the menu.
        if !result.waitForExistence(timeout: 2) { item.tap() }
    }
}
