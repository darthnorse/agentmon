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
        XCTAssertTrue(app.isOpen(name))

        app.goHome()
        choose("Rename", for: name, expecting: app.staticTexts["Rename \(name)"])
        app.textFields["name"].tap()
        app.textFields["name"].typeText("x")
        app.buttons["Rename"].firstMatch.tap()
        app.showSidebar()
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
        XCTAssertTrue(app.moreButton.waitForExistence(timeout: 10))
        for session in Hub.others {
            app.openSession(session)
            app.goHome()
        }
        let working = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", Hub.session + ", Working")).firstMatch
        let alert = app.buttons.matching(NSPredicate(format: "identifier == 'alert' AND label BEGINSWITH %@", Hub.session + " ")).firstMatch
        // A session of another device's test can finish just then, and its banner takes the tap.
        for _ in 1...3 where !app.isOpen(Hub.session) {
            app.showSidebar()
            Hub.report("working", for: Hub.session)
            XCTAssertTrue(working.waitForExistence(timeout: 10))
            Hub.report("done", for: Hub.session)
            // A tap on a banner that still slides in goes past it.
            var frame: CGRect?
            let settled = waitUntil(timeout: 10) {
                let last = frame
                frame = (try? alert.snapshot())?.frame
                return frame != nil && frame == last
            }
            if settled { alert.tap() }
            _ = waitUntil(timeout: 3) { app.isOpen(Hub.session) }
        }
        XCTAssertTrue(waitUntil { app.isActive(Hub.session) })
        XCTAssertTrue(waitUntil { app.header(of: Hub.session).isHittable }, "in view, though many are open")
    }

    private func choose(_ action: String, for name: String, expecting result: XCUIElement) {
        let cancel = app.buttons["Cancel"].firstMatch
        for _ in 1...3 {
            app.showSidebar()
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
