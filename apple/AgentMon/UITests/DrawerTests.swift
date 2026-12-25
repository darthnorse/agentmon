import XCTest

@MainActor final class DrawerTests: XCTestCase {
    private let app = XCUIApplication()
    private let talk = Hub.conversation

    func testItLiesOverTheRightSideAndClosesInEveryWay() throws {
        continueAfterFailure = false
        try makeWide()
        app.launchSignedIn()
        app.ask("steps", in: talk)
        app.openConversation(talk)
        let words = last(app.textViews.matching(NSPredicate(format: "value BEGINSWITH %@", "The brief now says")))
        XCTAssertTrue(words.waitForExistence(timeout: 10))
        let place = words.frame, line = activity("Read ")

        let ways: [(String, () -> Void)] = [
            ("its button", { self.app.closeDrawer() }),
            ("the same line", { line.tapStart() }),
            ("beside it", { words.tapStart() }),
        ]
        for (way, close) in ways {
            line.tapStart()
            XCTAssertTrue(app.drawer.waitForExistence(timeout: 5), way)
            XCTAssertTrue(app.drawer.output("ok  \texample/grid").waitForExistence(timeout: 5), way)
            // On a Duo it can go on behind the clock at the side.
            XCTAssertTrue(
                waitUntil { app.drawer.frame.maxX >= app.frame.maxX && (420..<520).contains(app.drawer.frame.width) },
                "\(way) \(app.drawer.frame)")
            XCTAssertEqual(words.frame, place, "nothing is moved")
            close()
            XCTAssertTrue(app.drawer.waitForNonExistence(timeout: 5), way)
        }

        // An iPhone simulator takes no letters from a hardware keyboard.
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        connectHardwareKeyboard()
        line.tapStart()
        XCTAssertTrue(app.drawer.waitForExistence(timeout: 5))
        // XCTest never sends Esc as a key, and this does the same.
        app.typeKey(".", modifierFlags: .command)
        XCTAssertTrue(app.drawer.waitForNonExistence(timeout: 5))
    }

    func testItIsASheetWhereThereIsNoRoomBesideIt() throws {
        continueAfterFailure = false
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .portrait
        app.launchSignedIn()
        app.ask("steps", in: talk)
        app.openConversation(talk)
        XCTAssertTrue(app.text("The brief now says").waitForExistence(timeout: 10))
        let box = app.messageBox(of: talk)
        box.tap()
        XCTAssertTrue(waitUntil { app.showsKeyboard })
        box.typeText("draft")

        activity("Read ").tap()
        XCTAssertTrue(app.drawer.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { !app.showsKeyboard })
        let title = app.drawer.buttons["Close"]
        XCTAssertTrue(waitUntil { title.isHittable && title.frame.minY > app.frame.height * 0.35 }, "\(title.frame)")
        title.coordinate(withNormalizedOffset: CGVector(dx: -3, dy: 0.5))
            .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        XCTAssertTrue(waitUntil { title.frame.minY < app.frame.height * 0.25 }, "\(title.frame)")
        app.closeDrawer()
        XCTAssertEqual(box.value as? String, "draft")
    }

    func testWhatTheAgentDoesAppearsInTheOpenDrawer() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchSignedIn()
        app.openConversation(talk)
        // The recording builds for eight seconds, and then tests for four.
        app.send("slow", to: talk)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Running ")).firstMatch
            .waitForExistence(timeout: 5))
        activity("Running ").tapStart()
        XCTAssertTrue(app.drawer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.drawer.output("Built in 8 seconds").exists)
        XCTAssertTrue(app.drawer.output("Built in 8 seconds").waitForExistence(timeout: 15))
        XCTAssertTrue(app.drawer.output("All 12 tests pass").waitForExistence(timeout: 15))
        app.closeDrawer()
    }

    /// Earlier tests can have asked the same.
    private func activity(_ start: String) -> XCUIElement {
        last(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)))
    }

    private func last(_ query: XCUIElementQuery) -> XCUIElement { query.element(boundBy: query.count - 1) }
}

@MainActor extension XCUIApplication {
    var drawer: XCUIElement { otherElements["drawer"] }

    func closeDrawer() {
        drawer.buttons["Close"].tap()
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 5))
    }
}

@MainActor extension XCUIElement {
    fileprivate func output(_ start: String) -> XCUIElement {
        textViews.matching(NSPredicate(format: "value BEGINSWITH %@", start)).firstMatch
    }

    /// The drawer can cover the middle of what is beside it.
    fileprivate func tapStart() {
        coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 20, dy: 0)).tap()
    }
}
