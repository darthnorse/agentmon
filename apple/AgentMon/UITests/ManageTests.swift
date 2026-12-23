import XCTest

@MainActor final class ManageTests: XCTestCase {
    private let app = XCUIApplication()

    func testCreateRenameAndKill() throws {
        continueAfterFailure = false
        app.launchSignedIn()
        app.goHome()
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

        app.goHome()
        choose("Rename", for: name, expecting: app.staticTexts["Rename \(name)"])
        app.textFields["name"].tap()
        app.textFields["name"].typeText("x")
        app.buttons["Rename"].firstMatch.tap()
        XCTAssertTrue(app.row(name + "x").waitForExistence(timeout: 5))

        choose("Kill", for: name + "x", expecting: app.alerts["Kill \(name)x?"])
        app.alerts.buttons["Kill"].tap()
        XCTAssertTrue(waitUntil { !app.row(name + "x").exists })
    }

    /// Finished rather than blocked, which would show on the other devices too.
    func testABannerOpensItsSession() {
        continueAfterFailure = false
        app.launchSignedIn()
        app.terminate()
        app.start(alertsOnDone: true)
        XCTAssertTrue(app.row(Hub.session).waitForExistence(timeout: 10))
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

    private func choose(_ action: String, for name: String, expecting result: XCUIElement) {
        let cancel = app.buttons["Cancel"].firstMatch
        for _ in 1...3 {
            XCTAssertTrue(app.row(name).waitForExistence(timeout: 5))
            app.row(name).press(forDuration: 1)
            app.buttons[action].firstMatch.tap()
            if result.waitForExistence(timeout: 2) { return }
            // Another device's test changing the list just then rebuilds the menu, or
            // moves another session under the finger.
            if !cancel.exists {
                app.buttons[action].firstMatch.tap()
                if result.waitForExistence(timeout: 2) { return }
            }
            cancel.tap()
        }
        XCTFail("\(action) never opened for \(name)")
    }
}
